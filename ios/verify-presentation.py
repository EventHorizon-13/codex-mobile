"""Fast static resource/entry point check. Not an Xcode build or UI test."""
import json
from pathlib import Path
import re
from xml.etree import ElementTree

root = Path(__file__).resolve().parent
source = "\n".join(p.read_text() for p in (root / "App").glob("*.swift"))
for name in (
    "web.address", "web.open", "web.native", "native.web",
    "chat.history", "server.done", "chat.options", "composer.actions", "composer.models", "composer.effort", "composer.message", "composer.send",
    "history.load-earlier", "server.address", "settings.theme", "settings.cache", "history.local",
    "queue.open", "composer.enqueue", "composer.export", "workspace.prompts", "theme.presets",
):
    assert f'.accessibilityIdentifier("{name}")' in source, name
for name in (
    "TerminalMark", "WorkspaceBadge", "StatusDot", "ChatControlSurface", "ChatGlassGroup",
    "Preview Mermaid", "Preview HTML", "Preview LaTeX", "RichPreviewSheet", "DiffPresentationView",
):
    assert name in source, name

keys = set()
for line in (root / "zh-Hans.lproj" / "Localizable.strings").read_text().splitlines():
    if not line.strip() or line.startswith("//"):
        continue
    entry = re.fullmatch(r'"((?:\\.|[^"\\])+)"\s*=\s*"((?:\\.|[^"\\])*)";', line)
    assert entry and entry[1] not in keys, line
    keys.add(entry[1])
for key in ("My Prompts", "Cache Limit", "Providers & Models", "Stage Hunk", "Fork After This Turn"):
    assert key in keys, key

for path in (root / "Assets.xcassets").glob("*/Contents.json"):
    entries = json.loads(path.read_text())["images"]
    for entry in entries:
        image = (path.parent / entry["filename"]).read_bytes()
        assert image.startswith(b"\x89PNG\r\n\x1a\n"), entry
        if path.parent.suffix == ".appiconset":
            assert image[25] == 2, "home-screen icons must not contain transparency"
            assert all(int.from_bytes(image[i:i+4], "big") == 1024 for i in (16, 20)), entry
    if path.parent.name == "AppIcon.appiconset":
        modes = {a["value"] for e in entries for a in e.get("appearances", [])}
        assert len(entries) == 3 and modes == {"dark", "tinted"}

for path in (root / "Brand").glob("*.icon/icon.json"):
    for group in json.loads(path.read_text())["groups"]:
        for layer in group["layers"]:
            ElementTree.parse(path.parent / "Assets" / layer["image-name"])

print(f"Presentation references, {len(keys)} localization keys and icon resources OK.")
