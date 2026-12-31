"""두세 곳을 잇는 코스. 다녀와도 시간 안에 돌아오는 조합을 계산한다. AI는 이 가운데서 고르기만 한다."""
from __future__ import annotations

import datetime
import itertools

import events
import hours
import public_places
import quality
import ranking
import rules
from ranking import BUFFER, walk_minutes

SEE_WORDS = {"팝업", "굿즈", "콜라보", "미술관", "박물관", "공원", "서점", "시장", "영화관"}      # 구경할 곳을 가리키는 찾는 말
STAY = {"meal": (25, 50), "coffee": (20, 40), "see": (20, 50), "work": (30, 60), "any": (20, 40)}     # (최소, 보통) 머무는 분. 팀의 가정


def brief(p):
    """오래 볼 거리가 있는지 자료만으로 알 수 없는 곳. 전시나 팝업보다 짧게 머문다."""
    return p["kind"] in ("park", "market", "book") or p.get("category") == "명소"


def split_stay(kinds, room, stops=(), minimum=0):
    """쓸 수 있는 시간(room)을 각 곳에 나눈다. 최소 시간이 안 되면 None"""
    each = [(15, 35) if k == "see" and i < len(stops) and brief(stops[i]) else STAY[k] for i, k in enumerate(kinds)]
    low = [max(a, minimum) for a, _ in each]
    usual = [max(b, minimum) for _, b in each]
    if room is not None and "coffee" in kinds:          # 시간이 남으면 카페에서 20분까지 더 쉰다
        usual[kinds.index("coffee")] += min(20, max(0, room - sum(usual)))
    if room is None:
        return tuple(usual)
    extra = min(room, sum(usual)) - sum(low)
    if extra < 0:
        return None
    share = extra / max(1, sum(usual) - sum(low))
    return tuple(a + int(share * (b - a)) for a, b in zip(low, usual))


def _side(places, lat, lon, c, kind, keywords, now, sky, home):
    side = {**c, "max_round_walk": None, "minimum_stay": None, "kind": kind, "keywords": keywords, "min_minutes": None, "max_minutes": None}
    top = [p for p in ranking.rank(places, lat, lon, side, now, sky, home)
           if p["open"] is not False and not events.CLOSED_TO_WALK_IN.search(p.get("booking") or "") and not p.get("wet")
           and quality.fits(p)[kind] >= 0.6 and quality.need(p) <= STAY[kind][1]]        # 영화처럼 오래 걸리는 것은 코스에 넣지 않는다
    if not keywords:        # 메뉴를 말하지 않았으면 오래 앉아 있기 어려운 곳은 뒤로
        top.sort(key=lambda p: -(p["score"] - (0.15 if p.get("category") in quality.QUICK or kind == "coffee" and quality.unsettled(p) else 0)))
    return top


def split_words(kinds, keywords):
    """{목적: 찾는 말}. "전시 보고 파스타"의 파스타는 밥을 고를 때만 쓴다. 코스에 없는 목적의 말은 첫 곳에 쓴다."""
    out = {}
    for word in keywords:
        value = rules.word_kind(word)
        out.setdefault(value if value in kinds else kinds[0], []).append(word)
    return out


