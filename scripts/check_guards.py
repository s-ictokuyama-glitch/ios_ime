"""Exercise the distribution checks with valid and deliberately broken inputs."""

import plistlib
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path


def verify(command, message, success=False):
    run = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if (run.returncode == 0) != success or message not in run.stdout:
        sys.exit(f"Unexpected result for {command} ({run.returncode}): {run.stdout}")


with tempfile.TemporaryDirectory() as tmp:
    folder = Path(tmp)
    for token in ["URLSession", "NWConnection", "CFNetwork", "CFSocket", "SCNetworkReachability",
                  "socket", "connect", "nw_connection_create", "FoundationNetworking",
                  "getStreamsToHost", "CFReadStreamCreateWithFTPURL", "getnameinfo", "send"]:
        (folder / "Dependency.swift").write_text(f"{token}()\n")
        verify(["bash", "scripts/check_no_network.sh", tmp], f"forbidden {token}")
    (folder / "Dependency.swift").write_text(
        'let bytes = try Data(contentsOf: URL(\n  string: "https://example.invalid")!)\n'
    )
    verify(["bash", "scripts/check_no_network.sh", tmp], "forbidden URL(")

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
