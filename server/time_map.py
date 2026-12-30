"""한 곳에 들렀다 돌아오는 시간 지도. 후보를 한 번 계산하고 슬라이더는 기기에서 움직인다."""
import ask
import events
import public_places
import ranking


def preview(sent, now):
    # 지도에서 추천을 명시적으로 요청할 때만 추가 필드를 읽는다. 기존 /v1/ask 계약은 그대로 둔다.
    minimum = None
    if isinstance(sent, dict) and "minimum_stay" in sent:
        sent = dict(sent)
        minimum = sent.pop("minimum_stay")
        if type(minimum) is not int or not 0 <= minimum <= 1440:
            raise ask.InvalidRequest("최소 체류 시간은 0~1440분입니다")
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
         "min_minutes": None}
    places = [p for p in ask.with_popups(*start) if p["kind"] != "popup" or events.is_on(p, now.date())]
    sky = ranking.sky_of(*start)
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
        target.append({"id": p["id"], "name": p["name"], "lat": p["lat"], "lon": p["lon"],
                       "walk": walk, "back": back, "hours_known": p["open"] is True,
                       "required": walk + back + ranking.BUFFER + ranking.minimum_stay(p, c),
                       "stay_cap": p["stay_minutes"]})
    return {"places": rows, "extra": extra, "buffer": ranking.BUFFER,
            "partial": public_places.is_partial(*start), "ai_ready": ask.ai_ready()}


def recommend(sent, places, conditions, minimum, now, sky, start, home):
    """한 곳 방문 조건으로 다시 검증한다. 모델은 통과한 장소에서만 고를 수 있다."""
    eligible = {p["id"]: p for p in ranking.rank(places, *start, conditions, now, sky, home)
                if ranking.can_walk_in(p) and p["stay_minutes"] >= minimum}
    if not eligible:
        return {"by": "rules", "ids": []}
    if sent.get("mode") == "ai" and ask.ai_ready():
        candidates = [p for p in places if p["id"] in eligible]
        request = {**sent, "before": conditions, "fixed_kind": conditions["kind"], "shown": []}
        reply = ask.ask(request, search=lambda *_: candidates, now=now, sky_of=lambda *_: sky)
        if reply["by"] == "ai" and not reply.get("course"):
            ids = [p["id"] for p in reply["picks"] if p["id"] in eligible]
            if ids:
                return {"by": "ai", "ids": ids[:3]}
    picks = ranking.varied(list(eligible.values()), conditions)
    return {"by": "rules", "ids": [p["id"] for p in picks]}
