import plistlib
import re
import sys
from pathlib import Path

source_types = {".swift", ".m", ".mm", ".h", ".hpp", ".c", ".cpp", ".cc", ".cxx", ".modulemap"}
network = re.compile(
    r"\b(?:NS)?(?:URLSession\w*|URLConnection\w*|URLRequest\w*|NetService\w*|StreamSocket)\b"
    r"|\b(?:CFNetwork\w*|CFHTTP\w*|CFSocket\w*|CFHost\w*|CFNetService\w*|SCNetwork\w*)\b"
    r"|\b(?:CF\w*StreamCreate\w*(?:Socket|HTTP|FTP)\w*|getStreamsToHost|URLComponents)\b"
    r"|\b(?:FoundationNetworking|Network|NetworkExtension|WebKit|WKWebView|UIWebView)\b"
    r"|(?:\b(?:NS)?URL|\.\s*init)\s*\(\s*(?:string|dataRepresentation|dataRepresentationNoCopy)\s*:"
    r"|(?<=\")(?i:https?|ftps?|wss?):"
    r"|\b(?:URLWithString|initWithString:relativeToURL|CFURLCreateWithString)\b"
    r"|\b(?:NW(?:Connection|Listener|Browser|Endpoint|Path|Parameters|Protocol|HostEndpoint)\w*|nw_\w+)\b"
    r"|\b(?:socket|socketpair|connect|connectx|getaddrinfo|getnameinfo|gethostbyname|sendto|sendmsg|recvfrom|recvmsg)\b"
    r"|\b(?:bind|listen|accept|send|recv)\s*\("
    r"|#\s*include\s*[<\"](?:sys/socket|netinet/in|arpa/inet|netdb)\.h"
)

with open("Keyboard/Info.plist", "rb") as stream:
    attrs = plistlib.load(stream)["NSExtension"]["NSExtensionAttributes"]
if attrs.get("RequestsOpenAccess") is not True:
    sys.exit("Keyboard requires RequestsOpenAccess")

violations = 0
for directory in map(Path, sys.argv[1:]):
    files = [directory] if directory.is_file() else [
        p for p in directory.rglob("*") if p.suffix.lower() in source_types
    ]
    if not files:
        sys.exit(f"No sources found in {directory}")
    print(f"{directory}: {len(files)} source files")
    for path in files:
        code = path.read_text(encoding="utf-8")
        for match in network.finditer(code):
            if (path == Path("Engine/Vendor/llama/src/llama-sampling.cpp")
                    and match[0] == "accept("
                    and code.startswith("smpl->iface->accept(smpl, token);", match.start() - len("smpl->iface->"))):
                continue
            line = code.count("\n", 0, match.start()) + 1
            print(f"{path}:{line}: forbidden {match[0]}", file=sys.stderr)
            violations += 1
if violations:
    sys.exit(f"{violations} network references")
