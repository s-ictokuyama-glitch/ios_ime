from collections import defaultdict
import json
from pathlib import Path

import numpy as np
import onnxruntime as ort
from tokenizers import Tokenizer


class Exner:
    def __init__(self, directory: Path):
        self.config = json.loads((directory / "exner-lm.json").read_text())
        self.tokenizer = Tokenizer.from_file(str(directory / "tokenizer.json"))
        options = ort.SessionOptions()
        options.intra_op_num_threads = 2
        options.inter_op_num_threads = 1
        self.session = ort.InferenceSession(
            str(directory / "model.int8.onnx"), options, providers=["CPUExecutionProvider"]
        )

    def tokens(self, text):
        return self.tokenizer.encode(text, add_special_tokens=False).ids

    def score(self, left, reading, candidates):
        cfg = self.config
        context = self.tokens(left[-cfg["ctx_chars"]:])[-cfg["ctx_tokens"]:]
        prefix = [cfg["cls"], *context, cfg["sep"]]
        provisional = self.tokens(reading)
        kana = [self.tokens(c) for c in reading]
        if len(kana) > cfg["max_reading"] or any(len(k) != 1 or k[0] == cfg["unk"] for k in kana):
            raise ValueError(f"unsupported reading {reading!r}")
        ids = [*prefix, *provisional, cfg["sep"]]
        start = len(ids)
        ids.extend(k[0] for k in kana)
        ids.append(cfg["sep"])
        align = [0] * len(prefix) + [1] * len(provisional) + [0] + [1] * len(kana) + [0]
        words = [self.tokens(c) for c in candidates]
        width = max(map(len, words))
        word_ids = np.array([v + [cfg["pad"]] * (width - len(v)) for v in words], dtype=np.int64)
        scores, = self.session.run(["score"], {
            "input_ids": np.array([ids], dtype=np.int64),
            "align": np.array([align], dtype=np.int64),
            "edge_s": np.full(len(words), start, dtype=np.int64),
            "edge_e": np.full(len(words), start + len(kana) - 1, dtype=np.int64),
            "word_ids": word_ids,
            "word_mask": (word_ids != cfg["pad"]).astype(np.float32),
            "edge_w": np.arange(len(words), dtype=np.int64),
        })
        if scores.shape != (len(words),) or not np.isfinite(scores).all():
            raise ValueError("invalid Exner LM scores")
        return scores.tolist()


def label(directory: Path, rows: list[dict], smoke: bool):
    teacher = Exner(directory)
    groups = defaultdict(list)
    for row in rows:
        groups[row["reading"]].append(row)
    decisions, examples = [], []
    for reading in sorted(groups, key=lambda r: (-len(r), r)):
        supported = defaultdict(list)
        for row in groups[reading]:
            candidates = row["candidates"]
            scores = teacher.score(row["left"], reading, candidates)
            first, second = sorted(range(len(scores)), key=scores.__getitem__, reverse=True)[:2]
            target = candidates[first]
            margin = scores[first] - scores[second]
            record = dict(source=row["source"], scores=scores, target=target, margin=margin, selected=False)
            decisions.append(record)
            if target == row["surface"] and margin >= 0.5:
                supported[target].append((row["left"], record))
        if len(supported) < 2:
            continue
        per_spelling = 1 if smoke else 4
        for target, hits in sorted(supported.items()):
            for left, record in sorted(hits, key=lambda item: -item[1]["margin"])[:per_spelling]:
                record["selected"] = True
                examples.append(dict(left=left, reading=reading, target=target))
                if smoke and len(examples) == 2:
                    return decisions, examples
    if not examples:
        raise ValueError("no contrasting teacher labels")
    return decisions, examples
