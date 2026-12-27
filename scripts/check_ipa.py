import plistlib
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
        print(identifier)
print("2 App IDs, unsigned")
