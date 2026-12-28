from copy import copy
from hashlib import sha256
import json
from pathlib import Path
import re
import stat
import subprocess
import sys
from tempfile import TemporaryDirectory
import zipfile

from assets import SOURCES, digest
from evaluate import ASSOCIATIONS, DICTIONARY, FLICK_WORDS, STANDARD, datasets
from stage2_corpus import corpus
from stage2_report import analyze
from stage2_sources import SOURCES as TRAINING_SOURCES


KEYBOARD = "Payload/MainApp.app/PlugIns/Keyboard.appex/"
NOTICE = b"""

Q5_K_M.gguf for Stage 2 device testing
Adapted from zenz-v3.5-xsmall by Miwa-Keita, fine-tuned and requantized.
https://huggingface.co/Miwa-Keita/zenz-v3.5-xsmall
Training examples derived from UD Japanese GSD (Google UDT and UD contributors).
https://github.com/UniversalDependencies/UD_Japanese-GSD
The model adaptation and UD annotations are licensed under CC BY-SA 4.0.
https://creativecommons.org/licenses/by-sa/4.0/
Labels selected with Exner LM v1 by xoughn (MIT).
https://huggingface.co/xoughn/exner-lm-v1
"""


def _read(path):
    return json.loads(path.read_text(encoding="utf-8"))


