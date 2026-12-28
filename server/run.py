"""근거표를 DB에 넣고 처음 추천과, 상황이 바뀌었을 때의 재추천을 보여준다.

python3 run.py                              가상 데이터 (12/28 월 14:00 기준)
python3 run.py --real                       직접 조사한 data/evidence_real.csv (지금 시각)
python3 run.py --real --at "2026-12-28 14:00"
"""
from __future__ import annotations

import argparse
import json
import sys
from datetime import datetime
from pathlib import Path

import evidence
import service
import shops

HERE = Path(__file__).parent
FIRST = {"anchor_id": evidence.ANCHOR_ID, "radius_m": 1000, "available_minutes": 60,
         "budget_krw": 15000, "mood": "calm"}
WHY = {
    "NO_DISTANCE": "직선거리 미입력", "OUT_OF_RADIUS": "반경 밖", "NO_VALID_PROOF": "확인 기록이 없거나 유효기간이 아님",
    "NO_HOURS": "영업시간 미확인", "NO_COST": "비용 미확인", "NO_ROUTE": "왕복 시간 미확인", "NO_DWELL": "체류 시간 미입력",
    "OVER_BUDGET": "예산 초과", "CLOSED": "영업시간과 안 맞음", "OVER_TIME": "시간 초과",
}
CHANGE = {"PLACE_KEPT": "고른 장소 유지", "PLACE_CHANGED": "다른 곳으로 변경", "NO_ALTERNATIVE": "대안 없음"}
WHY.update({"EXCLUDED": "못 가게 된 곳", "NOT_TOP_CHOICE": "더 맞는 곳이 있음"})
# 상황 예시. (설명, 바뀐 조건, 고른 곳에 못 가는지)
SITUATIONS = [
    ("시간이 45분으로 줄었어요", {"available_minutes": 45}, False),
    ("예산을 1만 원으로 줄일래요", {"budget_krw": 10000}, False),
    ("500m 안에서만 움직일래요", {"radius_m": 500}, False),
    ("고른 곳이 닫혔어요", {}, True),
]


def show(title, response, rows=()):
    print(f"\n== {title} ==")
    for s in response["scenes"]:
        t = s["timing_breakdown"]
        name = "실용" if s["scene"] == "practical" else "무드"
        print(f"  [{name}] {s['label']} · 총 {s['plan_minutes']}분 "
              f"(가기 {t['outbound_min']} + 체류 {t['dwell_min']} + 오기 {t['return_min']} + 여유 {t['buffer_min']}) "
              f"· {s['cost_krw']:,}원")
    if not response["scenes"]:
        print("  현재 확인한 후보 중 이 조건의 계획을 만들 수 없어요.")
    if rows:
        print("  후보별 판정")
    for label, minutes, reason in rows:
        print(f"    {'O' if reason is None else 'X'} {label}: {f'{minutes}분' if reason is None else WHY[reason]}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--real", action="store_true", help="직접 조사한 근거표 사용")
    ap.add_argument("--at", help='기준 시각. 예: "2026-12-28 14:00"')
    ap.add_argument("--json", action="store_true", help="앱이 받을 JSON 출력")
    a = ap.parse_args()
    kind = "real" if a.real else "sample"
    db = HERE / "data" / f"{kind}.db"
    try:
        count, gaps = evidence.import_csv(HERE / "data" / f"evidence_{kind}.csv", db, kind)
    except evidence.ImportFailed as e:
        sys.exit("근거표를 고쳐 주세요. DB는 바꾸지 않았어요.\n  - " + "\n  - ".join(e.errors))
    if not count:
        sys.exit("아직 입력된 장소가 없어요. data/evidence_real.csv를 채워 주세요.")
    try:
        when = (datetime.strptime(a.at, "%Y-%m-%d %H:%M").replace(tzinfo=service.KST) if a.at
                else datetime.now(service.KST) if a.real else datetime(2026, 12, 28, 14, 0, tzinfo=service.KST))
    except ValueError:
        sys.exit('--at은 "2026-12-28 14:00" 형식으로 적어 주세요.')

    search = shops.search if a.real else None
    plan_a = service.discover(db, FIRST, when, search)
    # 카드가 두 장이면 무드를 골랐다고 본다
    selected = plan_a["scenes"][-1]["place_id"] if plan_a["scenes"] else None
    plans = [(text, service.replan(db, {
        "previous": FIRST, "changes": changes, "selected_place_id": selected,
        "exclude_place_ids": [selected] if closed and selected else [],
    }, when, search)) for text, changes, closed in SITUATIONS]
    if a.json:
        print(json.dumps({"discover": plan_a, "replan": [p for _, p in plans]}, ensure_ascii=False, indent=2))
        return
    print(f"{'직접 조사한' if a.real else '가상'} 데이터 {count}곳 · 기준 {when:%Y-%m-%d %H:%M} · 1km · 15,000원 · 차분함")
    print("도구 기록: " + " -> ".join(f"{t['tool']} {t['count']}곳" for t in plan_a["tool_trace"]))
    if gaps:
        print("\n아직 빈 칸")
        for g in gaps:
            print("  -", g)
    show("처음 추천 (60분)", plan_a, service.explain(db, FIRST, when, search))
    for text, plan in plans:
        show(text, plan)
        change = plan["change_reason"]
        why = f" · 고른 곳이 빠진 이유: {WHY[change['dropped_by']]}" if change["dropped_by"] else ""
        print(f"  -> {CHANGE[change['code']]}{why}")


if __name__ == "__main__":
    main()
