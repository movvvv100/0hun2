"""역·동네 이름으로 출발점 찾기. 인터넷을 쓰지 않는다. 자료: data/spots.csv (OpenStreetMap)"""
from __future__ import annotations

import csv
from pathlib import Path

import public_places

FILE = Path(__file__).parent / "data" / "spots.csv"
_rows = None


def _load():
    global _rows
    if _rows is None:
        _rows = []
        if FILE.is_file():
            with FILE.open(encoding="utf-8", newline="") as f:
                f.readline()
                _rows = [(public_places.plain(r["name"]), int(r["rank"]), r["name"], r["region"], float(r["lat"]), float(r["lon"])) for r in csv.DictReader(f)]
    return _rows


def find(text, limit=8):
    """이름이 같은 곳, 그 말로 시작하는 곳, 들어 있는 곳 순서. 같으면 역이 먼저다."""
    words = text.split()
    query = public_places.plain(text)
    if not query:
        return []
    hits = []
    for key, rank, name, region, lat, lon in _load():
        if key in (query, query + "역", query + "동"):
            order = 0
        elif key.startswith(query):
            order = 1
        elif query in key:
            order = 2
        elif len(words) > 1 and region.startswith(words[0]) and public_places.plain("".join(words[1:])) in key:      # "부산 서면"
            order = 0
        else:
            continue
        hits.append((order, rank, len(key), name, region, lat, lon))
    hits.sort()
    return [{"name": n, "region": r, "lat": a, "lon": o} for _, _, _, n, r, a, o in hits[:limit]]
