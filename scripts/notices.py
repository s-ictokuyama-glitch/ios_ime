"""Include license notices in the extension alongside the offline resources."""
from pathlib import Path
import sys

from assets import CACHE, VENDOR


def notices(checkouts):
    attribution = """PersonalIME

ZenzBackend v4 and AzooKeyKanaKanjiConverter by Miwa / Ensan and contributors
https://github.com/azooKey/AzooKeyKanaKanjiConverter
Adapted for bounded LOUDS, cooperative cancellation and the CPU-only backend.

llama.cpp by the ggml authors, HC4 port by azooKey
https://github.com/azooKey/llama.cpp
Modified to store and load compact Engram tables.

azooKey_dictionary_storage
https://github.com/ensan-hcl/azooKey_dictionary_storage
The reading index pairs selected dictionary entries with chiVe vector IDs.

swift-tokenizers by Hugging Face and contributors
https://github.com/ensan-hcl/swift-tokenizers
Removed nonlocal configuration and credentials lookup.

chiVe 1.3 mc90
Copyright (c) 2024 Works Applications Co., Ltd. All rights reserved.
https://github.com/WorksApplications/chiVe
Subset converted to a read-only four-bit word index under Apache License 2.0.

zenz-v3.5-xsmall-gguf by Miwa-Keita
https://huggingface.co/Miwa-Keita/zenz-v3.5-xsmall-gguf
The original Q8_0 model and the Q5_K_M adaptation with compact tables are
licensed under CC BY-SA 4.0. https://creativecommons.org/licenses/by-sa/4.0/
"""
    parts = [attribution]
    for name in ("azk", "llama", "dic", "tokenizers"):
        parts.append((VENDOR / name / "LICENSE").read_text())
    for project in ("Jinja", "swift-algorithms", "swift-collections", "swift-numerics"):
        folder = next(p for p in checkouts.iterdir() if p.name.lower() == project.lower())
        parts.extend([project, next(folder.glob("LICENSE*")).read_text()])
    (CACHE / "Notices.txt").write_text("\n\n".join(parts), encoding="utf-8")


if __name__ == "__main__":
    notices(Path(sys.argv[1]))
