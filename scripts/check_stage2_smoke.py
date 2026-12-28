"""Run the real Exner LM → Zenz → GGUF pipeline through the public CLIs on CPU."""
import argparse
import json
import math
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

from assets import digest
from check_conversion import check_replay, replay_inputs
from evaluate import CACHE, STANDARD, convert


def run(*args):
    return subprocess.run([sys.executable, Path(__file__).with_name("stage2.py"), *args],
                          text=True, stdout=subprocess.PIPE, check=True).stdout


def verify(output):
    corpus = output / "corpus.jsonl"
    result = json.loads(run("audit", "--corpus", corpus))
    manifest = json.loads((output / "manifest.json").read_text())
    stats = manifest["corpus"]
    assert result["overlap"] == stats["overlap"] == {"mck": 0, "ajimee": 0}
    assert result["rows"] == stats["rows"] > 0 and digest(corpus) == stats["sha256"]
    examples = {r["source"]: r for r in map(json.loads, corpus.read_text().splitlines())}
    labels = output / "labels.jsonl"
    records = [json.loads(line) for line in labels.read_text().splitlines()]
    assert digest(labels) == manifest["teacher"]["sha256"]
    assert len(records) == manifest["teacher"]["scored"]
    pair = []
    for r in records:
        row = examples[r["source"]]
        scores = r["scores"]
        assert len(row["candidates"]) == len(scores) and all(map(math.isfinite, scores))
        best, second = sorted(scores, reverse=True)[:2]
        assert r["target"] == row["candidates"][scores.index(best)]
        assert r["margin"] == best - second
        if r["selected"]:
            assert r["target"] == row["surface"] and r["margin"] >= .5
            pair.append(row)
    assert len(pair) == manifest["teacher"]["selected"] == 2
    assert pair[0]["reading"] == pair[1]["reading"] and pair[0]["left"] != pair[1]["left"]
    assert pair[0]["surface"] != pair[1]["surface"]
    training = manifest["training"]
    assert manifest["smoke"] and training["device"] == "cpu" and training["steps"] == 1
    assert training["trainedExamples"] == 2 and training["targetTokens"] >= 4
    assert training["changedParameters"] > 0 and math.isfinite(training["firstLoss"])
    checkpoint = digest(output / "student/model.safetensors")
    assert checkpoint == manifest["checkpointSHA256"]
    assert checkpoint != manifest["sources"]["student"][1]["model.safetensors"]
    for original in (STANDARD, CACHE / "Q8_0.gguf"):
        model = output / original.name
        checksum = digest(model)
        assert checksum != digest(original)
        assert manifest["weights"][model.name] == {"bytes": model.stat().st_size, "sha256": checksum}
        check_replay(convert(replay_inputs(1), weight=model, replay=True))
        print(model.name, checksum, "13 commits")
    print("CPU smoke passed", training)


def check_comparison(output, work, ipa, release_digest):
    model = output / STANDARD.name
    comparison = work / "comparison"
    cli = [sys.executable, Path(__file__).with_name("stage2.py")]
    source = ["--ipa", ipa, "--release-digest", release_digest] if ipa else []
    result = subprocess.run([*cli, "compare", "--model", model, "--output", comparison, *source])
    report = json.loads((comparison / "analysis.json").read_text())
    before = report["baseline"]
    after = report["candidate"]
    baseline = comparison / "baseline" / STANDARD.name if ipa else STANDARD
    assert before["inputs"]["model"] == digest(baseline)
    assert after["inputs"]["model"] == digest(model)
    assert before["inputs"]["model"] != after["inputs"]["model"]
    by_type = report["changes"]["types"]
    assert by_type.keys() == before["types"].keys() == after["types"].keys()
    for kind, change in by_type.items():
        missed = [{u["setId"] for u in run["failures"] if u["type"] == kind} for run in (before, after)]
        assert change["gained"] == len(missed[0] - missed[1])
        assert change["lost"] == len(missed[1] - missed[0])
    assert sum(x["gained"] - x["lost"] for x in by_type.values()) == after["correctSets"] - before["correctSets"]
    passed = (after["correctSets"] > before["correctSets"]
              and all(after["genres"][g]["failedSets"] <= entry["failedSets"]
                      for g, entry in before["genres"].items())
              and after["ajimeeWithContext"] >= before["ajimeeWithContext"]
              and after["ajimeeWithoutContext"] >= before["ajimeeWithoutContext"])
    assert report["accuracyPassed"] is passed and result.returncode == (0 if passed else 3)
    wrong = work / "wrong"
    failure = subprocess.run([*cli, "analyze", "--baseline", comparison / "candidate", "--output", wrong],
                             capture_output=True, text=True)
    assert failure.returncode == 1 and not wrong.exists() and "inputs do not match" in failure.stderr
    if ipa:
        copy = work / "device.ipa"
        original = digest(ipa)
        failure = subprocess.run([*cli, "ipa", "--model", model, "--comparison", comparison,
                                  "--output", copy, *source], capture_output=True, text=True)
        assert failure.returncode == 1 and not copy.exists() and "smoke runs" in failure.stderr
        pair = work / "single-pair"
        pair.mkdir()
        for name in (model.name, "overlap.json"):
            (pair / name).symlink_to((output / name).resolve())
        manifest = json.loads((output / "manifest.json").read_text())
        manifest["smoke"] = False
        manifest["teacher"]["scored"] = manifest["corpus"]["rows"]
        (pair / "manifest.json").write_text(json.dumps(manifest))
        (pair / "baseline").symlink_to(comparison / "candidate", target_is_directory=True)
        failure = subprocess.run([*cli, "ipa", "--model", pair / model.name, "--comparison", pair,
                                  "--output", copy, *source], capture_output=True, text=True)
        assert failure.returncode == 1 and not copy.exists()
        assert f"evaluation inputs do not match {pair / 'baseline'}," in failure.stderr, failure.stderr
        assert digest(ipa) == original
    print("Comparison verified", report["changes"])


if __name__ == "__main__":
    if not __debug__:
        sys.exit("run this test without -O")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, help="keep the smoke artifacts for comparison")
    parser.add_argument("--compare", action="store_true", help="also run both complete benchmarks")
    parser.add_argument("--ipa", type=Path, help="compare with this unsigned IPA and reject smoke packaging")
    parser.add_argument("--release-digest", help="sha256:… from the original GitHub release asset")
    args = parser.parse_args()
    if (args.ipa is None) != (args.release_digest is None):
        parser.error("provide --ipa and --release-digest together")
    with TemporaryDirectory() as directory:
        output = args.output or Path(directory) / "smoke"
        run("train", "--smoke", "--device", "cpu", "--output", output)
        verify(output)
        if args.compare or args.ipa:
            check_comparison(output, Path(directory), args.ipa, args.release_digest)
