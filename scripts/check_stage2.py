from collections import Counter, defaultdict
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
import unicodedata
import unittest


ROOT = Path(__file__).resolve().parents[1]
BASELINE = ROOT / ".bench/stage1"
ASSETS = ROOT / ".assets"


def jsonl(path):
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines()]


def canonical(text):
    text = unicodedata.normalize("NFKC", text).casefold()
    return "".join(chr(ord(c) - 96) if "ァ" <= c <= "ヶ" else c for c in text if c.isalnum())


class Stage2(unittest.TestCase):
    def setUp(self):
        self.work = Path(self.enterContext(TemporaryDirectory()))

    def cli(self, *args, error=None):
        run = subprocess.run([sys.executable, ROOT / "scripts/stage2.py", *args],
                             encoding="utf-8", capture_output=True)
        self.assertEqual(run.returncode, 0 if error is None else 1, (args, run.stderr))
        if error is not None:
            self.assertNotIn("Traceback", run.stderr)
            self.assertIn(error, run.stderr)
        return run.stdout

    def test_analysis(self):
        output = self.work / "analysis"
        self.cli("analyze", "--baseline", BASELINE, "--output", output)
        report = json.loads((output / "analysis.json").read_text())["baseline"]
        markdown = (output / "analysis.md").read_text()
        scores = json.loads((BASELINE / "scores.json").read_text())
        for key in ("correctSets", "correctSentences"):
            self.assertEqual(report[key], scores[key])
        ajimee = scores["ajimee"]
        self.assertEqual(report["ajimee"], ajimee["withContext"] + ajimee["withoutContext"])

        predictions = {row["id"]: row["candidates"][0] for row in jsonl(BASELINE / "results.jsonl")}
        genres, types = {}, {}
        misses = defaultdict(list)
        for item in jsonl(ASSETS / "items.jsonl"):
            key = item["set_id"]
            genres[key] = item["genre"]
            types[key] = next(iter(item["tags"]), "同音異義語")
            guess = unicodedata.normalize("NFKC", predictions[item["id"]])
            if guess not in {unicodedata.normalize("NFKC", a) for a in item["answers"]}:
                misses[key].append(item["id"])
        self.assertEqual({r["setId"]: r["incorrectIds"] for r in report["failures"]}, misses)
        self.assertEqual(len(report["failures"]), 400 - scores["correctSets"])
        self.assertEqual(len(report["genres"]), 8)
        for field, names in (("genres", genres), ("types", types)):
            groups = report[field]
            self.assertEqual({k: v["sets"] for k, v in groups.items()}, Counter(names.values()))
            for name, group in groups.items():
                failed = [ids for key, ids in misses.items() if names[key] == name]
                self.assertEqual(group["failedSets"], len(failed))
                self.assertEqual(group["failedSentences"], sum(map(len, failed)))
                self.assertEqual(group["lowerCandidate"] + group["missingCandidate"],
                                 group["failedSentences"])
                self.assertIn(name, markdown)
        counts = Counter(types[key] for key in misses)
        priority = min(counts, key=lambda k: (-counts[k], k), default="")
        self.assertEqual(report["priority"], priority)

    def test_inconsistent_baseline(self):
        for name in ("results.jsonl", "scores.json", "mck-score.json"):
            with self.subTest(name=name):
                baseline = shutil.copytree(BASELINE, self.work / name)
                path = baseline / name
                if name == "results.jsonl":
                    lines = path.read_text().splitlines()
                    lines[0] = lines[1]
                    path.write_text("\n".join(lines) + "\n")
                else:
                    data = json.loads(path.read_text())
                    data["correctSets" if name == "scores.json" else "n_sets"] -= 1
                    path.write_text(json.dumps(data))
                output = self.work / "invalid"
                error = "IDs" if name == "results.jsonl" else "inconsistent"
                self.cli("analyze", "--baseline", baseline, "--output", output, error=error)
                self.assertFalse(output.exists())

    def test_same_name_different_input(self):
        files = {"model": "Q5_K_M.gguf", "associations": "Associations.bin", "flickWords": "FlickWords.bin"}
        for key, name in files.items():
            with self.subTest(name=name):
                baseline = shutil.copytree(BASELINE, self.work / key)
                path = baseline / "scores.json"
                scores = json.loads(path.read_text())
                self.assertEqual(scores["model"], files["model"])
                with (ASSETS / name).open("rb") as f:
                    self.assertEqual(scores["inputs"][key], hashlib.file_digest(f, "sha256").hexdigest())
                scores["inputs"][key] = "0" * 64
                path.write_text(json.dumps(scores))
                result = self.work / "analysis"
                self.cli("analyze", "--baseline", baseline, "--output", result, error="inputs do not match")
                self.assertFalse(result.exists())

    def test_ipa_changed_since_release(self):
        ipa = self.work / "PersonalIME.ipa"
        ipa.write_bytes(b"original")
        expected = "sha256:" + hashlib.sha256(ipa.read_bytes()).hexdigest()
        ipa.write_bytes(b"swapped")
        output = self.work / "result"
        common = ("--ipa", ipa, "--release-digest", expected, "--model", ASSETS / "Q5_K_M.gguf",
                  "--output", output)
        for args in (("compare",), ("ipa", "--comparison", BASELINE)):
            self.cli(*args, *common, error="IPA does not match the GitHub release digest")
            self.assertFalse(output.exists())

    def test_corpus(self):
        output = self.work / "extract"
        self.cli("extract", "--output", output)
        corpus = output / "corpus.jsonl"
        rows = jsonl(corpus)
        stats = json.loads((output / "overlap.json").read_text())
        self.assertEqual(stats["sha256"], hashlib.sha256(corpus.read_bytes()).hexdigest())
        audited = json.loads(self.cli("audit", "--corpus", corpus))
        support = defaultdict(set)
        for row in rows:
            support[row["reading"]].add(row["surface"])
        for row in rows:
            choices = row["candidates"]
            self.assertEqual(set(choices), support[row["reading"]])
            self.assertGreaterEqual(len(choices), 2)
            self.assertEqual(len(set(map(canonical, choices))), len(choices))
        for result in (stats, audited):
            self.assertEqual(result["rows"], len(rows))
            self.assertEqual(result["readings"], len(support))
            self.assertEqual(result["overlap"], {"mck": 0, "ajimee": 0})

        mck = jsonl(ASSETS / "items.jsonl")
        ajimee = json.loads((ASSETS / "evaluation_items.json").read_text())
        fields = ("sentence", "left", "reading", "surface")
        training = {canonical(row[k]) for row in rows for k in fields}
        for item in mck:
            texts = [item["context"], item["reading"], *item["answers"]]
            self.assertFalse(training.intersection(map(canonical, texts)))
        for item in ajimee:
            texts = [item["original_text"], item["context_text"], item["input"], *item["expected_output"]]
            self.assertFalse(training.intersection(map(canonical, texts)))

        changed = self.work / "changed.jsonl"

        def reject(examples, reason):
            changed.write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in examples))
            self.cli("audit", "--corpus", changed, error=reason)

        first = rows[0]
        group = [row for row in rows if row["reading"] == first["reading"]]
        reject([first], "unsupported spelling")
        forged = dict(first, source="train-s999999:" + first["source"].split(":")[1])
        reject([forged, *rows[1:]], "differs from the pinned public source")
        halfwidth = "ｻﾝｶｼﾃ､"
        self.assertEqual(canonical(halfwidth), canonical(mck[0]["reading"]))
        for text in (mck[0]["context"] + mck[0]["answers"][0], halfwidth,
                     ajimee[0]["original_text"], "・".join(ajimee[0]["input"])):
            reject([dict(first, sentence=first["sentence"] + text), *group[1:]], "benchmark overlap")
        both = halfwidth * 2 + ajimee[0]["original_text"]
        reject([dict(first, sentence=first["sentence"] + both), *group[1:]],
               "benchmark overlap: mck=1, ajimee=1")
        reject([dict(row, sentence=row["sentence"] + both) for row in group[:2]] + group[2:],
               "benchmark overlap: mck=2, ajimee=2")
        invisible = "\u200b".join(mck[0]["reading"])
        reject([dict(first, sentence=first["sentence"] + invisible), *group[1:]], "invalid corpus text")

        kanji_only = next(key for key, forms in support.items()
                          if all(any("一" <= c <= "龯" for c in form) for form in forms))
        replaced = [dict(r, reading=canonical(halfwidth)) for r in rows if r["reading"] == kanji_only]
        reject(replaced, "benchmark overlap")

    def test_colab(self):
        path = self.work / "stage2.ipynb"
        self.cli("colab", "--output", path)
        notebook = json.loads(path.read_text())
        self.assertEqual(notebook["metadata"]["accelerator"], "GPU")
        scripts = self.work / "scripts"
        scripts.mkdir()
        for cell in notebook["cells"]:
            if cell["cell_type"] == "code":
                code = compile("".join(cell["source"]), cell["id"], "exec")
                if cell["id"].startswith("source-"):
                    exec(code, {"scripts": scripts})
        files = list(scripts.iterdir())
        required = {"stage2.py", "stage2-requirements.txt", "zenz-compact.patch",
                    "stage2_teacher.py", "stage2_train.py", "stage2_gguf.py"}
        self.assertFalse(required.difference(p.name for p in files))
        for file in files:
            self.assertEqual(file.read_text(), (ROOT / "scripts" / file.name).read_text(), file.name)
        subprocess.run([sys.executable, scripts / "stage2.py", "train", "--help"],
                       check=True, stdout=subprocess.DEVNULL)


if __name__ == "__main__":
    unittest.main()
