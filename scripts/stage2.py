"""Analyze the released keyboard and distill a separate, offline evaluation candidate."""
import argparse
from importlib.metadata import version
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
from zipfile import BadZipFile

from assets import digest, SOURCES as BASE_SOURCES
from evaluate import datasets, jsonl
from stage2_corpus import audit, corpus
from stage2_sources import SOURCES, inputs


def write(path, data):
    path.write_text(json.dumps(data, ensure_ascii=False, allow_nan=False, indent=2) + "\n", encoding="utf-8")


def verify(path, mck, ajimee):
    rows = [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines()]
    result = audit(rows, mck, ajimee)
    with TemporaryDirectory() as temp:
        _, stats = corpus(Path(temp), mck, ajimee)
    if digest(path) != stats["sha256"]:
        raise ValueError("corpus differs from the pinned public source")
    return result


def distill(args, output, rows, stats):
    from stage2_teacher import label
    from stage2_train import train
    from stage2_gguf import quantize

    decisions, examples = label(inputs("teacher"), rows, args.smoke)
    jsonl(output / "labels.jsonl", decisions)
    source = {r["source"]: r for r in rows}
    selected = [source[d["source"]] for d in decisions if d["selected"]]
    if sorted((r["left"], r["reading"], r["surface"]) for r in selected) != sorted(
        (e["left"], e["reading"], e["target"]) for e in examples
    ):
        raise ValueError("unverified training examples")

    checkpoint = output / "student"
    training = train(inputs("student"), examples, checkpoint, device=args.device,
                     batch_size=2 if args.smoke else args.batch_size, epochs=1 if args.smoke else args.epochs,
                     learning_rate=args.learning_rate, seed=args.seed)
    weights = quantize(checkpoint, output, args.jobs)
    return {
        "smoke": args.smoke, "corpus": stats, "sources": SOURCES,
        "teacher": {
            "scored": len(decisions), "selected": len(selected),
            "agreed": sum(d["target"] == source[d["source"]]["surface"] for d in decisions),
            "readings": len({x["reading"] for x in examples}),
            "sha256": digest(output / "labels.jsonl"),
        },
        "training": training, "checkpointSHA256": digest(checkpoint / "model.safetensors"),
        "weights": weights, "llama": BASE_SOURCES["llama.tgz"], "python": sys.version.split()[0],
        "packages": {k: version(k) for k in (
            "torch", "numpy", "onnxruntime", "transformers", "safetensors", "tokenizers"
        )},
    }


def report(args, output, mck, ajimee):
    from stage2_report import analyze

    if args.command == "analyze":
        return analyze(args.baseline, output, mck, ajimee)
    from evaluate import STANDARD, evaluate

    before, after = output / "baseline", output / "candidate"
    baseline = STANDARD
    if args.ipa:
        from stage2_ipa import extract_standard
        baseline = extract_standard(args.ipa, before, args.release_digest)
    evaluate(before, baseline)
    evaluate(after, args.model)
    return analyze(before, output, mck, ajimee, (after, args.model), standard=baseline)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    command = parser.add_subparsers(dest="command", required=True)
    output = argparse.ArgumentParser(add_help=False)
    output.add_argument("--output", required=True, type=Path)
    command.add_parser("extract", parents=[output])
    command.add_parser("audit").add_argument("--corpus", required=True, type=Path)
    command.add_parser("analyze", parents=[output]).add_argument("--baseline", required=True, type=Path)
    comparison = command.add_parser("compare", parents=[output])
    comparison.add_argument("--model", required=True, type=Path)
    comparison.add_argument("--ipa", type=Path, help="evaluate the Stage 1 weights in this unsigned IPA")
    comparison.add_argument("--release-digest", help="sha256:… from the original GitHub release asset")
    command.add_parser("colab", parents=[output])
    ipa = command.add_parser("ipa", parents=[output])
    ipa.add_argument("--release-digest", required=True, help="sha256:… from the original GitHub release asset")
    for name in ("--ipa", "--model", "--comparison"):
        ipa.add_argument(name, type=Path, required=True)
    trainer = command.add_parser("train", parents=[output])
    trainer.add_argument("--device", choices=("cpu", "cuda"), default="cpu")
    trainer.add_argument("--smoke", action="store_true", help="one contrasting pair, one optimizer step")
    trainer.add_argument("--batch-size", type=int, default=8)
    trainer.add_argument("--epochs", type=int, default=1)
    trainer.add_argument("--learning-rate", type=float, default=1e-5)
    trainer.add_argument("--seed", type=int, default=91)
    trainer.add_argument("--jobs", type=int, default=2)
    args = parser.parse_args()

    if args.command == "compare" and (args.ipa is None) != (args.release_digest is None):
        parser.error("provide --ipa and --release-digest together")
    if args.command == "audit":
        print(json.dumps(verify(args.corpus, *datasets()), ensure_ascii=False))
        return 0
    dest = args.output.absolute()
    if dest.exists() or dest.is_symlink():
        parser.error(f"output already exists: {dest}")
    dest.parent.mkdir(parents=True, exist_ok=True)
    if args.command == "ipa":
        from stage2_ipa import package
        package(args.ipa, args.model, args.comparison, dest, args.release_digest)
        print(dest)
        return 0
    if args.command == "colab":
        from stage2_colab import write_notebook
        write_notebook(dest)
        print(dest)
        return 0
    if args.command == "train" and args.jobs < 1:
        parser.error("--jobs must be positive")
    mck, ajimee = datasets()
    passed = True
    with TemporaryDirectory(dir=dest.parent) as temp:
        result = Path(temp) / "result"
        result.mkdir()
        if args.command in {"analyze", "compare"}:
            analysis = report(args, result, mck, ajimee)
            if args.command == "compare":
                passed = analysis["accuracyPassed"]
                print("accuracyPassed", passed)
        else:
            rows, stats = corpus(result, mck, ajimee)
            write(result / "overlap.json", stats)
            print(json.dumps(stats, ensure_ascii=False), flush=True)
            if args.command == "train":
                manifest = distill(args, result, rows, stats)
                write(result / "manifest.json", manifest)
                print(json.dumps(manifest["training"], ensure_ascii=False))
        result.rename(dest)
    print(dest)
    return 0 if passed else 3


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, OSError, BadZipFile) as error:
        sys.exit(str(error))
