"""Pinned build inputs. None of the download code belongs to the keyboard."""
import hashlib
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / ".assets"
VENDOR = ROOT / "Engine" / "Vendor"
MCK = "https://huggingface.co/datasets/xoughn/mck-bench/resolve/831aa92b3a28b2b531755c7592dfebaaded434ac"
AJIMEE = "https://raw.githubusercontent.com/azooKey/AJIMEE-Bench/401666cd56d1a570c2021798b64b6da4396bfd45"
MODELS = "https://huggingface.co/Miwa-Keita"
ARCHIVES = "https://codeload.github.com"

SOURCES = {
    "chive.tgz": (
        "https://sudachi.s3-ap-northeast-1.amazonaws.com/chive/chive-1.3-mc90.tar.gz",
        "885c7db3b8cd8ad1311ac32eafc874007f45010791b3c1f1e934a2aa0c7d22b0",
    ),
    "azk.tgz": (
        f"{ARCHIVES}/azooKey/AzooKeyKanaKanjiConverter/tar.gz/6da817432df43103904332a237a424a1ff015d14",
        "0cd1a2e14e1537dc3cf5c44d396ed03ff53f950dde8f077ec3d24cbb3788c4a9",
    ),
    "dic.tgz": (
        f"{ARCHIVES}/ensan-hcl/azooKey_dictionary_storage/tar.gz/b96b78357d5697eea1809850aad0a8032995aa65",
        "19a25e4342a351dc18a712aa777c26aeb92acf2b084854a0292e99930981e906",
    ),
    "llama.tgz": (
        f"{ARCHIVES}/azooKey/llama.cpp/tar.gz/1d50055985c521dde0d784f042b8fbc5fcd6958e",
        "140fb8c329e4f7f36bed3de7107fde362418f546b4c72dce19cb3dc27b3d35af",
    ),
    "tokenizers.tgz": (
        f"{ARCHIVES}/ensan-hcl/swift-tokenizers/tar.gz/4a606f66e0cc4d7d9f0197649e812f7fc86a4c34",
        "c5201bd2b2ac5e7bdd28d5ccf8075edfd6a8bc1398ec1c99892773c706b1fb4d",
    ),
    "v3.2.gguf": (
        f"{MODELS}/zenz-v3.2-xsmall-gguf/resolve/42cab8392a3727d1cf80932cf2275b7d523fbb9f/ggml-model-Q5_K_M.gguf",
        "00c64b3d318045a708d0cad5434faccab10f5481a49e6362864551fd0995fa58",
    ),
    "Q8_0.gguf": (
        f"{MODELS}/zenz-v3.5-xsmall-gguf/resolve/3f1dd14ab8e172e9be09ed02b9772678b9b5705a/ggml-model-Q8_0.gguf",
        "47267b1158ef284d6b1229afd96c66ac6e1c520c41f73219792c49c9381df64b",
    ),
    "items.jsonl": (
        f"{MCK}/items.jsonl",
        "e80cfc8499f9bc64b027dc8560c42ca602e4bc7b8ed32ad8eaea69378451f126",
    ),
    "score.py": (
        f"{MCK}/score.py",
        "6f58ff8b5ba459e5d0afd27ea142f14f2412e0756280a766c0eb5f6222a3d5b8",
    ),
    "evaluation_items.json": (
        f"{AJIMEE}/JWTD_v2/v1/evaluation_items.json",
        "e9eb668fd6aa14b1e26436f429b5550108af0a1dfd443b8cea0bcb3ab3028fca",
    ),
}


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def fetch(name):
    return fetch_verified(CACHE / name, *SOURCES[name])


def fetch_verified(path, url, expected):
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.is_file() and digest(path) == expected:
        return path
    with tempfile.TemporaryDirectory(dir=path.parent) as directory:
        download = Path(directory) / path.name
        subprocess.run(["curl", "-fsSL", "--retry", "3", url, "-o", download], check=True)
        if digest(download) != expected:
            raise ValueError(f"SHA-256 mismatch for {path.name}")
        download.replace(path)
    return path
