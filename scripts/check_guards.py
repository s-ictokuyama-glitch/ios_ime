"""Exercise the distribution checks with valid and deliberately broken inputs."""

import plistlib
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path
from unittest.mock import patch

import prepare


def verify(command, message, success=False):
    run = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if (run.returncode == 0) != success or message not in run.stdout:
        sys.exit(f"Unexpected result for {command} ({run.returncode}): {run.stdout}")


def check_cpu_build(system, machine, target, product, *expected):
    with (
        patch("platform.system", return_value=system),
        patch("platform.machine", return_value=machine),
        patch("subprocess.run") as invoke,
    ):
        prepare.build(target, 1)
    configure, build = invoke.call_args_list
    if product not in build.args[0]:
        sys.exit(f"Missing {product} for {system} {machine}")
    keys = ("-DGGML_NATIVE=", "-DGGML_CPU_ARM_ARCH=", "-DCMAKE_OSX_SYSROOT=")
    options = [arg for arg in configure.args[0] if str(arg).startswith(keys)]
    if sorted(options) != sorted(expected):
        sys.exit(f"Unexpected {product} options for {system} {machine}: {options}")


check_cpu_build("Darwin", "arm64", "host", "llama-quantize", "-DGGML_NATIVE=OFF", "-DGGML_CPU_ARM_ARCH=armv8-a")
check_cpu_build("Darwin", "arm64", "ios", "llama", "-DGGML_NATIVE=OFF", "-DCMAKE_OSX_SYSROOT=iphoneos")
check_cpu_build("Darwin", "x86_64", "host", "llama-quantize")
check_cpu_build("Linux", "aarch64", "host", "llama-quantize")
check_cpu_build("Linux", "x86_64", "host", "llama-quantize")

with tempfile.TemporaryDirectory() as tmp:
    folder = Path(tmp)
    for token in ["URLSession", "NWConnection", "CFNetwork", "CFSocket", "SCNetworkReachability",
                  "socket", "connect", "nw_connection_create", "FoundationNetworking",
                  "getStreamsToHost", "CFReadStreamCreateWithFTPURL", "getnameinfo", "send"]:
        (folder / "Dependency.swift").write_text(f"{token}()\n")
        verify(["bash", "scripts/check_no_network.sh", tmp], f"forbidden {token}")
    for example, expected in [
        ('let data = try Data(contentsOf: URL(\n  string: address)!)', "URL("),
        ('let endpoint: URL = .init(string: address)!\nlet bytes = try Data(contentsOf: endpoint)', ".init("),
        ('let address = "https://example.invalid"', "https:"),
    ]:
        (folder / "Dependency.swift").write_text(example)
        verify(["bash", "scripts/check_no_network.sh", tmp], f"forbidden {expected}")
    (folder / "Dependency.swift").write_text('let data = try Data(contentsOf: URL(fileURLWithPath: path))')
    verify(["bash", "scripts/check_no_network.sh", tmp], "1 source files", success=True)

    ipa = folder / "test.ipa"
    command = [sys.executable, "scripts/check_ipa.py", str(ipa)]
    with zipfile.ZipFile(ipa, "w") as archive:
        app = "Payload/MainApp.app"
        for path, binary, name in [(app, "MainApp", "jp.personalime.MainApp"),
                                   (app + "/PlugIns/Keyboard.appex", "Keyboard", "jp.personalime.MainApp.Keyboard")]:
            info = {"CFBundleExecutable": binary, "CFBundleIdentifier": name}
            if binary == "Keyboard":
                info["NSExtension"] = plistlib.loads(Path("Keyboard/Info.plist").read_bytes())["NSExtension"]
                info["NSExtension"]["NSExtensionPrincipalClass"] = "Keyboard.KeyboardViewController"
            archive.writestr(path + "/Info.plist", plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
            archive.writestr(path + "/" + binary, b"fixture")
    verify(command, "2 App IDs", success=True)
    with zipfile.ZipFile(ipa, "a") as archive:
        archive.writestr(app + "/PlugIns/Extra.appex/Info.plist", b"")
    verify(command, "Unexpected app bundles")
print("Distribution checks rejected network calls and the third App ID")
