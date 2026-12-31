"""저장된 장소로 자연어 요청과 지도의 조건을 비교한다. --ollama는 로컬 모델만 사용한다."""
import argparse
import os
from datetime import datetime
from unittest.mock import patch

import ask
import ranking
import run_eval
import time_map

AT = datetime(2027, 1, 5, 14, 0, tzinfo=ask.KST)
STATIONS = ("홍대입구역", "용산역", "서울역", "성수역", "강남역", "수서역")
TEXT = "30분 남았어. 편도 5분 이내 카페에서 최소 20분은 작업할래."


def reference_frame(station, minimum):
    lat, lon = run_eval.SPOTS[station]
    # 답에서 조건을 복사하면 누락된 제약을 비교 대상까지 잃으므로 기준값을 직접 준다.
    before = ranking.conditions(kind="work", max_walk_minutes=5, radius_m=500)
    request = dict(lat=lat, lon=lon, fixed_kind=None, text="", event="refresh", before=before,
                   fixed_minutes=30, mode="fast", minimum_stay=minimum, simulation=True)
    with patch.object(ranking, "sky_of", return_value=run_eval.SKY):
        return time_map.preview(request, AT)["frames"][0]


def coverage():
    print("최소 체류 15분 · 역별 영업시간표 보유 후보 / 전체 후보")
    known = total = 0
    for station in STATIONS:
        frame = reference_frame(station, 15)
        known += frame["hours_known_count"]
        total += frame["count"]
        print(station, f"{frame['hours_known_count']}/{frame['count']}")
    print(f"합계 {known}/{total} · 미확인 {total - known}곳")


def evaluate(station, mode):
    lat, lon = run_eval.SPOTS[station]
    query = dict(text=TEXT, lat=lat, lon=lon, fixed_minutes=None, fixed_kind=None, mode=mode)
    frame = reference_frame(station, 20)
    if frame["count"] > len(frame["places"]):
        raise ValueError("지도 핀 상한을 넘는 지역은 전체 후보로 비교하세요.")
    allowed = {p["id"] for p in frame["places"]}
    reply = ask.ask(query, now=AT, sky_of=lambda *_: run_eval.SKY)
    intent = reply["intent"]
    parsed = (intent["max_minutes"], intent["max_walk_minutes"], intent["minimum_stay"], intent["kind"])
    picks = reply["picks"]
    ok = (parsed == (30, 5, 20, "work") and not reply["course"] and
          reply["status"] != "unavailable" and bool(picks) == bool(allowed) and
          all(p["id"] in allowed and max(p["walk_minutes"], p["back_minutes"]) <= 5 and
              20 <= (p["stay_minutes"] or 0) <= 30 - 7 - p["walk_minutes"] - p["back_minutes"]
              for p in picks))
    return ok, reply["by"], frame["count"], frame["hours_known_count"], [(p["name"], p["stay_minutes"]) for p in picks]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--ollama", action="store_true", help="동일한 입력으로 로컬 AI도 비교")
    parser.add_argument("--coverage", action="store_true", help="최소 체류 15분 기준으로 영업시간표 보유 건수도 집계")
    options = parser.parse_args()
    run_eval.only_saved_places()
    if options.coverage:
        coverage()
    passed = True
    for mode in (["fast", "ai"] if options.ollama else ["fast"]):
        matches = completed = 0
        for station in STATIONS:
            ok, by, count, known, picks = evaluate(station, mode)
            answered = mode == "fast" or by == "ai"
            completed += int(answered)
            matches += int(ok and answered)
            source = by if answered else f"{by} (AI 미응답, 평가 제외)"
            print(station, source, "조건 일치" if ok else "불일치", f"지도 {count}곳 중 영업시간표 {known}곳", picks, flush=True)
        score = f"{matches}/{completed}" if completed else "측정 불가"
        print(f"{mode} 직접 응답 {completed}/{len(STATIONS)} · 직접 응답 중 조건 일치 {score}")
        if mode == "ai" and completed == 0:
            print("AI 직접 응답 없음. 대체 응답은 AI 성능에 포함하지 않음.")
        passed &= matches == len(STATIONS)
    return 0 if passed else 1


if __name__ == "__main__":
    os.environ["AI_PROVIDER"] = "ollama"
    raise SystemExit(main())
