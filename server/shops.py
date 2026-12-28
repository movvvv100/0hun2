"""장소 검색 도구: 용산역 1km 안의 식당·카페를 공공데이터에서 찾는다.

출처: 소상공인시장진흥공단 상가(상권)정보, 2026년 9월 기준.
영업 여부·영업시간·가격은 들어 있지 않다. 그 값은 근거표(evidence)에서만 가져온다.
"""
from __future__ import annotations

import csv
import math
from functools import lru_cache
from pathlib import Path

from evidence import EvidenceUnavailable

DATA = Path(__file__).with_name("data") / "shops_yongsan_1km.csv"
ANCHOR = (37.5299, 126.9648)    # 용산역(아이파크몰) 대표 지점. 출구를 정하면 그 좌표로 바꾼다.


@lru_cache(maxsize=1)
def _load():
    try:
        with open(DATA, encoding="utf-8-sig", newline="") as f:
            return [(r, _distance(float(r["위도"]), float(r["경도"]))) for r in csv.DictReader(f)]
    except (OSError, KeyError, ValueError) as e:
        raise EvidenceUnavailable(f"장소 목록을 읽지 못했어요: {e}") from e


def _distance(lat, lon):
    return round(math.hypot((lat - ANCHOR[0]) * 111_000,
                            (lon - ANCHOR[1]) * 111_000 * math.cos(math.radians(ANCHOR[0]))))


def search(req):
    """반경 안의 장소를 가까운 순으로. [{place_id, radial_m}]"""
    hits = [{"place_id": r["상가업소번호"], "radial_m": d} for r, d in _load() if d <= req["radius_m"]]
    return sorted(hits, key=lambda h: (h["radial_m"], h["place_id"]))
