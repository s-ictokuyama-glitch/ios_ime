import os
from pathlib import Path
import sys
import tempfile

import prepare
from assets import VENDOR, digest


def quantize(checkpoint: Path, destination: Path, jobs: int) -> dict:
    prepare.unpack("llama")
    llama = VENDOR / "llama"
    source = (llama / "convert_hf_to_gguf.py").read_text(encoding="utf-8")
    router = '        if new_name.endswith((".hc_attn_router.weight", ".hc_ffn_router.weight")):'
    if source.count(router) != 1:
        raise ValueError("expected one ZenzHC4 router rule in convert_hf_to_gguf.py")
    stage1_f16 = (
        '        if new_name.startswith("blk.1.engram_") or new_name.endswith(".ffn_gate_inp.weight"):\n'
        '            return gguf.GGMLQuantizationType.F16\n'
    )
    tool = prepare.build("host", jobs) / "bin/llama-quantize"
    with tempfile.TemporaryDirectory(dir=destination) as temp:
        work = Path(temp)
        converter = work / "convert_hf_to_gguf.py"
        converter.write_text(source.replace(router, stage1_f16 + router), encoding="utf-8")
        # gguf-py infers general.basename from the directory even with --model-name.
        hf = work / "hf"
        hf.symlink_to(checkpoint.resolve(), target_is_directory=True)
        high, compact = destination / "Q8_0.gguf", destination / "Q5_K_M.gguf"
        prepare.run(
            sys.executable, converter, hf, "--outtype", "q8_0", "--model-name", "Hf",
            "--outfile", high, env={**os.environ, "PYTHONPATH": str(llama / "gguf-py")},
        )
        prepare.quantize(tool, high, compact, "Q5_K_M")
        return {
            path.name: {"bytes": path.stat().st_size, "sha256": digest(path)}
            for path in (high, compact)
        }
