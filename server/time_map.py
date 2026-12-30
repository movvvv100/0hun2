"""한 곳에 들렀다 돌아오는 시간 지도. 후보를 한 번 계산하고 슬라이더는 기기에서 움직인다."""
import ask
import events
import public_places
import ranking


def preview(sent, now):
    request = ask._validate(sent)
    if request["event"] != "refresh" or request["before"] is None:
        raise ask.InvalidRequest("시간 지도에는 검색 조건이 필요합니다")
    origin = request["lat"], request["lon"]
    here = request.get("here")
    start = (here["lat"], here["lon"]) if here else origin
    home = origin if here else None
    # 시간만 바꾸는 미리보기다. 추천 세 곳만 추리거나 반경을 자동으로 넓히지 않는다.
    c = {**request["before"], "course": None, "max_minutes": 1440, "min_minutes": None}
    places = [p for p in ask.with_popups(*start) if p["kind"] != "popup" or events.is_on(p, now.date())]
    sky = ranking.sky_of(*start)
    rows = []
    seen = set()
    for p in ranking.rank(places, *start, c, now, sky, home):
        if not ranking.can_walk_in(p) or p["id"] in seen:
            continue
        seen.add(p["id"])
        walk, back = p["walk_minutes"], p["back_minutes"]
        rows.append({"id": p["id"], "name": p["name"], "lat": p["lat"], "lon": p["lon"],
                     "walk": walk, "back": back, "hours_known": p["open"] is True,
                     "required": walk + back + ranking.BUFFER + ranking.minimum_stay(p, c),
                     "stay_cap": p["stay_minutes"]})
    return {"places": rows, "buffer": ranking.BUFFER, "partial": public_places.is_partial(*start)}
