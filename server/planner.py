"""추천 판정. 같은 입력과 근거에는 항상 같은 결과가 나온다. (AI를 쓰지 않는 순수 함수)"""
from __future__ import annotations

from dataclasses import dataclass

BUFFER_MIN = 7
DAY_MIN = 1440


@dataclass(frozen=True)
class Place:
    id: str
    radial_m: int | None                # 직선거리. 반경 판정에만 쓴다.
    dwell_min: int | None
    cost_krw: int | None
    outbound_min: int | None
    return_min: int | None
    window: tuple[int, int] | None      # 자정부터의 분. None=미확인, (0, 0)=휴무
    calm: bool
    proof_id: str                       # 빈 문자열이면 확인 기록이 없거나 유효기간이 지난 것


def judge(p, start, limit, radius, budget):
    """(총 소요 분, None) 또는 (None, 탈락 사유)를 돌려준다. budget=None은 예산 제한 없음."""
    if p.radial_m is None:
        return None, "NO_DISTANCE"
    if not 0 <= p.radial_m <= radius:
        return None, "OUT_OF_RADIUS"
    if not p.proof_id:
        return None, "NO_VALID_PROOF"
    if p.window is None:
        return None, "NO_HOURS"
    if p.cost_krw is None or p.cost_krw < 0:
        return None, "NO_COST"
    if p.outbound_min is None or p.return_min is None or min(p.outbound_min, p.return_min) < 0:
        return None, "NO_ROUTE"
    if p.dwell_min is None or p.dwell_min <= 0:
        return None, "NO_DWELL"
    if budget is not None and p.cost_krw > budget:
        return None, "OVER_BUDGET"
    arrival = start + p.outbound_min
    leave = arrival + p.dwell_min
    end = leave + p.return_min + BUFFER_MIN
    opens, closes = p.window
    if not (opens <= arrival and leave <= closes and end < DAY_MIN):
        return None, "CLOSED"
    if end - start > limit:
        return None, "OVER_TIME"
    return end - start, None


def total_minutes(p, start, limit, radius, budget):
    return judge(p, start, limit, radius, budget)[0]


def recommend(places, *, start, limit, radius, budget):
    """실용 1장 + (차분함이 확인된 다른 장소가 있으면) 무드 1장."""
    eligible = []
    for place in places:
        mins = total_minutes(place, start, limit, radius, budget)
        if mins is not None:
            eligible.append((mins, place))
    eligible.sort(key=lambda row: (row[0], row[1].id))
    if not eligible:
        return []
    practical = eligible[0]
    mood = next((r for r in eligible if r[1].calm and r[1].id != practical[1].id), None)
    scenes = [("practical", practical)]
    if mood is not None:
        scenes.append(("mood", mood))
    return [
        {
            "scene": scene,
            "place_id": p.id,
            "plan_minutes": mins,
            "proof_id": p.proof_id,
            "reason": "SHORTEST_TOTAL" if scene == "practical" else "CALM_TAG",
        }
        for scene, (mins, p) in scenes
    ]
