"""Separate, attributed OSM centerline context; never use these lines for routing."""
import argparse
import json
import urllib.parse
import urllib.request

from build_rehearsal_geometry import ROOT, BBOX, ENDPOINT, coordinate

RAW = ROOT / "server/data/yongsan_rehearsal_lines_raw.json"
OUTPUT = ROOT / "contracts/yongsan_rehearsal_lines.json"
KINDS = ("footway", "pedestrian", "path", "steps", "living_street", "residential",
         "service", "unclassified", "tertiary", "secondary", "primary", "trunk",
         "cycleway", "tertiary_link", "secondary_link", "primary_link", "trunk_link")
PEDESTRIAN_TAGS = {"footway", "pedestrian", "path", "steps", "cycleway"}
QUERY = '[out:json][timeout:20];way["highway"~"^(' + '|'.join(KINDS) + ')$"](' + ','.join(map(str, BBOX)) + ');out geom;'


def ground_reference(tags):
    # Suppress explicitly non-ground / indoor or ambiguous multi-level way tags.
    # Missing tags do not prove that the remaining lines are at ground level.
    return (tags.get("bridge", "no") == "no" and tags.get("tunnel", "no") == "no"
            and tags.get("layer", "0") == "0" and tags.get("level", "0") == "0"
            and tags.get("indoor", "no") == "no"
            and tags.get("location", "") not in {"underground", "overground", "underwater"})


def build(raw):
    stamp = raw.get("osm3s", {}).get("timestamp_osm_base")
    if not isinstance(stamp, str) or not raw.get("elements") or raw.get("remark"):
        raise ValueError("Incomplete OSM response")
    lines = []
    for element in raw["elements"]:
        tags = element.get("tags", {})
        kind = tags.get("highway")
        if element["type"] != "way" or kind not in KINDS or not ground_reference(tags):
            continue
        pts = [coordinate(p) for p in element.get("geometry", [])]
        if len(pts) < 2 or len(set(map(tuple, pts))) < 2:
            continue
        lines.append({"id": f'w{element["id"]}', "kind": kind,
                      "reference": "path" if kind in PEDESTRIAN_TAGS else "road",
                      "points": pts})
    if not lines:
        raise ValueError("No ground-reference lines")
    return {"attribution": "© OpenStreetMap contributors · ODbL 1.0",
            "license_url": "https://www.openstreetmap.org/copyright",
            "source_url": ENDPOINT, "query": QUERY, "timestamp": stamp,
            "bbox": BBOX, "lines": sorted(lines, key=lambda row: row["id"])}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--download", action="store_true")
    args = parser.parse_args()
    if args.download:
        req = urllib.request.Request(ENDPOINT + "?" + urllib.parse.urlencode({"data": QUERY}),
                                     headers={"User-Agent": "LOCALMATE-student-project/1.0"})
        with urllib.request.urlopen(req, timeout=45) as response:
            raw = response.read()
        bundle = build(json.loads(raw))
        RAW.write_bytes(raw)
    else:
        bundle = build(json.loads(RAW.read_text(encoding="utf-8")))
    OUTPUT.write_text(json.dumps(bundle, ensure_ascii=False, separators=(",", ":")) + "\n", encoding="utf-8")
    print(len(bundle["lines"]), OUTPUT.stat().st_size)


if __name__ == "__main__":
    main()
