"""OpenStreetMap의 opening_hours를 읽는다. 자신 있게 읽을 수 있는 형식만 다루고, 나머지는 '모름'으로 둔다."""
from __future__ import annotations

import csv
import datetime
from pathlib import Path
import functools
import re

MONTHLY_OFF = "; Mo[1,3] off"  # 첫째·셋째 월요일. 실제 날짜는 state에서 판정한다.
DAYS = ("Mo", "Tu", "We", "Th", "Fr", "Sa", "Su")
# 날짜가 고정된 공휴일. 설날·추석처럼 해마다 바뀌는 날은 들어 있지 않다.
HOLIDAYS = {(1, 1), (3, 1), (5, 5), (6, 6), (8, 15), (10, 3), (10, 9), (12, 25)}
_DAY = r"(?:Mo|Tu|We|Th|Fr|Sa|Su|PH)"
_TIME = r"\d{1,2}:\d{2}-\d{1,2}:\d{2}"
_RULE = re.compile(rf"^(?:({_DAY}(?:[-,]{_DAY})*):?)?(off|closed|{_TIME}(?:,{_TIME})*)$")


@functools.lru_cache(maxsize=4096)
def parse(text):
    """{요일 번호: [(시작 분, 끝 분)]} 또는 None. 자정을 넘기면 끝이 1440보다 크다."""
    if not isinstance(text, str):
        return None
    text = text.removesuffix(MONTHLY_OFF)
    t = re.sub(r"\s*([-,])\s*", r"\1", text.replace("~", "-").replace("–", "-").strip().strip(";"))
    if t in ("24/7", "24시간"):
        return {d: [(0, 1440)] for d in range(7)}
    week = {d: [] for d in range(7)}
    for rule in t.split(";"):
        rule = re.sub(r"\s+", "", rule.replace("매일", ""))
        found = _RULE.match(rule)
        if not found:
            return None
        spans = []
        if found[2] not in ("off", "closed"):
            for part in found[2].split(","):
                a, b = ((int(h) * 60 + int(m)) if int(h) <= 26 and int(m) < 60 else None for h, m in (x.split(":") for x in part.split("-")))
                if a is None or b is None or a >= 1440:
                    return None
                spans.append((a, b if b > a else b + 1440))
        for d in _days(found[1]):
            week[d] = spans
    return week if any(week.values()) else None


def _days(text):
    if not text:
        return range(7)
    out = []
    for part in text.split(","):
        ends = [DAYS.index(x) for x in part.split("-") if x != "PH"]
        if len(ends) == 2:
            out += [(ends[0] + i) % 7 for i in range((ends[1] - ends[0]) % 7 + 1)]
        else:
            out += ends
    return out


def clock(minute):
    return f"{minute // 60 % 24:02d}:{minute % 60:02d}"


def state(text, at):
    """그 시각의 영업 상태. {"open": True/False, "until": 닫을 때까지 남은 분 또는 None, "today": "11:00-22:00"} 또는 None"""
    week = parse(text)
    if week is None or (at.month, at.day) in HOLIDAYS:
        return None
    now, day = at.hour * 60 + at.minute, at.weekday()
    if text.endswith(MONTHLY_OFF) and day == 0 and (at.day - 1) // 7 in (0, 2):
        return {"open": False, "until": None, "today": "정기 휴무"}
    spans = week[day] + [(a - 1440, b - 1440) for a, b in week[(day - 1) % 7]]
    today = ", ".join("24시간" if (a, b) == (0, 1440) else f"{clock(a)}-{clock(b)}" for a, b in week[day]) or "휴무"
    for a, b in spans:
        if a <= now < b:
            always = all(s == [(0, 1440)] for s in week.values())
            return {"open": True, "until": None if always else b - now, "today": today}
    return {"open": False, "until": None, "today": today}


def at_minute(text, start, minutes_later):
    return state(text, start + datetime.timedelta(minutes=minutes_later))


@functools.lru_cache(maxsize=1)
def store_schedules():
    """지점별 공식 안내. 운영 중 외부 사이트에 접속하지 않는다."""
    with (Path(__file__).parent / "data" / "store_hours.csv").open(encoding="utf-8") as f:
        return {r["id"]: r for r in csv.DictReader(f)}


