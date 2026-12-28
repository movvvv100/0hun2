"""두 곳을 잇는 코스. 다녀와도 시간 안에 돌아오는 조합을 계산한다. AI는 이 가운데서 고르기만 한다."""
from __future__ import annotations

import datetime

import hours
import public_places
import quality
import ranking
from ranking import BUFFER, walk_minutes

STAY = {"meal": (25, 50), "coffee": (20, 40), "see": (20, 50), "work": (30, 60), "any": (20, 40)}     # (최소, 보통) 머무는 분. 팀의 가정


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


def plan(places, lat, lon, c, kinds, now, sky=None, home=None, limit=3):
    """[{id, stops: [첫 곳, 둘째 곳], total_minutes}]. 서로 다른 가게로 된 코스를 좋은 순서로 돌려준다."""
    sides = []
    for kind, keywords in zip(kinds, (c["keywords"], [])):
        side = {**c, "kind": kind, "keywords": keywords, "min_minutes": None, "max_minutes": None}
        top = [p for p in ranking.rank(places, lat, lon, side, now, sky, home) if p["open"] is not False and quality.fits(p)[kind] >= 0.6]
        if not keywords:        # 메뉴를 말하지 않았으면 오래 앉아 있기 어려운 곳은 뒤로
            top.sort(key=lambda p: -(p["score"] - (0.15 if p.get("category") in quality.QUICK else 0)))
        sides.append(top[:25])
    found = []
    for a in sides[0]:
        for b in sides[1]:
            if a["id"] == b["id"] or a["name"] == b["name"]:
                continue
            between = walk_minutes(public_places.meters(a["lat"], a["lon"], b["lat"], b["lon"]))
            walking = a["walk_minutes"] + between + b["back_minutes"]
            stays = split_stay(*kinds, None if c["max_minutes"] is None else c["max_minutes"] - walking - BUFFER)
            if stays is None:
                continue
            stops = []
            for p, walk, arrive, stay in ((a, a["walk_minutes"], a["walk_minutes"], stays[0]), (b, between, a["walk_minutes"] + stays[0] + between, stays[1])):
                s = hours.at_minute(p.get("hours"), now, arrive)
                if s and (not s["open"] or (s["until"] is not None and s["until"] < stay)):
                    break
                doubt = s is None and quality.likely_closed(p, now + datetime.timedelta(minutes=arrive), min(stay, 30))
                stops.append({**p, "walk_minutes": walk, "stay_minutes": stay, "open": s["open"] if s else None, "likely_closed": doubt})
            if len(stops) == 2:
                score = a["score"] + b["score"] - 0.02 * walking - 0.01 * between - 0.6 * sum(p["likely_closed"] for p in stops)
                found.append((-score, a["id"], b["id"], stops, walking + sum(stays) + BUFFER))
    found.sort(key=lambda x: x[:3])
    courses, used = [], set()
    for _, first, second, stops, total in found:
        if first in used or second in used:
            continue
        used |= {first, second}
        courses.append({"id": f"course{len(courses) + 1}", "stops": stops, "total_minutes": total})
        if len(courses) == limit:
            break
    return courses
