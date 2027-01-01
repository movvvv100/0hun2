"""지점별로 확인한 편의시설. 자료 없음은 이용 불가가 아니다."""
from __future__ import annotations

import csv
from datetime import date
from functools import lru_cache
from pathlib import Path
from urllib.parse import urlsplit

import quality

DATA = Path(__file__).parent / "data" / "cafe_amenities.csv"
MAX_AGE = 90
LABELS = {"outlet": "콘센트", "wifi": "와이파이"}


@lru_cache(maxsize=1)
def registry():
    rows = {}
    duplicate = set()
    with DATA.open(encoding="utf-8", newline="") as f:
        for row in csv.DictReader(f):
            if row["id"] in rows:
                duplicate.add(row["id"])
            rows[row["id"]] = row
    return {key: row for key, row in rows.items() if key not in duplicate}


def facts(place, day):
    row = registry().get(place.get("id"))
    if not row or place.get("kind") != "cafe":
        return {}
    # The warm cache stores the original provider name, and curate tidies it.
    def name(value):
        return quality.tidy_name(quality.tidy_name(value or ""))
    if place.get("address") != row["address"] or name(place.get("name")) != name(row["name"]):
        return {}
    try:
        age = (day - date.fromisoformat(row["checked"])).days
        url = urlsplit(row["source"])
    except (TypeError, ValueError):
        return {}
    if not 0 <= age <= MAX_AGE or url.scheme != "https" or url.hostname != "www.coffeebeankorea.com":
        return {}
    labels = [label for field, label in LABELS.items() if row[field] == "yes"]
    return {"amenities": labels, "amenities_checked": row["checked"], "amenities_source": row["source"]} if labels else {}


def requested(text):
    low = text.lower()
    return [label for label, words in (("콘센트", ("콘센트",)), ("와이파이", ("와이파이", "wifi", "wi-fi"))) if any(word in low for word in words)]


def description(fields, wants=()):
    labels = [label for label in fields.get("amenities", []) if not wants or label in wants]
    if not labels:
        return None
    return f"공식 지점 안내에 {'·'.join(labels)} 이용 안내가 있어요 ({fields['amenities_checked']} 확인). 방문 시 이용 가능 여부는 달라질 수 있어요."
