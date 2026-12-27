#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
upstream=Engine/Vendor/azk/Sources
llama=Engine/Vendor/llama
python3 scripts/check_sources.py \
  "$upstream"/{CZenzBackend,EfficientNGram,KanaKanjiConverterModule,SwiftUtils} \
  Engine/Vendor/tokenizers/Sources "$llama"/{src,include} "$llama"/ggml/include \
  "$llama"/ggml/src/ggml-cpu "$llama"/ggml/src/*.{c,cpp,h}