def plan(places, lat, lon, c, kinds, now, sky=None, home=None, limit=3, keep=()):
    """[{id, stops: [첫 곳, 다음 곳, ...], total_minutes}]. 서로 다른 가게로 된 코스를 좋은 순서로 돌려준다. keep은 되도록 남겨 둘 곳의 id"""
    sides, most = [], 25 if len(kinds) == 2 else 12
    asked = split_words(kinds, c["keywords"])
    used, later, hits = set(), now, set()
    for kind in kinds:
        top = _side(places, lat, lon, c, kind, asked.get(kind, []), later, sky, home)       # 도착할 무렵에 여는지로 고른다
        if kind in asked:
            hits |= {p["id"] for p in top}
        if kind in used and kind in asked:       # 팝업이 하나뿐이면 다른 구경거리로 채운다
            top += [p for p in _side(places, lat, lon, c, kind, [], later, sky, home) if p["id"] not in {x["id"] for x in top}]
        if kind == "see" and len(kinds) > 2:        # 가까운 서점이나 공원만으로 후보가 차지 않게 한다
            seen, mixed = {}, []
            for p in top:
                key = p["id"] if p["kind"] == "popup" else p["kind"] if p["kind"] != "culture" else p.get("category")
                seen[key] = seen.get(key, 0) + 1
                if seen[key] <= 3:
                    mixed.append(p)
            top = mixed
        sides.append(top[:most])
        used, later = used | {kind}, later + datetime.timedelta(minutes=STAY[kind][1])
    roomy = len(kinds) > 2 and (c["max_minutes"] or 180) >= 150 and c["radius_m"] > 500        # 오래 다닐 때는 10분쯤 걷는 것보다 볼 것이 중요하다
    found = []
    for combo in itertools.product(*sides):
        if len({p["id"] for p in combo}) < len(combo) or len({p["name"][:3] if p["kind"] != "popup" else p["name"] for p in combo}) < len(combo):         # 같은 체인 두 곳도 뺀다
            continue
        legs = [combo[0]["walk_minutes"]] + [walk_minutes(public_places.meters(a["lat"], a["lon"], b["lat"], b["lon"])) for a, b in zip(combo, combo[1:])]
        if c.get("max_walk_minutes") and max(legs) > c["max_walk_minutes"]:
            continue
        walking = sum(legs) + combo[-1]["back_minutes"]
        if c.get("max_round_walk") and walking > c["max_round_walk"]:
            continue
        room = None if c["max_minutes"] is None else c["max_minutes"] - walking - BUFFER
        stays = split_stay(kinds, room, combo, c.get("minimum_stay") or 0)
        if stays is None:
            continue
        stops, arrive = [], 0
        for p, walk, stay in zip(combo, legs, stays):
            arrive += walk
            s = hours.at_place(p, now, arrive)
            if s and s.get("order_in", 1) <= 0:
                break
            if s and (not s["open"] or (s["until"] is not None and s["until"] < stay)):
                break
            doubt = s is None and quality.likely_closed(p, now + datetime.timedelta(minutes=arrive), min(stay, 30))
            if doubt:           # 밤에 문 닫은 곳만 잇는 코스를 주지 않는다
                break
            stops.append({**p, "walk_minutes": walk, "stay_minutes": stay, "open": s["open"] if s else None,
                          "hours_today": s["today"] if s else None, "likely_closed": doubt})
            arrive += stay
        if len(stops) == len(kinds):
            score = sum(p["score"] for p in combo) - (0.008 if roomy else 0.02) * walking - 0.01 * sum(legs[1:])
            sights = [p for p, k in zip(combo, kinds) if k == "see"]
            if len(kinds) > 2:          # 시간이 넉넉하면 조금 걷더라도 볼 것이 있는 곳으로
                score += sum(0.15 if p["kind"] == "popup" or p.get("category") in ("박물관", "미술관", "갤러리") else -0.1 if p["kind"] == "park" else 0 for p in sights)
            score -= 0.3 * (len(sights) - len({p["kind"] if p["kind"] != "culture" else p.get("category") for p in sights})) if sights and sights[0]["kind"] != "popup" else 0      # 서점 두 곳, 같은 거리 두 곳은 지루하다
            score += 0.4 * sum(p["id"] in hits for p in combo)          # "팝업 두 군데"는 둘 다 팝업이 먼저다
            score += 0.25 * sum(p["id"] in keep for p in combo)          # 한 곳만 못 가면 나머지는 그대로 두는 편이 덜 헷갈린다
            found.append((-score, tuple(p["id"] for p in combo), stops, walking + sum(stays) + BUFFER))
    found.sort(key=lambda x: x[:2])
    courses, used = [], set()
    for _, ids, stops, total in found:
        if used & set(ids):
            continue
        used |= set(ids)
        courses.append({"id": f"course{len(courses) + 1}", "stops": stops, "total_minutes": total})
        if len(courses) == limit:
            break
    return courses
