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
    "애니": (r"지브리|토토로|원피스|나루토|귀멸|주술회전|에반게리온|진격의|애니(?!원)|만화|덕질|덕후|오타쿠|오덕|피규어|코믹|굿즈|가챠", r"애니메이트|애니플러스|만화|코믹|건담|피규어|가챠|북새통"),
    "캐릭터": (r"캐릭터|산리오|짱구|치이카와|먼작귀|포켓몬|디즈니|리락쿠마|키티|인형|굿즈|가챠|소품|귀여운\s*(?:거|것|캐)", r"캐릭터|카카오프렌즈|라인프렌즈|디즈니|산리오|포켓몬"),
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


COMMON = re.compile(r"애니|캐릭터|만화|게임|굿즈|패션|뷰티|근처|주변|추천|서울|요즘|지금|열린|하는|좋은|괜찮은|재밌는|재미있는|무료|다른|여기|이\s*동네|데이트|볼만한|가까운|인기|홍대|성수|용산|잠실|여의도|합정|팝업|오늘|혹시|그리고|아니면|보고|먹고|둘러볼|가볼|해볼|코스로|\S+(?:고|해|서|데|면|는|은|한|에|에서|랑|의|줘|요|니다|으로)$")


def asked_name(text):
    """"슬램덩크 팝업 어디야"처럼 콕 집어 말한 팝업의 이름. 없으면 None"""
    whole = public_places.plain(text)
    for p in load():
        for word in re.split(r"[\s×]+", p["name"]):
            word = public_places.plain(word)
            if len(word) >= 3 and not COMMON.search(word) and word not in ("스토어", "콜라보", "유니버스", "못말려", "시공간", "대모험", "올리브영", "홀리데이", "페스타") and word in whole:
                return word
    m = re.match(r"\s*(?:혹시\s*|근처\s*|여기\s*)?(\S{3,})\s*팝업", text)         # 목록에 없는 이름은 문장 맨 앞에 올 때만 이름으로 본다
    if not m or re.search(r"[.?!]$", m[1]):
        return None
    return m[1] if not COMMON.search(m[1]) else None


def nearest(lat, lon, day, tastes=()):
    """(팝업, 미터). 취향에 맞는 것 가운데 가장 가까운 곳. 없으면 None"""
    on = [p for p in load() if p["category"] == "팝업" and is_on(p, day) and not CLOSED_TO_WALK_IN.search(p["booking"] or "")]
    fit = [p for p in on if set(p["tags"]) & set(tastes)] or on
    return min(((p, round(public_places.meters(lat, lon, p["lat"], p["lon"]))) for p in fit), key=lambda x: x[1], default=None)


def until_text(p):
    end = p.get("end")
    return f"{end.month}월 {end.day}일까지" if end else None
