"""Run the keyboard engine on the two public benchmarks without exposing answers to it."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import unicodedata

from assets import CACHE, ROOT, VENDOR, digest, fetch

BINARY = ROOT / ".build" / "release" / "ime-bench"
if (ROOT / ".build" / "out").is_dir():
    product = Path(subprocess.check_output(
        ["swift", "build", "-c", "release", "--show-bin-path"], cwd=ROOT, text=True
    ).strip()) / "ime-bench"
    if product.is_file() and (not BINARY.is_file() or product.stat().st_mtime_ns > BINARY.stat().st_mtime_ns):
        BINARY = product
DICTIONARY = VENDOR / "dic" / "Dictionary"
ASSOCIATIONS = CACHE / "Associations.bin"
FLICK_WORDS = ASSOCIATIONS.with_name("FlickWords.bin")
STANDARD = CACHE / "Q5_K_M.gguf"


def datasets():
    mck = [json.loads(s) for s in fetch("items.jsonl").read_text().splitlines()]
    ajimee = json.loads(fetch("evaluation_items.json").read_text())
    if (len(mck) != 931 or len({x["set_id"] for x in mck}) != 400
            or len(ajimee) != 200 or sum(bool(x["context_text"]) for x in ajimee) != 100):
        raise ValueError("unexpected benchmark size")
    return mck, ajimee


def validate(row):
    candidates = row["candidates"]
    if (not candidates or any(not x or not isinstance(x, str) for x in candidates)
            or not row["primary"] or len(candidates) != len(set(candidates))
            or row["modelText"] not in candidates
            or min(row["promptTokens"], row["generatedTokens"], row["primaryNS"],
                   row["prefillNS"], row["forwardNS"]) <= 0
            or row["primaryNS"] + row["prefillNS"] + row["forwardNS"] > row["contextNS"]
            or not 0 <= row["cachedBytes"] <= 4 * 1024 * 1024):
        raise ValueError(f"invalid conversion or measurement at {row['id']}")


def convert(requests, weight=STANDARD, associations=True, binary=BINARY, replay=False, greedy=False, prefix=(), live=False):
    command = [*prefix, binary, DICTIONARY, weight]
    if associations:
        command.append(ASSOCIATIONS)
    if greedy:
        command.append("--greedy")
    if live or replay:
        command.append("--live" if live else "--replay")
    lines = "".join(json.dumps(x, ensure_ascii=False) + "\n" for x in requests)
    run = subprocess.run(command, input=lines, encoding="utf-8", stdout=subprocess.PIPE, check=True)
    results = [json.loads(line) for line in run.stdout.splitlines()]
    if not results or [r["id"] for r in results] != [x["id"] for x in requests]:
        raise ValueError("missing or out-of-order conversions")
    for row in results:
        validate(row)
    return results


def score_ajimee(items, results):
    counts = {"withContext": 0, "withoutContext": 0}
    for item, result in zip(items, results, strict=True):
        if result["candidates"][0] in item["expected_output"]:
            counts["withContext" if item["context_text"] else "withoutContext"] += 1
    return {**counts, "top1": sum(counts.values()) / len(items), "count": len(items)}


def mck_match(item, surface):
    return unicodedata.normalize("NFKC", surface) in {
        unicodedata.normalize("NFKC", text) for text in item["answers"]
    }


def jsonl(path, items):
    path.write_text("".join(json.dumps(x, ensure_ascii=False) + "\n" for x in items), encoding="utf-8")


def evaluation_inputs(weight=STANDARD, associations=True, binary=BINARY):
    dictionary = {
        path.relative_to(DICTIONARY).as_posix(): digest(path)
        for path in DICTIONARY.rglob("*") if path.is_file() and path.name != ".gitkeep"
    }
    if not dictionary:
        raise ValueError("missing evaluation dictionary")
    return {
        "binary": digest(binary), "model": digest(weight),
        "dictionary": hashlib.sha256(json.dumps(dictionary, sort_keys=True).encode()).hexdigest(),
        "associations": digest(ASSOCIATIONS) if associations else None,
        "flickWords": digest(FLICK_WORDS) if associations else None,
    }


def evaluate(directory, weight=STANDARD, associations=True, binary=BINARY, greedy=False):
    mck, ajimee = datasets()
    inputs = [{"id": x["id"], "reading": x["reading"], "left": x["context"]} for x in mck]
    inputs.extend({"id": "ajimee-" + str(x["index"]), "reading": x["input"],
                   "left": x["context_text"]} for x in ajimee)
    if len({x["id"] for x in inputs}) != len(inputs):
        raise ValueError("duplicate benchmark IDs")
    resources = evaluation_inputs(weight, associations, binary)
    results = convert(inputs, weight, associations, binary, greedy=greedy)
    if resources != evaluation_inputs(weight, associations, binary):
        raise ValueError("evaluation inputs changed during conversion")
    directory.mkdir(parents=True, exist_ok=True)
    jsonl(directory / "results.jsonl", results)
    mck_results = results[:len(mck)]
    predictions = directory / "mck.jsonl"
    jsonl(predictions, [{"id": row["id"], "candidates": row["candidates"]} for row in mck_results])
    report = directory / "mck-score.json"
    subprocess.run([sys.executable, "-I", fetch("score.py"), fetch("items.jsonl"), predictions,
                    "--json", report], check=True)
    scores = json.loads(report.read_text())
    if (scores["n_items"], scores["n_sets"]) != (931, 400):
        raise ValueError("incomplete official score")
    incorrect = [x for x, r in zip(mck, mck_results, strict=True)
                 if not mck_match(x, r["candidates"][0])]
    metrics = {
        "model": weight.name, "associations": associations, "greedy": greedy,
        "inputs": resources, "resultsSHA256": digest(directory / "results.jsonl"),
        "sets": scores["set"]["value"], "sentences": scores["overall"]["value"],
        "correctSets": 400 - len({x["set_id"] for x in incorrect}),
        "correctSentences": 931 - len(incorrect),
        "ajimee": score_ajimee(ajimee, results[len(mck):]),
        "outputs": len(results), "tokens": sum(r["generatedTokens"] for r in results),
        "maxCachedBytes": max(r["cachedBytes"] for r in results),
    }
    summary = json.dumps(metrics, ensure_ascii=False, indent=2)
    (directory / "scores.json").write_text(summary + "\n")
    print(summary)
    return metrics


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", type=Path, default=STANDARD)
    parser.add_argument("--binary", type=Path, default=BINARY)
    parser.add_argument("--output", type=Path, default=ROOT / ".bench" / "stage1")
    parser.add_argument("--without-associations", action="store_true")
    parser.add_argument("--greedy", action="store_true")
    parser.add_argument("--check-stage1", action="store_true", help="compare against the published v3.2 baseline")
    args = parser.parse_args()
    metrics = evaluate(args.output, args.model, not args.without_associations, args.binary, args.greedy)
    if args.check_stage1 and (metrics["correctSets"] < 179 or metrics["sentences"] < 0.72714737
                              or metrics["ajimee"]["top1"] < 0.695):
        sys.exit("Stage 1 below the v3.2 baseline")
