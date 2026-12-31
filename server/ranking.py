"""찾은 가게에 순위를 매긴다. 규칙으로 고를 때도, AI에게 후보를 보여 줄 때도 이 순서를 쓴다."""
from __future__ import annotations

import datetime
import json
import math
import urllib.parse
import urllib.request

import events
import food
import hours
import public_places
import quality
import weather

KST = datetime.timezone(datetime.timedelta(hours=9))
RADII = (200, 500, 1000)
PACE, BUFFER = 67, 7        # 1분에 걷는 거리(m), 돌아올 때 남겨 두는 시간(분). PlaceFinder.swift와 같다


def conditions(**changed):
    return {"kind": "any", "min_minutes": None, "max_minutes": None, "max_walk_minutes": None, "minimum_stay": None, "max_round_walk": None, "budget_krw": None, "quiet": False,
            "excludes_cafe": False, "radius_m": 1000, "keywords": [], "exclude_place_ids": [], "course": None, "tastes": [], "avoid": [], **changed}


def walk_minutes(distance):
    return max(1, math.ceil(distance * 1.3 / PACE))


def fetch_weather(lat, lon, opener=None):
    """Open-Meteo. 키가 필요 없다. 위치는 소수 둘째 자리까지만 보낸다."""
    q = urllib.parse.urlencode({"latitude": f"{lat:.2f}", "longitude": f"{lon:.2f}", "current": "temperature_2m,precipitation,weather_code"})
    with (opener or urllib.request.urlopen)(f"https://api.open-meteo.com/v1/forecast?{q}", timeout=5) as r:
        now = json.load(r)["current"]
    code = int(now["weather_code"])
    snow = code in (71, 73, 75, 77, 85, 86)
    rain = not snow and (float(now["precipitation"]) > 0 or 51 <= code <= 67 or 80 <= code <= 82 or code >= 95)
    return {"temperature_c": round(float(now["temperature_2m"])), "sky": "눈" if snow else "비" if rain else "비 없음"}


def sky_of(lat, lon):
    return weather.now(lat, lon, fetch_weather)


