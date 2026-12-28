"""Prepare the same CPU-only ZenzBackend v4 and resources for SwiftPM and Xcode."""
import argparse
import os
import platform
import shutil
import subprocess
import tempfile
from pathlib import Path

from assets import CACHE, ROOT, SOURCES, VENDOR, digest, fetch
from associations import build as build_associations
from flick_words import build as build_flick_words

ENGINE = ROOT / "Engine"
NATIVE = ENGINE / "Native"
PATCHES = {"azk": "azookey", "tokenizers": "tokenizers", "llama": "zenz-compact"}


def run(*args, cwd=ROOT, **kwargs):
    subprocess.run(args, check=True, cwd=cwd, **kwargs)


def unpack(name):
    archive = fetch(name + ".tgz")
    patch = ROOT / "scripts" / (PATCHES[name] + ".patch") if name in PATCHES else None
    version = SOURCES[archive.name][1] + (digest(patch) if patch else "")
    directory = VENDOR / name
    marker = directory / ".prepared"
    if marker.is_file() and marker.read_text() == version:
        return
    VENDOR.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=VENDOR) as temp:
        source = Path(temp) / "source"
        source.mkdir()
        run("tar", "xzf", archive, "--strip-components=1", "-C", source)
        if patch:
            with patch.open("rb") as stream:
                run("patch", "-s", "-p1", cwd=source, stdin=stream)
        (source / ".prepared").write_text(version)
        if directory.exists():
            directory.rename(Path(temp) / "old")
        source.rename(directory)


def build(target, jobs):
    ios = target == "ios"
    build_dir = CACHE / ("cpu-" + target)
    flags = [
        "-DCMAKE_BUILD_TYPE=Release", "-DBUILD_SHARED_LIBS=OFF", "-DLLAMA_CURL=OFF",
        "-DCMAKE_POSITION_INDEPENDENT_CODE=ON",
        "-DGGML_OPENMP=OFF", "-DGGML_METAL=OFF", "-DGGML_BACKEND_DL=OFF", "-DGGML_BLAS=OFF",
        "-DLLAMA_BUILD_TESTS=OFF", "-DLLAMA_BUILD_SERVER=OFF", "-DGGML_CCACHE=OFF",
    ]
    if ios:
        flags.extend([
            "-DCMAKE_SYSTEM_NAME=iOS", "-DCMAKE_OSX_SYSROOT=iphoneos",
            "-DCMAKE_OSX_ARCHITECTURES=arm64", "-DCMAKE_OSX_DEPLOYMENT_TARGET=17.0",
            "-DGGML_NATIVE=OFF", "-DLLAMA_BUILD_COMMON=OFF", "-DLLAMA_BUILD_EXAMPLES=OFF",
        ])
    elif platform.system() == "Darwin" and platform.machine() == "arm64":
        flags.extend(["-DGGML_NATIVE=OFF", "-DGGML_CPU_ARM_ARCH=armv8-a"])
    run("cmake", "-S", VENDOR / "llama", "-B", build_dir, *flags)
    run("cmake", "--build", build_dir, "--target", "llama" if ios else "llama-quantize",
        "--parallel", str(jobs))
    return build_dir


def archive(build_dir):
    NATIVE.mkdir(exist_ok=True)
    libs = ["src/libllama.a", "ggml/src/libggml.a", "ggml/src/libggml-cpu.a", "ggml/src/libggml-base.a"]
    output = NATIVE / "libZenzCPU.a"
    if platform.system() == "Darwin":
        run("xcrun", "libtool", "-static", "-o", output, *libs, cwd=build_dir)
    else:
        commands = ["create libZenzCPU.a", *("addlib " + lib for lib in libs), "save", "end"]
        run("ar", "-M", input="\n".join(commands) + "\n", text=True, cwd=build_dir)
        shutil.copy2(build_dir / "libZenzCPU.a", output)
    # SwiftPM otherwise reuses an executable linked to yesterday's static archive.
    revision = VENDOR / "azk/Sources/CZenzBackend/BuildRevision.h"
    revision.write_text(f'#define AZK_REVISION "v4-{digest(output)[:16]}"\n')


def quantize(tool, source, destination, kind):
    with tempfile.TemporaryDirectory(dir=destination.parent) as temp:
        result = Path(temp) / destination.name
        run(tool, "--allow-requantize", "--token-embedding-type", "q8_0", source, result, kind, "2")
        if kind == "Q5_K_M" and not 22_000_000 <= result.stat().st_size <= 26_000_000:
            raise ValueError(f"unexpected {kind} size {result.stat().st_size}")
        result.replace(destination)
    print(destination.name, destination.stat().st_size, digest(destination))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--ios", action="store_true")
    parser.add_argument("--bench", action="store_true")
    parser.add_argument("--jobs", type=int, default=min(os.cpu_count() or 1, 4))
    args = parser.parse_args()
    if args.ios and platform.system() != "Darwin":
        parser.error("--ios requires the iPhoneOS SDK")
    for name in ("azk", "dic", "tokenizers", "llama"):
        unpack(name)
    swift = ENGINE / "Converter" / "Upstream"
    if not swift.exists():
        swift.symlink_to("../Vendor/azk/Sources/KanaKanjiConverterModule", target_is_directory=True)
    if args.bench:
        for name in ("v3.2.gguf", "items.jsonl", "evaluation_items.json", "score.py"):
            fetch(name)
    high = fetch("Q8_0.gguf")
    build_associations()
    build_flick_words()
    host = build("host", args.jobs)
    quantize(host / "bin/llama-quantize", high, CACHE / "Q5_K_M.gguf", "Q5_K_M")
    archive(build("ios", args.jobs) if args.ios else host)
    if args.ios:
        (CACHE / "Notices.txt").touch()


if __name__ == "__main__":
    main()
