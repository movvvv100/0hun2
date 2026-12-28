"""1차 -> 2차 코스. 두 곳을 이어 다녀와도 시간 안에 돌아오는 조합을 계산한다. AI를 쓰지 않는다."""
from __future__ import annotations

import datetime
import math

import hours
import quality

BUFFER_MIN = 7
PACE = 67       # 보통 걸음, 분당 미터
STAY = {"meal": (25, 50), "coffee": (20, 40), "see": (20, 50), "work": (30, 60), "any": (20, 40)}     # (최소, 보통) 머무는 분. 팀의 가정


def walk_minutes(meters, pace=PACE):
    """직선거리에 1.3을 곱하고 걷는 속도로 나눈 추정값"""
    return max(1, math.ceil(meters * 1.3 / pace))


def split_stay(first, second, room):
    """쓸 수 있는 시간(room)을 두 곳에 나눈다. 최소 시간이 안 되면 None"""
    (low1, usual1), (low2, usual2) = STAY[first], STAY[second]
    if room is None:
        return usual1, usual2
    extra = min(room, usual1 + usual2) - low1 - low2
    if extra < 0:
        return None
    share = extra / (usual1 + usual2 - low1 - low2)
    return low1 + int(share * (usual1 - low1)), low2 + int(share * (usual2 - low2))


def plan(first, second, meters, kinds, max_minutes, now, limit=3, pace=PACE, buffer=BUFFER_MIN):
    """first, second: 순위를 매긴 후보(score, distance_m 포함). 서로 다른 가게로 된 코스를 좋은 순서로 돌려준다."""
    found = []
    for a in first:
        out = walk_minutes(a["distance_m"], pace)
        for b in second:
            if a["id"] == b["id"] or a["name"] == b["name"]:
                continue
            between, back = walk_minutes(meters(a["lat"], a["lon"], b["lat"], b["lon"]), pace), walk_minutes(b["distance_m"], pace)
            walking = out + between + back
            stays = split_stay(*kinds, None if max_minutes is None else max_minutes - walking - buffer)
            if stays is None:
                continue
            opens, doubts = [], []
            for place, arrive, stay in ((a, out, stays[0]), (b, out + stays[0] + between, stays[1])):
                s = hours.at_minute(place.get("hours"), now, arrive)
                if s and (not s["open"] or (s["until"] is not None and s["until"] < stay)):
                    break
                opens.append(s)
                doubts.append(s is None and quality.likely_closed(place, now + datetime.timedelta(minutes=arrive), min(stay, 30)))
            if len(opens) < 2:
                continue
            score = a["score"] + b["score"] - 0.02 * walking - 0.01 * between - 0.6 * sum(doubts)
            found.append((-score, a["id"], b["id"], a, b, out, between, back, stays, opens, doubts))
    found.sort(key=lambda x: x[:3])
    courses, used = [], set()
    for _, ida, idb, a, b, out, between, back, stays, opens, doubts in found:
        if ida in used or idb in used:
            continue
        used |= {ida, idb}
        stops = [{**{k: p[k] for k in ("id", "name", "kind", "category", "lat", "lon", "address")}, "walk_min": walk, "stay_min": stay,
                  "open": s["open"] if s else None, "hours_today": s["today"] if s else None, "likely_closed": doubt}
                 for p, walk, stay, s, doubt in ((a, out, stays[0], opens[0], doubts[0]), (b, between, stays[1], opens[1], doubts[1]))]
        courses.append({"id": f"course{len(courses) + 1}", "stops": stops, "back_min": back, "total_min": out + between + back + sum(stays) + buffer})
        if len(courses) == limit:
            break
    return courses
