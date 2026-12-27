"""Compare two Release builds using real flicks, dictionary lookup, inference and commit."""
import argparse
import json
import os
from pathlib import Path
import platform
from statistics import median
import subprocess

from assets import CACHE, digest
from check_conversion import CASES, check_replay, replay_inputs
from evaluate import BINARY, STANDARD, convert, jsonl

WARMUP = 2


def measure(rows):
    keys = [t for row in rows for t in row["strokesNS"]]
    sums = {key: sum(r[key] for r in rows) for key in
            ("primaryNS", "contextNS", "commitNS", "prefillNS", "forwardNS", "generatedTokens", "promptTokens")}
    other = sums["contextNS"] - sums["primaryNS"] - sums["prefillNS"] - sums["forwardNS"]
    if other < 0 or sums["commitNS"] < sums["contextNS"]:
        raise ValueError("inconsistent component times")
    return {
        "p50": {
            "keyUs": median(keys) / 1e3,
            **{name + "Ms": median(r[name + "NS"] for r in rows) / 1e6
               for name in ("primary", "context", "commit")},
            "tokenMs": median(r["forwardNS"] / r["generatedTokens"] for r in rows) / 1e6,
        },
        "outputs": len(rows), "strokes": len(keys), "peakCache": max(r["cachedBytes"] for r in rows),
        "totals": dict(sums, otherNS=other),
    }


def summarize(runs):
    output = {}
    for arm in ("A", "B"):
        group = [r for r in runs if r["arm"] == arm]
        stats = {}
        for metric in group[0]["p50"]:
            values = [r["p50"][metric] for r in group]
            stats[metric] = [round(x, 6) for x in (median(values), min(values), max(values))]
        sums = {k: sum(r["totals"][k] for r in group) for k in group[0]["totals"]}
        n = sum(r["outputs"] for r in group)
        output[arm] = {
            "runs": len(group), "outputs": n, "strokes": sum(r["strokes"] for r in group),
            "tokens": sums["generatedTokens"], "inputs": sums["promptTokens"],
            "maxCache": max(r["peakCache"] for r in group), "p50MinMax": stats,
            "meanMs": {k[:-2]: round(v / n / 1e6, 6) for k, v in sums.items() if k.endswith("NS")},
            "shareOfContext": {k[:-2]: round(v / sums["contextNS"], 5) for k, v in sums.items()
                               if k in ("primaryNS", "prefillNS", "forwardNS", "otherNS")},
        }
    return output


def profile(command, inputs, directory, arm):
    data = directory / (arm + ".perf")
    prefix = ["perf", "record", "-F", "499", "-e", "cpu-clock:u", "-o", data, "--"]
    check_replay(convert(inputs, **command, replay=True, prefix=prefix))
    with (directory / (arm + ".txt")).open("w") as stream:
        subprocess.run(["perf", "report", "--stdio", "-i", data, "--sort", "symbol",
                        "--no-children", "--percent-limit", "0.3"], stdout=stream, check=True)
    data.unlink()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--before", type=Path, default=BINARY)
    parser.add_argument("--after", type=Path, default=BINARY)
    parser.add_argument("--before-model", type=Path, default=STANDARD)
    parser.add_argument("--after-model", type=Path, default=STANDARD)
    parser.add_argument("--legacy", action="store_true", help="use greedy decoding without associations for A")
    parser.add_argument("--live-before", action="store_true", help="let A wait for the real 180 ms timer")
    parser.add_argument("--live-after", action="store_true", help="let B wait for the real 180 ms timer")
    parser.add_argument("--runs", type=int, default=7)
    parser.add_argument("--cycles", type=int, default=12)
    parser.add_argument("--profile", action="store_true", help="record a separate Linux perf profile for each side")
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    if args.runs < 5 or args.cycles < 1:
        parser.error("need at least five pairs and one measured cycle")
    commands = {
        "A": dict(weight=args.before_model, binary=args.before, associations=not args.legacy,
                  greedy=args.legacy, live=args.live_before),
        "B": dict(weight=args.after_model, binary=args.after, live=args.live_after),
    }
    directory = args.output
    directory.mkdir(parents=True, exist_ok=True)
    inputs = replay_inputs(WARMUP + args.cycles)
    config = {
        "options": vars(args), "warmup": WARMUP, "cases": len(CASES), "host": platform.platform(),
        "swift": subprocess.check_output(["swift", "--version"], text=True).strip(),
        "cpu": sorted(os.sched_getaffinity(0)), "load": os.getloadavg(),
        "hashes": {str(p): digest(p) for p in
                   (args.before, args.after, args.before_model, args.after_model,
                    CACHE / "Associations.bin", CACHE / "FlickWords.bin")},
    }
    (directory / "config.json").write_text(json.dumps(config, default=str, indent=2) + "\n")
    if args.profile:
        for arm, command in commands.items():
            profile(command, inputs, directory, arm)
    runs = []
    for i in range(args.runs):
        for arm, command in commands.items():
            rows = convert(inputs, **command, replay=True)
            check_replay(rows)
            if command.get("live") and any(row["primaryNS"] < 180_000_000 for row in rows):
                raise ValueError("shortened live conversion delay")
            jsonl(directory / f"{i + 1}-{arm}.jsonl", rows)
            runs.append({"arm": arm, "pair": i + 1, **measure(rows[WARMUP * len(CASES):])})
    jsonl(directory / "runs.jsonl", runs)
    summary = json.dumps(summarize(runs), indent=2)
    (directory / "summary.json").write_text(summary + "\n")
    print(summary)


if __name__ == "__main__":
    main()
