"""평가 20건. 실제 Gemini와 실제 전국 가게로 돌린다. 실패도 그대로 적는다.

python3 run_eval.py            결과를 result_eval.md에 저장
python3 run_eval.py --wait 8   무료 한도에 걸리면 사이 시간을 늘린다(초)

이해 정확도의 정답은 eval_cases.json에 있다. 결과를 본 뒤 정답을 고치지 않는다.
"""
from __future__ import annotations

import argparse
import datetime
import json
import math
import time
from pathlib import Path

import agent
import public_places

HERE = Path(__file__).parent
SPOTS = {"성수역": (37.5446, 127.0559), "서면역": (35.1578, 129.0592), "안성시청": (37.0080, 127.2797), "용산역": (37.5299, 126.9648)}


def walk(p, lat, lon):
    """agent.rank와 따로 계산한다. (직선거리, 걷는 분)"""
    x = math.radians(p["lon"] - lon) * math.cos(math.radians((p["lat"] + lat) / 2))
    d = 6_371_000 * math.hypot(x, math.radians(p["lat"] - lat))
    return d, max(1, math.ceil(d * 1.3 / 67))


def breaks(p, c, lat, lon, real_ids):
    """추천한 곳이 어긴 조건. 두 계산식의 차이로 생기는 거리 1%, 시간 2분은 봐준다."""
    d, minutes = walk(p, lat, lon)
    bad = []
    if p["id"] not in real_ids:
        bad.append("없는 가게")
    if d > c["radius_m"] * 1.01:
        bad.append("거리")
    if c["max_minutes"] and c["max_minutes"] - 2 * minutes - 7 < 8:
        bad.append("시간")
    if (c["excludes_cafe"] and p["kind"] == "cafe") or not agent.FIT[c["kind"]].get(p["kind"]):
        bad.append("목적")
    if p["id"] in c["exclude_place_ids"]:
        bad.append("뺀 곳")
    if not agent.matches(p, c["keywords"]):
        bad.append("메뉴")
    return bad


def course_breaks(course, c, lat, lon, real_ids):
    a, b = course["stops"]
    walking = walk(a, lat, lon)[1] + walk(b, a["lat"], a["lon"])[1] + walk(b, lat, lon)[1]
    bad = ["없는 가게"] if not {a["id"], b["id"]} <= real_ids else []
    if c["max_minutes"] and walking + a["stay_min"] + b["stay_min"] + 7 > c["max_minutes"] + 3:
        bad.append("시간")
    return bad


def misread(want, got):
    return [k for k, v in want.items() if (got[k] not in v if isinstance(v, list) else got[k] != v)]


def run_case(case, model, search):
    lat, lon = SPOTS[case["at"]]
    out = {"id": case["id"], "picks": [], "bad": [], "misread": [], "tools": "", "error": None, "could": None, "nearest_ok": None}
    base = {**agent.default_conditions(), **case.get("base", {})}
    now = datetime.datetime.now(agent.KST)
    if "now" in case:
        now = datetime.datetime.combine(datetime.date.today(), datetime.time.fromisoformat(case["now"]), agent.KST)

    def ai_down(*_):
        raise agent.AgentError("AI_TIMEOUT", "시험")

    def places_down(*_):
        raise public_places.PlacesError("PROVIDER_ERROR", "시험")
    fault, started = case.get("fault"), time.monotonic()
    try:
        shown = agent.rank(search(lat, lon, 1000, base["kind"]), lat, lon, base, 5, now)[0] if "base" in case else []
        started = time.monotonic()
        r = agent.run(case["text"], lat, lon, base, case.get("locked", False), [{"id": p["id"], "name": p["name"]} for p in shown],
                      model=ai_down if fault == "ai" else model, search=places_down if fault == "places" else search, now=now)
        out["seconds"] = time.monotonic() - started
        c = r["conditions"]
        every = search(lat, lon, 1000, "any")
        out["could"] = agent.rank(search(lat, lon, 1000, c["kind"]), lat, lon, c, now=now)[1] > 0
    except (agent.AgentError, public_places.PlacesError) as e:
        out["error"], out["seconds"] = e.code, time.monotonic() - started
        out["ok"] = e.code == case.get("want_error")
        return out
    ids = {p["id"] for p in every}
    out["picks"] = [p["name"] for p in r["picks"]]
    out["bad"] = [f"{p['name']}: {b}" for p in r["picks"] for b in breaks(p, c, lat, lon, ids)]
    if r["course"]:
        out["picks"] = [" → ".join(s["name"] for s in r["course"]["stops"])]
        out["bad"] = course_breaks(r["course"], c, lat, lon, ids)
    out["misread"] = misread(case.get("want", {}), c)
    if case.get("close_first") and shown and shown[0]["id"] not in c["exclude_place_ids"]:
        out["misread"].append("닫힌 곳 빼기")
    if case.get("course") and not r["course"]:
        out["misread"].append("코스")
    if case.get("menu") and not any(case["menu"] in k for k in c["keywords"]):
        out["misread"].append("메뉴")
    out["tools"] = " → ".join(f"{t['tool']}({t['count']})" for t in r["tool_trace"])
    nearest = min(every, key=lambda p: walk(p, lat, lon)[0], default=None)
    out["nearest_ok"] = bool(nearest) and not breaks(nearest, c, lat, lon, ids)
    out["model"] = r["model"]
    out["ok"] = "want_error" not in case and not out["bad"] and not out["misread"] and (bool(out["picks"]) or not out["could"])
    return out


