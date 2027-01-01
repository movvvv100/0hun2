"""Create a small, separately attributed OSM geometry resource for the Yongsan pilot.

Download manually (or with --download); never query the API from an app session.
The source snapshot is retained for reproducibility. Polygon ways only, not multipolygons.
"""
import argparse
import json
import math
import re
import urllib.parse
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
RAW = ROOT / "server/data/yongsan_rehearsal_geometry_raw.json"
OUTPUT = ROOT / "contracts/yongsan_rehearsal_geometry.json"
BBOX = (37.5264, 126.9602, 37.5334, 126.9694)
ENDPOINT = "https://overpass-api.de/api/interpreter"
box = ",".join(map(str, BBOX))
QUERY = f'[out:json][timeout:20];(way["building"]({box});node["highway"="crossing"]({box});way["highway"="steps"]({box});node["railway"="subway_entrance"]({box}););out geom;'


def number(value, maximum):
    if not isinstance(value, str) or not re.fullmatch(r"\d+(?:\.\d+)?(?:\s*m)?", value.strip()):
        return None
    value = float(value.strip().removesuffix("m").strip())
    return value if math.isfinite(value) and 0 < value <= maximum else None


def coordinate(raw):
    lat, lon = raw.get("lat"), raw.get("lon")
    if (isinstance(lat, (float, int)) and not isinstance(lat, bool) and
            isinstance(lon, (float, int)) and not isinstance(lon, bool) and
            math.isfinite(lat) and math.isfinite(lon) and abs(lat) <= 90 and abs(lon) <= 180):
        return [lat, lon]
    raise ValueError("Invalid OSM coordinate")


def build(raw):
    timestamp = raw.get("osm3s", {}).get("timestamp_osm_base")
    if not isinstance(timestamp, str) or raw.get("remark") or not raw.get("elements"):
        raise ValueError("Incomplete/unattributed OSM response")
    buildings, features = [], []
    for e in raw["elements"]:
        tags = e.get("tags", {})
        kind = e["type"]
        key = f"{kind[0]}{e['id']}"
        if kind == "way" and tags.get("building") not in (None, "no"):
            ring = [coordinate(p) for p in e.get("geometry", [])]
            if len(ring) < 4 or ring[0] != ring[-1] or len(set(map(tuple, ring[:-1]))) < 3:
                continue
            height = number(tags.get("height"), 300)
            levels = number(tags.get("building:levels"), 80)
            buildings.append({"id": key, "ring": ring[:-1], "height": height, "levels": levels})
        elif kind == "node" and tags.get("highway") == "crossing":
            features.append({"id": key, "kind": "crossing", "label": "횡단 지점", "points": [coordinate(e)]})
        elif kind == "node" and tags.get("railway") == "subway_entrance":
            label = tags.get("description:ko") or tags.get("name:ko") or tags.get("name")
            if not label:
                label = f"지하철 출입구 {tags['ref']}번" if tags.get("ref") else "지하철 출입구"
            features.append({"id": key, "kind": "entrance", "label": label[:100], "points": [coordinate(e)]})
        elif kind == "way" and tags.get("highway") == "steps":
            points = [coordinate(p) for p in e.get("geometry", [])]
            if len(points) >= 2:
                features.append({"id": key, "kind": "steps", "label": "계단 구간", "points": points})
    if not buildings or not features:
        raise ValueError("No pilot geometry in response")
    return {"attribution": "© OpenStreetMap contributors · ODbL 1.0",
            "license_url": "https://www.openstreetmap.org/copyright",
            "source_url": ENDPOINT, "query": QUERY, "timestamp": timestamp, "bbox": BBOX,
            "buildings": sorted(buildings, key=lambda row: row["id"]),
            "features": sorted(features, key=lambda row: row["id"])}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--download", action="store_true")
    args = parser.parse_args()
    if args.download:
        url = ENDPOINT + "?" + urllib.parse.urlencode({"data": QUERY})
        req = urllib.request.Request(url, headers={"User-Agent": "LOCALMATE-student-project/1.0"})
        with urllib.request.urlopen(req, timeout=45) as response:
            contents = response.read()
        bundle = build(json.loads(contents))
        RAW.write_bytes(contents)
    else:
        bundle = build(json.loads(RAW.read_text(encoding="utf-8")))
    OUTPUT.write_text(json.dumps(bundle, ensure_ascii=False, separators=(",", ":")) + "\n", encoding="utf-8")
    print(len(bundle["buildings"]), len(bundle["features"]), OUTPUT.stat().st_size)


if __name__ == "__main__":
    main()
