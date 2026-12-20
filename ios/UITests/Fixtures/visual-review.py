"""Select sibling simulators; copy only explicitly named mock screenshots."""
import json
from pathlib import Path
import re
import shutil
import sys


def pair(devices):
    versions = {}
    for runtime, available in devices.items():
        match = re.search(r"\.iOS-(26(?:-\d+)*)$", runtime)
        if match:
            versions[tuple(map(int, match[1].split("-")))] = available
    for version in sorted(versions, reverse=True):
        devices = [item for item in versions[version] if item.get("isAvailable", True)]
        phones = [item for item in devices if item["name"].startswith("iPhone")]
        pads = [item for item in devices if item["name"].startswith("iPad")]
        if not phones or not pads:
            continue
        phone = next((d for d in phones if d["name"] in ("iPhone 17", "iPhone 16")), phones[0])
        pad = next((d for d in pads if "13-inch" in d["name"]), pads[0])
        print("iOS", ".".join(map(str, version)), phone["name"], pad["name"], file=sys.stderr)
        return phone["udid"], pad["udid"]
    raise SystemExit("Missing an available iPhone/iPad pair on the same iOS 26 runtime")


def extract(group, source, output):
    expected = {"iphone-touch": ("iphone-touch-history",), "iphone": ("iphone-history", "iphone-settings", "iphone-history-over-conversation", "iphone-conversation", "iphone-conversation-scrolled", "iphone-composer", "iphone-attachments", "iphone-permissions"), "web": ("iphone-web-drawer",), "ipad": ("ipad-split",), "disconnected": ("iphone-offline",)}[group]
    # Xcode versions differ in whether the exported filename preserves the attachment name.
    candidates = {file.name: file for file in source.glob("*.png")}
    manifest = source / "manifest.json"
    if manifest.exists():
        for test in json.loads(manifest.read_text()):
            for attachment in test.get("attachments", []):
                file = source / attachment["exportedFileName"]
                if file.resolve().parent == source.resolve() and file.is_file():
                    candidates[attachment.get("suggestedHumanReadableName", file.name)] = file
    for title, file in candidates.items():
        failure = next((label for label in ("iphone-connection-failure", "ipad-connection-failure", "iphone-native-enrollment-failure", "iphone-web-failure") if label in title), None)
        if failure and file.read_bytes().startswith(b"\x89PNG\r\n\x1a\n"):
            shutil.copyfile(file, output / (failure + ".png"))
    missing = []
    for name in expected:
        file = next((file for title, file in candidates.items() if re.search(r"(?<![\w-])" + re.escape(name) + r"(?=$|[._\s])", title)), None)
        if file is None or not file.read_bytes().startswith(b"\x89PNG\r\n\x1a\n"):
            missing.append(name)
            continue
        shutil.copyfile(file, output / (name + ".png"))
    if missing:
        raise SystemExit("Missing named PNG(s): " + ", ".join(missing))


if __name__ == "__main__":
    if sys.argv[1] == "pair":
        print(*pair(json.load(sys.stdin)["devices"]))
    elif sys.argv[1] == "extract":
        extract(sys.argv[2], Path(sys.argv[3]), Path(sys.argv[4]))
    else:
        raise SystemExit("Expected pair or extract")