def with_schedule(place):
    row = store_schedules().get(place.get("id"))
    if not row or place.get("hours") or place.get("address") != row["address"]:
        return place
    if "".join((place.get("name") or "").split()) != "".join(row["name"].split()):
        return place
    return {**place, "hours": row["hours"], "hours_source": row["source"],
            "hours_checked": row["checked"], "last_order": row["last_order"] or None}


@functools.lru_cache(maxsize=1)
def date_schedules():
    """명시적으로 검토한 날짜별 예외. 일반 시간표를 공휴일에 복사하지 않는다."""
    path = Path(__file__).parent / "data" / "date_hours.csv"
    with path.open(encoding="utf-8", newline="") as f:
        rows = list(csv.DictReader(f))
    table = {}
    for row in rows:
        key = row["id"], row["date"]
        if key in table:
            raise ValueError("날짜별 시간표 중복")
        datetime.date.fromisoformat(row["date"])
        datetime.date.fromisoformat(row["checked"])
        if not row["source"].startswith("https://"):
            raise ValueError("날짜별 시간표 출처 누락")
        if row["hours"] != "휴무":
            pattern = re.fullmatch(r"([01]\d|2[0-3]):([0-5]\d)-([01]\d|2[0-4]):([0-5]\d)", row["hours"])
            if not pattern:
                raise ValueError("날짜별 영업시간 형식 오류")
            h,m,h2,m2=map(int,pattern.groups())
            if not 60*h+m < 60*h2+m2 <= 1440:
                raise ValueError("날짜별 영업시간 범위 오류")
            if row["last_order"]:
                cutoff = datetime.time.fromisoformat(row["last_order"])
                if not 60*h+m < 60*cutoff.hour+cutoff.minute <= 60*h2+m2:
                    raise ValueError("날짜별 주문 마감 범위 오류")
        elif row["last_order"]:
            raise ValueError("휴무에는 주문 마감이 있을 수 없음")
        table[key] = row
    return table


def date_state(place, arrival):
    row = date_schedules().get((place.get("id"), arrival.date().isoformat()))
    if not row or row["address"] != place.get("address"):
        return None
    if "".join(row["name"].split()) != "".join((place.get("name") or "").split()):
        return None
    age=(arrival.date()-datetime.date.fromisoformat(row["checked"])).days
    if not 0 <= age < 90:
        return None
    result={"open": False, "until": None, "today": row["hours"],
            "hours_source": row["source"], "hours_checked": row["checked"], "last_order": row["last_order"] or None}
    if row["hours"] == "휴무":
        return result
    lo,hi = [60*int(t.split(":")[0])+int(t.split(":")[1]) for t in row["hours"].split("-")]
    now=arrival.hour*60+arrival.minute
    if lo <= now < hi:
        result.update(open=True, until=hi-now)
        if row["last_order"]:
            h,m=map(int,row["last_order"].split(":"))
            result["order_in"]=60*h+m-now
    return result


def at_place(place, start, walk):
    """도착일 기준. 확인 전이거나 90일이 지난 공식 시간표는 미확인으로 되돌린다."""
    arrival = start + datetime.timedelta(minutes=walk)
    exception = date_state(place, arrival)
    if exception is not None:
        return exception
    if place.get("hours_checked"):
        age = (arrival.date() - datetime.date.fromisoformat(place["hours_checked"])).days
        if not 0 <= age < 90:
            return None
        # 이번 시간표의 유효기간에 해당하는 설 연휴와 대체공휴일.
        # https://astro.kasi.re.kr/life/post/calendarData?year=2027
        if (arrival.year, arrival.month) == (2027, 2) and 6 <= arrival.day <= 9:
            return None
    result = state(place.get("hours"), arrival)
    if result and result["open"] and place.get("last_order"):
        h, m = map(int, place["last_order"].split(":"))
        left = 60 * (h - arrival.hour) + m - arrival.minute
        # 주문 가능 여부만 판정한다. 이미 주문했다면 영업 종료까지 머무를 수 있다.
        result["order_in"] = left
    return result
