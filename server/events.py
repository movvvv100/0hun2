"""팝업, 캐릭터 전시, 굿즈 매장. 공공데이터에 없어서 data/events.csv에 사람이 확인한 것만 적어 둔다.

오늘 열려 있는 것만 내보낸다. 끝난 날이 지나면 저절로 빠지고, 시작 전이면 나오지 않는다.
"""
from __future__ import annotations

import csv
import datetime
import re
from pathlib import Path

import public_places

FILE = Path(__file__).parent / "data" / "events.csv"
CLOSED_TO_WALK_IN = re.compile("사전 예약한 사람만")
TASTES = {      # 취향: (문장에서 찾는 말, 가게 이름에서 찾는 말)
    "애니": (r"애니(?!원)|만화|덕질|덕후|오타쿠|오덕|피규어|코믹|굿즈|가챠", r"애니메이트|애니플러스|만화|코믹|건담|피규어|가챠|북새통"),
    "캐릭터": (r"캐릭터|산리오|짱구|치이카와|먼작귀|포켓몬|디즈니|리락쿠마|키티|인형|굿즈|가챠|소품", r"캐릭터|카카오프렌즈|라인프렌즈|디즈니|산리오|포켓몬"),
    "게임": (r"게임|닌텐도|플스|플레이스테이션|마리오", r"닌텐도|플레이스테이션|오락실"),
    "패션": (r"패션|옷\s*(?:구경|보|사)|쇼핑", None),
    "뷰티": (r"뷰티|화장품|향수|메이크업", None),
    "영화": (r"해리\s*포터|넷플릭스|드라마\s*(?:좋|굿즈|팝업)", None),
}
_rows = None


def load():
    global _rows
    if _rows is None:
        with FILE.open(encoding="utf-8", newline="") as f:
            f.readline()        # 설명 줄
            _rows = [_place(r) for r in csv.DictReader(f)]
    return _rows


def _day(text):
    return datetime.date.fromisoformat(text) if text else None


def _place(r):
    return {"id": f"event-{r['id']}", "name": r["name"], "kind": "popup", "category": r["category"], "lat": float(r["lat"]), "lon": float(r["lon"]),
            "address": f"{r['address']} {r['place']}" if r["place"] not in r["address"] else r["address"], "hours": r["hours"] or None,
            "area": r["area"], "start": _day(r["start"]), "end": _day(r["end"]), "closed_on": [_day(x) for x in r["closed_on"].split()],
            "booking": r["booking"] or None, "tags": r["tags"].split(), "source": r["source"]}


def is_on(p, day):
    return (p["start"] is None or p["start"] <= day) and (p["end"] is None or day <= p["end"]) and day not in p["closed_on"]


def near(lat, lon, day=None, radius=1000):
    """day를 주지 않으면 기간을 따지지 않는다."""
    return [p for p in load() if (day is None or is_on(p, day)) and public_places.meters(lat, lon, p["lat"], p["lon"]) <= radius]


def tastes_in(text):
    """문장에서 말한 취향. 싫다고 한 것은 뺀다."""
    text = re.sub(r"\S+\s*(?:은|는|이|가)?\s*(?:말고|빼고|싫\S*|별로\S*|안\s*좋아\S*|관심\s*없\S*)", " ", text)
    return [name for name, (said, _) in TASTES.items() if re.search(said, text)]


def tags_of(p):
    """그 장소에 붙는 취향. 팝업은 목록에 적힌 것, 다른 가게는 이름에서 알 수 있는 것만"""
    return p["tags"] if "tags" in p else [name for name, (_, shop) in TASTES.items() if shop and re.search(shop, p["name"])]


def nearest(lat, lon, day, tastes=()):
    """(팝업, 미터). 취향에 맞는 것 가운데 가장 가까운 곳. 없으면 None"""
    on = [p for p in load() if p["category"] == "팝업" and is_on(p, day) and not CLOSED_TO_WALK_IN.search(p["booking"] or "")]
    fit = [p for p in on if set(p["tags"]) & set(tastes)] or on
    return min(((p, round(public_places.meters(lat, lon, p["lat"], p["lon"]))) for p in fit), key=lambda x: x[1], default=None)


def until_text(p):
    end = p.get("end")
    return f"{end.month}월 {end.day}일까지" if end else None
