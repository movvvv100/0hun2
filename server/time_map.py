"""한 곳에 들렀다 돌아오는 시간 지도. 후보를 한 번 계산하고 슬라이더는 기기에서 움직인다."""
import traceback
from datetime import timedelta

import ask
import events
import hours
import public_places
import ranking


def preview(sent, now):
    # 지도에서 추천을 명시적으로 요청할 때만 추가 필드를 읽는다. 기존 /v1/ask 계약은 그대로 둔다.
    simulation = False
    if isinstance(sent, dict) and "simulation" in sent:
        sent = dict(sent)
        simulation = sent.pop("simulation")
        if type(simulation) is not bool:
            raise ask.InvalidRequest("simulation은 참 또는 거짓이어야 합니다")
    minimum = None
    if isinstance(sent, dict) and "minimum_stay" in sent:
        sent = dict(sent)
        minimum = sent.pop("minimum_stay")
        if type(minimum) is not int or not 0 <= minimum <= 1440:
            raise ask.InvalidRequest("최소 체류 시간은 0~1440분입니다")
    if simulation and minimum is None:
        raise ask.InvalidRequest("출발 시뮬레이션에는 최소 체류 기준이 필요합니다")
    request = ask._validate(sent)
    if request["event"] != "refresh" or request["before"] is None:
        raise ask.InvalidRequest("시간 지도에는 검색 조건이 필요합니다")
    if minimum is not None and request["fixed_minutes"] is None:
        raise ask.InvalidRequest("지도 추천에는 총 시간이 필요합니다")
    origin = request["lat"], request["lon"]
    here = request.get("here")
    start = (here["lat"], here["lon"]) if here else origin
    home = origin if here else None
    c = {**request["before"], "course": None, "max_minutes": request["fixed_minutes"] if minimum is not None else 1440,
         # 지도에서 사용자가 하한을 바꿀 수 있도록 기초 자료에는 업종 기준만 적용한다.
         "min_minutes": None, "minimum_stay": None}
    nearby = ask.with_popups(*start)
    sky = ranking.sky_of(*start)
    if simulation:
        return simulate(nearby, c, minimum, now, sky, start, home, request.get("target"))
    places = [p for p in nearby if p["kind"] != "popup" or events.is_on(p, now.date())]
    if minimum is not None:
        return recommend(sent, places, c, minimum, now, sky, start, home)

    # 편도 한도 밖의 후보는 별도로 보관한다. 사용자가 대안을 고르기 전에는 지도에 섞지 않는다.
    cap = c["max_walk_minutes"]
    broader = {**c, "max_walk_minutes": cap + 5} if cap else c
    rows, extra, seen = [], [], set()
    for p in ranking.rank(places, *start, broader, now, sky, home):
        if not ranking.can_walk_in(p) or p["id"] in seen:
            continue
        seen.add(p["id"])
        walk, back = p["walk_minutes"], p["back_minutes"]
        target = extra if cap and max(walk, back) > cap else rows
        target.append(_row(p, c, now))
    return {"places": rows, "extra": extra, "buffer": ranking.BUFFER,
            "partial": public_places.is_partial(*start), "ai_ready": ask.ai_ready()}


def _row(p, conditions, at):
    walk, back = p["walk_minutes"], p["back_minutes"]
    # 체류 상한은 총시간에도 영향을 받으므로 실제 영업 마감은 별도로 보낸다.
    seen = hours.at_place(p, at, walk) if p["open"] is True else None
    until = seen.get("until") if seen else None
    return {"id": p["id"], "name": p["name"], "address": p.get("address"), "lat": p["lat"], "lon": p["lon"],
            "walk": walk, "back": back, "hours_known": p["open"] is True,
            "hours_source": p.get("hours_source") if seen else None,
            "hours_checked": p.get("hours_checked") if seen else None,
            "order_closes_in": walk + seen["order_in"] if seen and "order_in" in seen else None,
            "required": walk + back + ranking.BUFFER + ranking.minimum_stay(p, conditions),
            "stay_cap": p["stay_minutes"], "closes_in": walk + until if until is not None else None}


def _eligible(places, conditions, minimum, now, sky, start, home):
    eligible = {}
    for p in ranking.rank(places, *start, conditions, now, sky, home):
        if p["kind"] == "popup" and not events.is_on(p, (now + timedelta(minutes=p["walk_minutes"])).date()):
            continue
        if ranking.can_walk_in(p) and p["stay_minutes"] >= minimum:
            eligible.setdefault(p["id"], p)
    return eligible


def simulate(places, conditions, minimum, now, sky, start, home, target):
    """복귀 마감은 고정한다. 장소·날씨 조회는 한 번, 도착 시각과 영업시간 판정은 매 분 한다."""
    total = conditions["max_minutes"]
    frames = []
    for delay in range(min(10, total) + 1):
        remaining = total - delay
        c = {**conditions, "max_minutes": remaining}
        at = now + timedelta(minutes=delay)
        found = _eligible(places, c, minimum, at, sky, start, home) if remaining > ranking.BUFFER else {}
        # 지도 전송량을 제한해도 전체 개수와 직접 고른 장소는 보존한다.
        pins = list(found.values())[:100]
        if target in found and all(p["id"] != target for p in pins):
            pins[-1] = found[target]
        frames.append({"delay": delay, "count": len(found),
                       "hours_known_count": sum(p["open"] is True for p in found.values()),
                       "places": [_row(p, c, at) for p in pins]})
    return {"frames": frames, "minutes": total, "buffer": ranking.BUFFER,
            "ai_ready": ask.ai_ready(), "partial": public_places.is_partial(*start)}


def recommend(sent, places, conditions, minimum, now, sky, start, home):
    """한 곳 방문 조건으로 다시 검증한다. 모델은 통과한 장소에서만 고를 수 있다."""
    eligible = _eligible(places, conditions, minimum, now, sky, start, home)
    if not eligible:
        return {"by": "rules", "ids": []}
    if sent.get("mode") == "ai" and ask.ai_ready():
        candidates = [p for p in places if p["id"] in eligible]
        request = {**sent, "before": conditions, "fixed_kind": conditions["kind"], "shown": []}
        try:
            reply = ask.ask(request, search=lambda *_: candidates, now=now, sky_of=lambda *_: sky)
        except ask.InvalidRequest:
            raise
        except Exception:           # AI와 주고받다 생긴 오류로 지도까지 멈추지 않는다. 조건 기준으로 답한다
            traceback.print_exc()
            reply = {"by": "rules"}
        if reply["by"] == "ai" and not reply.get("course"):
            ids = [p["id"] for p in reply["picks"] if p["id"] in eligible]
            if ids:
                return {"by": "ai", "ids": ids[:3]}
    picks = ranking.varied(list(eligible.values()), conditions)
    return {"by": "rules", "ids": [p["id"] for p in picks]}
