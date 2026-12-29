"""OpenStreetMap의 opening_hours를 읽는다. 자신 있게 읽을 수 있는 형식만 다루고, 나머지는 '모름'으로 둔다."""
from __future__ import annotations

import datetime
import functools
import re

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
    spans = week[day] + [(a - 1440, b - 1440) for a, b in week[(day - 1) % 7]]
    today = ", ".join("24시간" if (a, b) == (0, 1440) else f"{clock(a)}-{clock(b)}" for a, b in week[day]) or "휴무"
    for a, b in spans:
        if a <= now < b:
            always = all(s == [(0, 1440)] for s in week.values())
            return {"open": True, "until": None if always else b - now, "today": today}
    return {"open": False, "until": None, "today": today}


def at_minute(text, start, minutes_later):
    return state(text, start + datetime.timedelta(minutes=minutes_later))