def minimum_stay(p, c):
    """추천과 시간 지도에서 같은 최소 체류 기준을 쓴다."""
    need = quality.need(p)
    floor = 7 if c["kind"] == "meal" and quality.quick(p) else 10
    return max(floor, c.get("minimum_stay") or 0, (c["min_minutes"] or 0) // 2, need if need >= 60 else 25 if need >= 40 else 0)


def rank(places, lat, lon, c, now, sky=None, home=None, audit=None):
    """lat, lon은 지금 있는 곳, home은 돌아가야 하는 곳(없으면 지금 있는 곳).
    목적에 맞는 정도 60%, 가까움 40%. 시각, 날씨, 남은 시간, 예산에 따라 맞는 정도를 낮춘다(quality.py)."""
    found, words, excluded, kind, tastes = [], [public_places.plain(k) for k in c["keywords"]], set(c["exclude_place_ids"]), c["kind"], set(c["tastes"])
    unwanted = food.blocker(c.get("avoid"))
    high = (c["radius_m"] + 1) / 111_000
    wide = high / math.cos(math.radians(lat))
    # 선택적 관측만 추가한다. 실제 필터를 다른 코드에서 재현하지 않는다.
    # 같은 가게 ID는 단계마다 한 번만 센다. 기존 랭킹 정렬에는 영향이 없다.
    def passed(stage, place):
        if audit is not None:
            audit.setdefault(stage, set()).add(place["id"])

    for p in places:
        passed("collected", p)
        if abs(p["lat"] - lat) > high or abs(p["lon"] - lon) > wide or "fits" in p and not p["fits"][kind]:      # 대부분은 여기서 걸러진다
            continue
        d = round(public_places.meters(lat, lon, p["lat"], p["lon"]))
        if d > c["radius_m"]:
            continue
        passed("scope", p)
        if p["id"] in excluded or (c["excludes_cafe"] and p["kind"] == "cafe"):
            continue
        if unwanted and unwanted(p):
            continue
        if words:
            text = public_places.plain(p["name"] + (p.get("category") or ""))
            if not any(w in text for w in words):
                continue
        passed("query", p)
        walk = walk_minutes(d)
        back = walk_minutes(public_places.meters(*home, p["lat"], p["lon"])) if home else walk
        if c.get("max_walk_minutes") and max(walk, back) > c["max_walk_minutes"]:
            continue
        if c.get("max_round_walk") and walk + back > c["max_round_walk"]:
            continue
        passed("walk_search", p)
        # 도착 시각을 계산할 수 있는 추천 요청에서만 지점 시간표를 적용한다.
        p = hours.with_schedule(p)
        seen = hours.at_place(p, now, walk)
        if seen and seen.get("order_in", 1) <= 0:
            continue
        is_open = seen["open"] if seen else None
        if c.get("minimum_stay") and seen and (not is_open or (seen["until"] is not None and seen["until"] < c["minimum_stay"])):
            continue
        fits, doubt = quality.now_fits({**p, "open": is_open}, now + datetime.timedelta(minutes=walk), sky)
        fit = fits[kind]
        if not fit:
            continue
        fit += 0.2 if c["quiet"] and p["kind"] in ("study", "library", "park", "book") else 0
        fit -= 0.18 if (c["quiet"] or kind == "coffee" and (c["max_minutes"] or 0) >= 45) and quality.unsettled(p) else 0          # 오래 앉을 사람에게 테이크아웃 가게는 뒤로
        if kind == "meal" and not words:
            fit -= quality.meal_cut(p, now + datetime.timedelta(minutes=walk), c["max_minutes"])
        elif kind == "any" and not words and p["kind"] == "restaurant" and not quality.mealtime(now + datetime.timedelta(minutes=walk)):
            fit -= 0.15           # 목적을 말하지 않았고 밥때도 아니면 밥집을 맨 앞에 두지 않는다
        fit += 0.35 if tastes and tastes & set(events.tags_of(p)) else 0
        fit -= 0.15 if p.get("booking") else 0         # 그냥 가서 바로 들어갈 수 있는 곳이 먼저다
        fit -= 0.35 if c["budget_krw"] and quality.USUAL_COST.get(p.get("category"), 0) > c["budget_krw"] else 0
        stay, need = None, quality.need(p)
        if c["max_minutes"]:
            stay = c["max_minutes"] - walk - back - BUFFER
            if is_open and seen["until"] is not None:
                stay = min(stay, seen["until"])
            if stay < minimum_stay(p, c):
                continue
            if stay < need:
                fit -= 0.1 if kind == "meal" and quality.quick(p) else 0.4
        score = 0.6 * fit + 0.4 * math.exp(-d / 600) - (1 if is_open is False else 0)
        found.append((-score, p["id"], {**p, "score": score, "distance": d, "walk_minutes": walk, "back_minutes": back, "stay_minutes": stay, "likely_closed": doubt, "wet": quality.is_wet(p, sky),
                                        "open": is_open, "hours_today": seen["today"] if seen else None}))
    found.sort(key=lambda x: x[:2])
    # 큰 건물이나 체인 하나가 목록을 다 차지하지 않게 한다.
    spots, chains, front, rest = {}, {}, [], []
    for _, _, p in found:
        spot, chain = (round(p["lat"], 4), round(p["lon"], 4)), quality.chain(p["name"]) or p["id"]
        spots[spot], chains[chain] = spots.get(spot, 0) + 1, chains.get(chain, 0) + 1
        (front if spots[spot] <= 3 and (chains[chain] <= 2 or c["keywords"]) else rest).append(p)
    return front + rest


def can_walk_in(p):
    """지금 가도 들어갈 수 있을 것 같은 곳. 닫혔거나, 닫았을 것 같거나, 미리 예약한 사람만 받는 곳이 아니다."""
    return p["open"] is not False and not p["likely_closed"] and not events.CLOSED_TO_WALK_IN.search(p.get("booking") or "")


def varied(ranked, c, count=3):
    """비슷한 곳 셋보다 서로 다른 선택지를 준다. 다만 훨씬 덜 맞는 곳을 종류가 다르다고 고르지는 않는다.
    닫혔거나 닫았을 것 같은 곳도 고르지 않는다."""
    good = [p for p in ranked if can_walk_in(p)]
    good = [p for p in good if not p.get("wet")] or good            # 비가 오면 자리가 남아도 바깥을 끼워 넣지 않는다
    out, seen = [], set()
    for p in good:
        key = (p["kind"], p.get("category") if p["kind"] in ("restaurant", "culture") else p["id"] if p["kind"] == "popup" and c["tastes"] else None)
        if p["score"] >= good[0]["score"] - 0.22 and (key not in seen or c["keywords"]):
            seen.add(key)
            out.append(p)
    return (out + [p for p in good if p not in out])[:count]
