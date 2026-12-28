import json
from pathlib import Path


SOURCES = (
    "assets.py", "associations.py", "flick_words.py", "prepare.py", "evaluate.py",
    "zenz-compact.patch", "stage2.py", "stage2_corpus.py", "stage2_sources.py",
    "stage2_train.py", "stage2_teacher.py", "stage2_gguf.py", "stage2-requirements.txt",
)


def _cell(name: str, source: str, *, markdown: bool = False) -> dict:
    cell = {
        "id": name,
        "cell_type": "markdown" if markdown else "code",
        "metadata": {},
        "source": source.strip().splitlines(keepends=True),
    }
    if not markdown:
        cell.update(execution_count=None, outputs=[])
    return cell


def _source_cell(name: str) -> dict:
    source = Path(__file__).with_name(name)
    if source.is_symlink():
        raise ValueError(f"リンクはノートブックに含められません: {name}")
    lines = source.read_text(encoding="utf-8").splitlines(keepends=True)
    literals = "\n".join(f"    {line!r}" for line in lines or [""])
    return _cell("source-" + name.replace(".", "-"), f'''
(scripts / "{name}").write_text(
{literals},
    encoding="utf-8", newline="\\n"
)
''')


def write_notebook(path: Path) -> None:
    cells = [
        _cell("instructions", """
# Stage 2 の文脈補正モデルを作る

Colab で L4 か A100 の GPU ランタイムを選び、すべてのセルを上から実行します。
本学習には GPU の利用枠を使います。CPU で動作だけを確認する場合は、
CPU ランタイムを選び、最初の設定を `SMOKE = True` に変えてください。

このノートブックには学習用のコードが含まれます。非公開のまま扱ってください。
GitHub のトークンや Google Drive への接続は不要です。
公開データとモデルは実行時に取得します。やり直すときは最初から実行してください。
""", markdown=True),
        _cell("settings", "SMOKE = False"),
        _cell("workspace", """
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

work = Path(tempfile.mkdtemp(prefix="stage2-"))
scripts = work / "scripts"
scripts.mkdir()
print(work)
"""),
        _cell("sources", """
## 学習用のファイルを展開する

各セルは一時ディレクトリの `scripts/` にファイルを 1 つずつ書き出します。
""", markdown=True),
        *(_source_cell(name) for name in SOURCES),
        _cell("environment", """
## 専用の Python 環境を作る

量子化に必要なビルドツールを確認し、仮想環境に PyTorch と依存パッケージを入れます。
""", markdown=True),
        _cell("install", """
tools = ["cmake", "make", "cc", "c++", "patch", "curl", "tar"]
if not SMOKE:
    tools.append("nvidia-smi")
missing = [name for name in tools if not shutil.which(name)]
if missing:
    raise RuntimeError("ランタイムに必要なコマンドがありません。 " + ", ".join(missing))
if not SMOKE:
    subprocess.run(["nvidia-smi", "-L"], check=True)

env = dict(os.environ, HOME=str(work), TMPDIR=str(work), PYTHONNOUSERSITE="1")
env.pop("PYTHONPATH", None)
venv = work / ".venv"
python = venv / "bin" / "python"

def run(*args):
    subprocess.run(args, cwd=work, env=env, check=True)

run(sys.executable, "-m", "venv", "--without-pip", venv)
pip = [sys.executable, "-m", "pip", "--isolated", "--python", python, "install", "--no-cache-dir"]
index = "cpu" if SMOKE else "cu126"
run(*pip, "torch==2.9.1", "--index-url", f"https://download.pytorch.org/whl/{index}")
run(*pip, "-r", "scripts/stage2-requirements.txt")
"""),
        _cell("training", """
## 追加学習と量子化を実行する

CLI が MCK-Bench 400 と AJIMEE-Bench に重なる訓練例を除外します。
Exner LM を教師として左文脈に合う表記を選び、zenz-v3.5-xsmall を追加学習します。
CPU の動作確認で作ったモデルはキーボードに組み込まないでください。
""", markdown=True),
        _cell("train", """
result = archive = None
args = ["--smoke", "--device", "cpu"] if SMOKE else [
    "--device", "cuda", "--epochs", "1", "--batch-size", "8", "--learning-rate", "1e-5", "--seed", "91"
]
run(python, "-u", "scripts/stage2.py", "train", "--output", "result", *args)
result = work / "result"
"""),
        _cell("package", """
import hashlib
import json
import zipfile

archive = None
manifest = json.loads((result / "manifest.json").read_text(encoding="utf-8"))
bundle = work / ("stage2-smoke.zip" if manifest["smoke"] else "stage2.zip")
with zipfile.ZipFile(bundle, "w") as output:
    for name in ("Q5_K_M.gguf", "Q8_0.gguf", "manifest.json", "overlap.json"):
        output.write(result / name, arcname=name)
with bundle.open("rb") as stream:
    print(bundle.name, "SHA-256", hashlib.file_digest(stream, "sha256").hexdigest())
archive = bundle
"""),
        _cell("verification", """
## ZIP を保存して候補モデルを検証する

最後のセルで ZIP をダウンロードします。ランタイムを終了する前に保存を確認してください。
ダウンロードだけをやり直すには、最後のセルを再実行します。

手元で ZIP の SHA-256 を照合し、展開します。`docs/stage2.md` に従って CLI で
Stage 1 と精度を比較し、iPhone 実機で応答速度と常駐メモリを確認してから採用を判断します。
""", markdown=True),
        _cell("download", """
from google.colab import files

files.download(str(archive))
"""),
    ]
    notebook = {
        "nbformat": 4, "nbformat_minor": 5,
        "metadata": {
            "kernelspec": {"name": "python3", "display_name": "Python 3", "language": "python"},
            "accelerator": "GPU",
        },
        "cells": cells,
    }
    with path.open("x", encoding="utf-8", newline="\n") as output:
        json.dump(notebook, output, ensure_ascii=False, indent=1)
        output.write("\n")
