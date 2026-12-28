import math
from pathlib import Path
import random
import runpy
import shutil
from tempfile import TemporaryDirectory

import regex
from safetensors.torch import load_file, save_file
import torch
from torch.nn.utils.rnn import pad_sequence
from transformers import AutoTokenizer


IGNORE = -100
KATAKANA = {i: i + 96 for i in range(0x3041, 0x3097)}
MODEL_FILES = ("config.json", "generation_config.json", "merges.txt", "vocab.json",
               "tokenizer_config.json", "special_tokens_map.json")


def encode_example(row, tokenizer, config):
    if (not isinstance(row, dict) or row.keys() != {"left", "reading", "target"}
            or any(not isinstance(s, str) or not s.strip() or regex.search(r"[\uee00-\uee08]|\R", s)
                   for s in row.values())
            or not regex.fullmatch("[ぁ-ゖ][ぁ-ゖー]*", row["reading"])):
        raise ValueError("invalid context, reading or target")
    left = "".join(regex.findall(r"\X", row["left"])[-40:]).replace(" ", "　")
    reading = row["reading"].translate(KATAKANA)
    prompt = f"\uee02{left}\uee00{reading}\uee01"

    def encode(text):
        ids = tokenizer.encode(text, add_special_tokens=False)
        if (not ids or set(ids).intersection(tokenizer.all_special_ids)
                or tokenizer.decode(ids, clean_up_tokenization_spaces=False) != text):
            raise ValueError("invalid student tokenization")
        return ids

    prefix = encode(prompt)
    target = encode(row["target"])
    if len(prefix) + len(target) + 1 > config.max_position_embeddings:
        raise ValueError("student sequence exceeds the context limit")
    inputs = torch.tensor(prefix + target)
    ignored_predictions = len(prefix) - 1
    labels = torch.tensor([IGNORE] * ignored_predictions + target + [config.eos_token_id])
    return inputs, labels


def save_student(student, destination, model, original):
    weights = {name: value.to(device="cpu", dtype=torch.bfloat16)
               for name, value in model.state_dict().items()}
    with TemporaryDirectory(dir=destination.parent) as work:
        path = Path(work) / "model.safetensors"
        save_file(weights, path, metadata={"format": "pt"})
        saved = load_file(path)
        changed = 0
        for name, before in original.items():
            after = saved[name]
            if not torch.isfinite(after).all():
                raise ValueError("non-finite BF16 student weights")
            changed += (after != before).sum().item()
        if not changed:
            raise ValueError("no updated parameters survived BF16 conversion")
        for name in MODEL_FILES:
            shutil.copyfile(student / name, Path(work) / name)
        Path(work).rename(destination)
    return changed


def train(student: Path, examples: list[dict], destination: Path, *, device: str,
          batch_size: int, epochs: int, learning_rate: float, seed: int) -> dict:
    """The caller verifies all files, including the Python model definition, before entry."""
    if destination.exists():
        raise FileExistsError(destination)
    if (not isinstance(examples, list) or not examples or type(batch_size) is not int or batch_size < 1
            or type(epochs) is not int or epochs < 1 or type(seed) is not int
            or not 0 <= seed < 2**64 or type(learning_rate) not in (int, float)
            or not math.isfinite(learning_rate) or learning_rate <= 0):
        raise ValueError("invalid student training arguments")
    if device == "cpu":
        torch.set_num_threads(2)
    elif device == "cuda":
        if not torch.cuda.is_available():
            raise RuntimeError("CUDA requested but unavailable")
        torch.cuda.manual_seed_all(seed)
    else:
        raise ValueError("device must be cpu or cuda")
    torch.manual_seed(seed)
    rng = random.Random(seed)

    module = runpy.run_path(str(student / "modeling_zenz_hc.py"))
    config = module["ZenzHCConfig"].from_json_file(student / "config.json")
    tokenizer = AutoTokenizer.from_pretrained(student, local_files_only=True, use_fast=False)
    rows = [encode_example(row, tokenizer, config) for row in examples]
    model = module["ZenzHCForCausalLM"](config).float()
    original = load_file(student / "model.safetensors")
    model.load_state_dict(original, strict=True)
    model.to(device).train()
    optimizer = torch.optim.AdamW(model.parameters(), lr=learning_rate)
    losses = []
    tokens = 0
    trained = 0
    for _ in range(epochs):
        rng.shuffle(rows)
        for start in range(0, len(rows), batch_size):
            xs, ys = zip(*rows[start:start + batch_size], strict=True)
            inputs = pad_sequence(xs, batch_first=True, padding_value=config.pad_token_id).to(device)
            labels = pad_sequence(ys, batch_first=True, padding_value=IGNORE).to(device)
            optimizer.zero_grad(set_to_none=True)
            logits = model(inputs, attention_mask=inputs.ne(config.pad_token_id)).logits
            loss = torch.nn.functional.cross_entropy(logits.flatten(0, 1), labels.flatten(), ignore_index=IGNORE)
            if not torch.isfinite(loss):
                raise ValueError("non-finite student loss")
            loss.backward()
            norm = torch.nn.utils.clip_grad_norm_(model.parameters(), 1.0, error_if_nonfinite=True)
            if norm.item() == 0:
                raise ValueError("zero student gradient")
            optimizer.step()
            losses.append(loss.item())
            tokens += labels.ne(IGNORE).sum().item()
            trained += len(xs)

    changed = save_student(student, destination, model, original)
    return {"device": device, "seed": seed, "batchSize": batch_size, "epochs": epochs,
            "learningRate": learning_rate, "examples": len(rows), "trainedExamples": trained,
            "steps": len(losses), "targetTokens": tokens, "changedParameters": changed,
            "firstLoss": losses[0], "lastLoss": losses[-1]}
