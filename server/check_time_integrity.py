"""저장된 장소로 자연어 요청과 지도의 조건을 비교한다. --ollama는 로컬 모델만 사용한다."""
import argparse
import json
import os
import time
import urllib.error
import urllib.request
from datetime import datetime
from unittest.mock import patch

import ask
import gemini
import local_ai
import ranking
import run_eval
import time_map

AT = datetime(2027, 1, 5, 14, 0, tzinfo=ask.KST)
STATIONS = ("홍대입구역", "용산역", "서울역", "성수역", "강남역", "수서역")
TEXT = "30분 남았어. 편도 5분 이내 카페에서 최소 {}분은 작업할래."


def reference_frame(station, minimum, minutes=30, walk=5, kind="work"):
    lat, lon = run_eval.SPOTS[station]
    # 답에서 조건을 복사하면 누락된 제약을 비교 대상까지 잃으므로 기준값을 직접 준다.
    before = ranking.conditions(kind=kind, max_walk_minutes=walk, radius_m=500)
    request = dict(lat=lat, lon=lon, fixed_kind=None, text="", event="refresh", before=before,
                   fixed_minutes=minutes, mode="fast", minimum_stay=minimum, simulation=True)
    with patch.object(ranking, "sky_of", return_value=run_eval.SKY):
        return time_map.preview(request, AT)["frames"][0]


def coverage():
    for minutes, walk, kind in [(30, 5, "work"), (45, 10, "work"), (45, 10, "meal")]:
        purpose = "작업" if kind == "work" else "식사"
        print(f"{purpose} {minutes}분 · 편도 {walk}분 · 최소 체류 15분 · 영업시간표 / 전체 후보")
        known = total = 0
        for station in STATIONS:
            frame = reference_frame(station, 15, minutes, walk, kind)
            # 화면에 표시되는 핀이 최대 100개이므로 전체 집계 필드를 사용한다.
            known += frame["hours_known_count"]
            total += frame["count"]
            print(station, f"{frame['hours_known_count']}/{frame['count']}")
        print(f"합계 {known}/{total} · 미확인 {total - known}곳")


def check_ollama(model):
    """설치된 로컬 모델만 확인한다. 모델을 내려받거나 다른 서비스로 전환하지 않는다."""
    url = local_ai.URL.rsplit("/", 1)[0] + "/tags"
    try:
        with urllib.request.urlopen(url, timeout=4) as response:
            names = {item["name"] for item in json.load(response)["models"]}
    except urllib.error.HTTPError as exc:
        return f"Ollama 모델 목록 요청 실패 (HTTP {exc.code})"
    except (OSError, ValueError, TypeError, KeyError) as exc:
        cause = getattr(exc, "reason", exc)
        if isinstance(cause, PermissionError):
            return "이 실행 환경에서 로컬 포트 연결이 차단됐습니다."
        if isinstance(cause, ConnectionRefusedError):
            return "Ollama 서버가 연결을 거절했습니다. 실행 여부를 확인하세요."
        return f"Ollama 모델 목록 확인 실패 ({type(cause).__name__})"
    if model not in names and f"{model}:latest" not in names:
        return f"설치된 모델 목록에서 {model}을 찾지 못했습니다."
    return None


def matches(reply, frame, minimum):
    if frame["count"] > len(frame["places"]):
        raise ValueError("지도 핀 상한을 넘는 지역은 전체 후보로 비교하세요.")
    allowed = {p["id"]: p for p in frame["places"]}
    intent = reply["intent"]
    parsed = (intent["max_minutes"], intent["max_walk_minutes"], intent["minimum_stay"], intent["kind"])
    picks = reply["picks"]
    if parsed != (30, 5, minimum, "work") or reply["course"] or reply["status"] == "unavailable":
        return False
    if not allowed:
        return not picks and reply["status"] == "empty"
    if not picks or len({p["id"] for p in picks}) != len(picks):
        return False
    for p in picks:
        ref = allowed.get(p["id"])
        if not ref or (p["walk_minutes"], p["back_minutes"]) != (ref["walk"], ref["back"]):
            return False
        if not minimum <= (p["stay_minutes"] or 0) <= ref["stay_cap"]:
            return False
    return True


def evaluate(station, mode, minimum):
    lat, lon = run_eval.SPOTS[station]
    query = dict(text=TEXT.format(minimum), lat=lat, lon=lon, fixed_minutes=None, fixed_kind=None, mode=mode)
    frame = reference_frame(station, minimum)
    start = time.monotonic()
    reply = ask.ask(query, now=AT, sky_of=lambda *_: run_eval.SKY)
    elapsed = time.monotonic() - start
    ok = matches(reply, frame, minimum)
    source = reply["by"]
    if mode == "ai" and source != "ai":
        source = f"대체 응답 ({reply['message_code'] or 'rules'})"
    picks = [(p["name"], p["stay_minutes"]) for p in reply["picks"]]
    print(station, source, "조건 일치" if ok else "불일치", f"후보 {frame['count']}곳",
          f"{elapsed:.1f}초", picks, flush=True)
    return ok, reply["by"] == "ai", bool(frame["count"])


def run_suite(mode):
    passed = True
    for minimum in (20, 15):
        print(f"\n{mode} · {TEXT.format(minimum)}")
        rows = [evaluate(station, mode, minimum) for station in STATIONS]
        valid = sum(ok for ok, _, _ in rows)
        print(f"최종 응답 조건 일치 {valid}/{len(rows)}")
        passed &= valid == len(rows)
        if mode == "ai":
            # finish가 추천할 수 없는 빈 지도는 앱의 빈 결과 처리로 따로 검사한다.
            eligible = [row for row in rows if row[2]]
            direct = [ok for ok, answered, _ in eligible if answered]
            score = f"{sum(direct)}/{len(direct)}" if direct else "측정 불가"
            print(f"추천 가능 사례 중 AI 직접 응답 {len(direct)}/{len(eligible)} · 직접 응답 조건 일치 {score}")
            empty = [ok for ok, _, has_places in rows if not has_places]
            if empty:
                print(f"후보 없는 사례의 앱 응답 일치 {sum(empty)}/{len(empty)} · AI 추천 평가 제외")
            passed &= bool(direct) and len(direct) == len(eligible)
    return passed


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--ollama", action="store_true", help="동일한 입력으로 로컬 AI도 비교")
    parser.add_argument("--coverage", action="store_true", help="작업과 식사 조건별 영업시간표 보유 건수도 집계")
    options = parser.parse_args()
    run_eval.only_saved_places()
    if options.coverage:
        coverage()
    passed = run_suite("fast")
    if options.ollama:
        os.environ["AI_PROVIDER"] = "ollama"
        model = gemini.setting("OLLAMA_MODEL", local_ai.DEFAULT_MODEL)
        print(f"\nOllama · {model}")
        problem = check_ollama(model)
        if problem:
            print(f"AI 측정 불가 · {problem} 추론을 시작하지 않았습니다.")
            return 2
        passed &= run_suite("ai")
    return 0 if passed else 1


if __name__ == "__main__":
    raise SystemExit(main())
