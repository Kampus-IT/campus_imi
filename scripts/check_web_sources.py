"""Offline structural checks. Does not replace flutter analyze/test/build."""
import json
import re
import struct
import xml.etree.ElementTree as ET
from pathlib import Path

root = Path(__file__).resolve().parents[1]
lib = root / "lib"
pub = (root / "pubspec.yaml").read_text()
packages = set(re.findall(r"^  ([a-z][a-z0-9_]*):", pub, re.M))
dart_files = list(lib.rglob("*.dart"))
for file in dart_files:
    for uri in re.findall(r"""(?:import|export|part)\s+['"]([^'"]+)['"]""", file.read_text()):
        if uri.startswith("package:"):
            assert uri.split(":", 1)[1].split("/")[0] in packages, (file, uri)
        elif not uri.startswith("dart:"):
            assert (file.parent / uri).is_file(), (file, uri)

manifest = json.loads((root / "web/manifest.json").read_text())
assert manifest["display"] == "standalone"
for icon in manifest["icons"]:
    data = (root / "web" / icon["src"]).read_bytes()
    assert data[:8] == b"\x89PNG\r\n\x1a\n"
    w, h = struct.unpack(">II", data[16:24])
    assert icon["sizes"] == f"{w}x{h}"
html = (root / "web/index.html").read_text()
assert html.count('name="viewport"') == 1
assert html.count('src="flutter_bootstrap.js"') == 1
assert 'href="$FLUTTER_BASE_HREF"' in html
assert "manifest.json" in html
assert manifest["start_url"] == "/campus_imi/" and manifest["scope"] == "/campus_imi/"
bootstrap = (root / "web/flutter_bootstrap.js").read_text()
assert "{{flutter_js}}" in bootstrap and "{{flutter_build_config}}" in bootstrap
assert 'canvasKitBaseUrl' in bootstrap and 'campus_sw.js' in bootstrap
for i in ("firebase.json", "firebase.hosting.example.json", "firestore.indexes.json"):
    data = (root / i).read_text()
    # The original indexes file contains full-line Firebase template comments.
    json.loads("\n".join(line for line in data.splitlines() if not line.lstrip().startswith("//")))
maps = list((root / "assets/maps").glob("*.svg"))
for svg in maps:
    node = ET.parse(svg).getroot()
    assert node.get("viewBox"), svg
    nav = json.loads(svg.with_name(svg.stem + "_nav.json").read_text())
    assert "nodes" in nav and "edges" in nav, svg
    for edge in nav["edges"]:
        assert edge[0] in nav["nodes"] and edge[1] in nav["nodes"], (svg, edge)

print(f"OK: {len(dart_files)} Dart files — import paths and package declarations")
print(f"OK: {len(maps)} SVG floor plans and navigation graphs")
print("OK: manifest, icons, HTML and Firebase JSON")
print("NOTE: Flutter SDK is required for semantic analysis, tests and web build.")
