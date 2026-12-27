import plistlib
import hashlib
import sys
import zipfile
from pathlib import PurePosixPath

app = "Payload/MainApp.app"
keyboard = app + "/PlugIns/Keyboard.appex"
expected = {app: "jp.personalime.MainApp", keyboard: "jp.personalime.MainApp.Keyboard"}

with zipfile.ZipFile(sys.argv[1]) as ipa:
    paths = [PurePosixPath(entry) for entry in ipa.namelist()]
    bundles = {str(p) for file in paths for p in (file, *file.parents)
               if p.suffix in (".app", ".appex", ".xpc", ".systemextension")}
    if bundles != set(expected):
        sys.exit(f"Unexpected app bundles: {sorted(bundles)}")
    if any("_CodeSignature" in p.parts or p.name == "embedded.mobileprovision" for p in paths):
        sys.exit("Expected an unsigned build")
    for path, identifier in expected.items():
        info = plistlib.loads(ipa.read(path + "/Info.plist"))
        if info["CFBundleIdentifier"] != identifier:
            sys.exit(f"Wrong App ID for {path}")
        binary = PurePosixPath(path).stem
        if info["CFBundleExecutable"] != binary or not ipa.getinfo(path + "/" + binary).file_size:
            sys.exit(f"Missing executable for {path}")
        if path == keyboard:
            extension = info["NSExtension"]
            if (extension["NSExtensionPointIdentifier"] != "com.apple.keyboard-service"
                    or extension["NSExtensionPrincipalClass"] != "Keyboard.KeyboardViewController"
                    or extension["NSExtensionAttributes"]["RequestsOpenAccess"] is not True):
                sys.exit("Invalid keyboard registration or full access")
            if "--engine" in sys.argv:
                for name, magic, low, high in [
                    ("Q5_K_M.gguf", b"GGUF", 22_000_000, 26_000_000),
                    ("Q8_0.gguf", b"GGUF", 58_415_808, 58_415_808),
                    ("Associations.bin", b"IME1", 18_271_826, 18_271_826),
                    ("FlickWords.bin", b"IME2", 2_455_523, 2_455_523),
                    ("Dictionary/louds/charID.chid", b"", 1, 10_000),
                    ("Notices.txt", b"", 1000, 500_000),
                ]:
                    data = ipa.read(path + "/" + name)
                    if not low <= len(data) <= high or not data.startswith(magic):
                        sys.exit(f"Invalid extension resource {name}")
                    print(name, len(data), hashlib.sha256(data).hexdigest())
        print(identifier)
print("2 App IDs, unsigned")
