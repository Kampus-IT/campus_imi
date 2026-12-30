"""Verify the original vector room IDs, local catalog and graph references.
Run from any directory; this script never edits maps or makes network calls.
"""
import json
import pathlib
import xml.etree.ElementTree as ET

ROOT = pathlib.Path(__file__).resolve().parents[1] / "assets/maps"
plans = sorted(ROOT.glob("*.svg"))
assert len(plans) == 22, f"Expected 22 plans, found {len(plans)}"
total = 0
for plan in plans:
    building, floor = plan.stem.rsplit("_f", 1)
    room_file = ("rooms_f" if building == "ammosov" else f"rooms_{building}_f") + floor + ".json"
    svg = ET.parse(plan).getroot()
    ids = [el.attrib["id"][5:] for el in svg.iter()
           if el.attrib.get("id", "").startswith("room-")]
    assert len(ids) == len(set(ids)), f"Duplicate room IDs: {plan.name}"
    catalog = json.loads((ROOT / "rooms" / room_file).read_text(encoding="utf-8"))
    assert set(ids) == set(catalog), f"Room catalog mismatch: {plan.name}"
    total += len(ids)
    graph = json.loads((ROOT / f"{plan.stem}_nav.json").read_text(encoding="utf-8"))
    for a, b in graph["edges"]:
        assert a in graph["nodes"] and b in graph["nodes"], f"Missing endpoint: {plan.name}"
    print(f"OK {plan.stem:15s} {len(ids):3d} objects, {len(graph['edges']):3d} graph edges")
print(f"OK: {len(plans)} floor plans, {total} vector objects, consistent room metadata and graph references.")
