"""Build the small, separately attributed OSM pilot resource from the existing local snapshot."""
import csv
import json
import math
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "server/data/osm_korea.csv"
OUTPUT = ROOT / "contracts/yongsan_rehearsal_osm.json"
ANCHOR = (37.5299, 126.9648)
RADIUS = 1500
KINDS = {"culture", "park", "library", "market", "book"}


def build():
    with SOURCE.open(encoding="utf-8") as file:
        attribution = file.readline().strip().removeprefix("# ")
        rows = []
        for row in csv.DictReader(file):
            if row["kind"] not in KINDS or not row["name"].strip():
                continue
            lat, lon = float(row["lat"]), float(row["lon"])
            m = math.hypot((lat - ANCHOR[0]) * 111000,
                           (lon - ANCHOR[1]) * 111000 * math.cos(math.radians(ANCHOR[0])))
            if m <= RADIUS:
                rows.append({key: row[key] for key in ("id", "name", "kind", "category")} |
                            {"lat": lat, "lon": lon})
        return {"attribution": attribution, "license_url": "https://www.openstreetmap.org/copyright",
                "records": sorted(rows, key=lambda row: row["id"])}


if __name__ == "__main__":
    data = build()
    OUTPUT.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"{len(data['records'])} pilot landmarks")