def _verify_training(model, weights, work, data):
    manifest = _read(model.with_name("manifest.json"))
    if manifest["smoke"] is not False:
        raise ValueError("smoke runs are not eligible for device testing")
    if (manifest["weights"][STANDARD.name] != weights
            or manifest["sources"] != {k: list(v) for k, v in TRAINING_SOURCES.items()}
            or manifest["llama"] != list(SOURCES["llama.tgz"])):
        raise ValueError("model or training inputs do not match the manifest")

    _, stats = corpus(work, *data)
    for record in (manifest["corpus"], _read(model.with_name("overlap.json"))):
        if (record != stats or record["overlap"] != {"mck": 0, "ajimee": 0}
                or any(type(n) is not int for n in record["overlap"].values())):
            raise ValueError("inconsistent training corpus or benchmark overlap")

    teacher, train = manifest["teacher"], manifest["training"]
    selected, batch, epochs = teacher["selected"], train["batchSize"], train["epochs"]
    if (not all(type(teacher[k]) is int for k in ("scored", "selected", "agreed", "readings"))
            or teacher["scored"] != stats["rows"] or not 2 <= selected <= teacher["agreed"] <= teacher["scored"]
            or not 0 < teacher["readings"] <= min(selected // 2, stats["readings"])
            or not re.fullmatch("[0-9a-f]{64}", teacher["sha256"])):
        raise ValueError("incomplete teacher selection")
    counts = ("batchSize", "epochs", "examples", "trainedExamples", "changedParameters", "steps", "targetTokens")
    if (not all(type(train[k]) is int and train[k] > 0 for k in counts)
            or train["examples"] != selected or train["trainedExamples"] != selected * epochs
            or train["steps"] != ((selected + batch - 1) // batch) * epochs
            or train["targetTokens"] <= train["trainedExamples"]
            or not re.fullmatch("[0-9a-f]{64}", manifest["checkpointSHA256"])
            or manifest["checkpointSHA256"] == TRAINING_SOURCES["student"][1]["model.safetensors"]):
        raise ValueError("incomplete student training")


def _candidate(model, comparison, work, standard):
    if model.name != STANDARD.name or not 22_000_000 <= model.stat().st_size <= 26_000_000:
        raise ValueError("expected trained Q5_K_M.gguf")
    content = model.read_bytes()
    candidate = sha256(content).hexdigest()
    if not content.startswith(b"GGUF") or candidate in {digest(standard), digest(STANDARD)}:
        raise ValueError("invalid or unchanged model")
    data = datasets()
    _verify_training(model, {"bytes": len(content), "sha256": candidate}, work, data)
    report = analyze(comparison / "baseline", work, *data, (comparison / "candidate", model),
                     standard=standard)
    if (not report["accuracyPassed"] or report["candidate"]["inputs"]["model"] != candidate
            or report != _read(comparison / "analysis.json")):
        raise ValueError("candidate failed the accuracy check or the saved analysis differs")
    return content


def _check_ipa(path):
    try:
        subprocess.run([sys.executable, Path(__file__).with_name("check_ipa.py"), path, "--engine"],
                       capture_output=True, check=True, text=True)
    except subprocess.CalledProcessError as error:
        message = error.stderr.strip() or "archive check failed"
        raise ValueError(f"invalid unsigned IPA: {message.splitlines()[-1]}") from error


def extract_standard(ipa: Path, directory: Path, release_digest: str) -> Path:
    if "sha256:" + digest(ipa) != release_digest:
        raise ValueError("IPA does not match the GitHub release digest")
    _check_ipa(ipa)
    expected = {KEYBOARD + path.name: digest(path)
                for path in (ASSOCIATIONS, FLICK_WORDS)}
    expected[KEYBOARD + "Q8_0.gguf"] = SOURCES["Q8_0.gguf"][1]
    prefix = KEYBOARD + "Dictionary/"
    expected.update({prefix + path.relative_to(DICTIONARY).as_posix(): digest(path)
                     for path in DICTIONARY.rglob("*") if path.is_file() and path.name != ".gitkeep"})
    seen = set()
    with zipfile.ZipFile(ipa) as source:
        for entry in source.infolist():
            name = entry.filename
            key = name.removesuffix("/").casefold()
            if (key in seen or name != entry.orig_filename or "\\" in name
                    or any(part in ("", ".", "..", "_codesignature", "embedded.mobileprovision")
                           for part in key.split("/"))
                    or stat.S_ISLNK(entry.external_attr >> 16)):
                raise ValueError(f"duplicate or unsafe IPA path {name}")
            seen.add(key)
            placeholder = name.endswith("/.gitkeep") and not entry.file_size
            if name in expected or (name.startswith(prefix) and not entry.is_dir() and not placeholder):
                if expected.pop(name, None) != sha256(source.read(entry)).hexdigest():
                    raise ValueError(f"IPA resource differs from Stage 1: {name}")
        if expected:
            raise ValueError(f"missing IPA resource {next(iter(expected))}")
        if NOTICE in source.read(KEYBOARD + "Notices.txt"):
            raise ValueError("expected the original Stage 1 IPA")
        directory.mkdir(exist_ok=True)
        path = directory / STANDARD.name
        with path.open("xb") as file:
            file.write(source.read(KEYBOARD + STANDARD.name))
        return path


def _copy_ipa(ipa, content, staged):
    with zipfile.ZipFile(ipa) as source, zipfile.ZipFile(staged, "x") as target:
        target.comment = source.comment
        for entry in source.infolist():
            data = content if entry.filename == KEYBOARD + STANDARD.name else source.read(entry)
            if entry.filename == KEYBOARD + "Notices.txt":
                data += NOTICE
            target.writestr(copy(entry), data)
    _check_ipa(staged)


def package(ipa: Path, model: Path, comparison: Path, output: Path, release_digest: str) -> None:
    if output.exists() or output.is_symlink():
        raise FileExistsError(output)
    output.parent.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory(dir=output.parent) as temp:
        work = Path(temp)
        staged = work / "test.ipa"
        try:
            standard = extract_standard(ipa, work, release_digest)
            content = _candidate(model, comparison, work, standard)
            _copy_ipa(ipa, content, staged)
            if "sha256:" + digest(ipa) != release_digest:
                raise ValueError("source IPA changed during packaging")
        except (KeyError, TypeError, zipfile.BadZipFile) as error:
            raise ValueError(f"invalid device test inputs: {error}") from error
        output.hardlink_to(staged)