def report(rows):
    expected = {"장애: AI 응답 없음", "장애: 가게 서버 멈춤"}
    asked = [r for r in rows if r["id"] not in expected]        # 오류로 답하지 못한 요청도 분모에 넣는다
    normal = [r for r in asked if r["could"] is not None]
    could = [r for r in normal if r["could"]]
    times = sorted(r["seconds"] for r in normal)

    def share(a, b):
        return f"{a}/{b} ({a * 100 // b}%)" if b else "측정 불가"
    lines = ["# 평가 20건 결과", "", f"- 돌린 때: {datetime.datetime.now():%Y-%m-%d %H:%M}",
             f"- 모델: {', '.join(sorted({r['model'] for r in normal if r.get('model')})) or '없음'}",
             "- 가게: 소상공인시장진흥공단 상가(상권)정보 API의 실제 가게",
             "- 시간 조건은 직선거리로 추정한 도보 시간으로 검사했다. 영업 여부와 가격은 검사하지 않았다.", "",
             "| 지표 | 결과 | 목표 |", "|---|---|---|",
             f"| 조건을 어긴 추천 | {sum(len(r['bad']) for r in rows)}건 | 0건 |",
             f"| 말을 맞게 이해한 요청 | {share(sum(not r['misread'] for r in normal), len(asked))} | 90% |",
             f"| 추천할 수 있을 때 추천한 요청 | {share(sum(bool(r['picks']) for r in could), len(could))} | 90% |",
             f"| 답까지 걸린 시간 (가운데값 / 가장 느림) | {f'{times[len(times) // 2]:.1f}초 / {times[-1]:.1f}초' if times else '측정 불가'} | 20초 안 |",
             f"| 비교: 가장 가까운 가게 하나만 골랐을 때 조건을 지킨 요청 | {share(sum(r['nearest_ok'] for r in normal), len(normal))} | |",
             f"| 전체 통과 | {share(sum(r['ok'] for r in rows), len(rows))} | |", "",
             "| 사례 | 추천 | 도구 순서 | 판정 |", "|---|---|---|---|"]
    for r in rows:
        why = r["bad"] + [f"잘못 이해: {k}" for k in r["misread"]] + ([f"오류 {r['error']}"] if r["error"] else [])
        cells = [r["id"], ", ".join(r["picks"]) or "(없음)", r["tools"] or "-", ("통과" if r["ok"] else "실패") + (f" · {', '.join(why)}" if why else "")]
        lines.append("| " + " | ".join(x.replace("|", "/") for x in cells) + " |")
    return "\n".join(lines) + "\n"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--wait", type=float, default=6)
    a = ap.parse_args()
    if not public_places.load_setting(agent.KEY_NAME):
        raise SystemExit("Gemini 키가 없어요. python3 set_key.py --gemini 를 먼저 실행하세요. 가짜 AI로는 결과를 만들지 않아요.")
    rows = []
    for case in json.loads((HERE / "eval_cases.json").read_text(encoding="utf-8")):
        if rows and "fault" not in case:
            time.sleep(a.wait)
        rows.append(run_case(case, agent.call_gemini, public_places.search))
        print("통과" if rows[-1]["ok"] else "실패", case["id"], rows[-1]["error"] or "", flush=True)
    text = report(rows)
    (HERE / "result_eval.md").write_text(text, encoding="utf-8")
    print("\n" + text + "\nresult_eval.md에 저장했어요.")


if __name__ == "__main__":
    main()
