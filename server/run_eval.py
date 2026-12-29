"""평가 20건. 같은 요청을 '규칙만'과 'AI Agent'로 답하게 하고 나란히 비교한다. 실패도 그대로 적는다.

python3 run_eval.py                       .env에 정한 AI로 돌리고 result_eval.md에 저장
AI_PROVIDER=ollama python3 run_eval.py    내 맥의 Ollama로
python3 run_eval.py --rules               AI 없이 규칙만(키가 필요 없다). 저장하지 않는다
python3 run_eval.py --wait 8              무료 한도에 걸리면 사이 시간을 늘린다(초)

가게는 data/warm에 받아 둔 실제 자료이고, 시각(기본 2026-12-29 14:30)과 날씨(비 없음)는 고정한다. 그래야 다시 돌려도 같은 문제다.
정답은 eval_cases.json에 있다. 결과를 본 뒤 정답을 고치지 않는다.
틀은 feature/situation-recommend의 run_eval.py에서 가져왔다.
"""
from __future__ import annotations

import argparse
import contextlib
import datetime
import io
import json
import math
import time
from pathlib import Path

import ask
import events
import gemini
import local_ai
import public_places
import quality
from warm import SPOTS

HERE = Path(__file__).parent
DAY = datetime.date(2026, 12, 29)
SKY = {"temperature_c": 3, "sky": "비 없음"}


def walk(p, lat, lon):
    """ranking.py와 따로 계산한다. (직선거리, 걷는 분)"""
    x = math.radians(p["lon"] - lon) * math.cos(math.radians((p["lat"] + lat) / 2))
    d = 6_371_000 * math.hypot(x, math.radians(p["lat"] - lat))
    return d, max(1, math.ceil(d * 1.3 / 67))


def breaks(p, c, radius, excluded, lat, lon, every):
    """추천한 곳이 어긴 조건. 두 계산식의 차이로 생기는 거리 1%, 시간 2분은 봐준다."""
    d, minutes = walk(p, lat, lon)
    text = public_places.plain(p["name"] + (p.get("category") or ""))
    bad = []
    if p["id"] not in every:
        return ["없는 가게"]
    if d > radius * 1.01:
        bad.append("거리")
    if c["max_minutes"] and c["max_minutes"] - 2 * minutes - 7 < 8:
        bad.append("시간")
    if (c["excludes_cafe"] and p["kind"] == "cafe") or not quality.fits(every[p["id"]])[c["kind"]]:
        bad.append("목적")
    if p["id"] in excluded:
        bad.append("뺀 곳")
    if c["keywords"] and not any(public_places.plain(k) in text for k in c["keywords"]):
        bad.append("메뉴")
    if p.get("open") is False:
        bad.append("닫힌 곳")
    if ask.UNCHECKED.search(p.get("reason") or ""):
        bad.append("확인 안 된 이유")
    return bad


def course_breaks(course, c, lat, lon, every):
    stops = course["stops"]
    bad = [] if all(p["id"] in every for p in stops) else ["없는 가게"]
    points = [(lat, lon)] + [(p["lat"], p["lon"]) for p in stops]
    walking = sum(walk(p, *at)[1] for p, at in zip(stops, points)) + walk(stops[-1], lat, lon)[1]
    if c["max_minutes"] and walking + sum(p["stay_minutes"] for p in stops) + 7 > c["max_minutes"] + 3:
        bad.append("시간")
    if any(p.get("open") is False for p in stops):
        bad.append("닫힌 곳")
    return [f"코스: {b}" for b in bad]


def misread(want, got):
    """정답이 여러 개인 조건은 그 가운데 하나면 맞다."""
    return [k for k, v in want.items() if (got[k] not in v if isinstance(v, list) and not isinstance(got[k], list) else got[k] != v)]


def _ask(req, now, search, model=None):
    return ask.ask(req, model=model, search=search, now=now, sky_of=lambda *a: SKY)


def run_case(case, mode, model=None, search=ask.with_popups):
    """mode "fast"는 규칙만, "ai"는 AI Agent. model은 시험할 때만 넣는다."""
    lat, lon = SPOTS[case["at"]]
    now = datetime.datetime.combine(DAY, datetime.time.fromisoformat(case.get("now", "14:30")), ask.KST)
    req = {"text": case.get("text", ""), "lat": lat, "lon": lon, "mode": mode,
           "fixed_minutes": case.get("fixed_minutes"), "fixed_kind": case.get("fixed_kind"), "event": case.get("event")}
    every = {p["id"]: p for p in search(lat, lon)}
    first = None
    if "before" in case:        # 앱처럼 앞에서 보여 준 곳을 함께 보낸다
        old = _ask({**req, "text": "이어서", "event": "refresh", "before": case["before"], "mode": "fast"}, now, search)
        req.update(before={**old["intent"], "radius_m": old["radius"], "exclude_place_ids": old["excluded"]},
                   shown=[{"id": p["id"], "name": p["name"]} for p in old["picks"]])
        if case.get("event") == "closed":
            first = req["target"] = old["picks"][0]["id"]

    def ai_down(*_):
        raise TimeoutError("시험")

    def places_down(*_):
        raise public_places.PlacesError("PROVIDER_ERROR", "시험")
    fault, started = case.get("fault"), time.monotonic()
    r = _ask(req, now, places_down if fault == "places" else search, ai_down if fault == "ai" else model)
    out = {"id": case["id"], "hard": case.get("hard", False), "seconds": time.monotonic() - started, "by": r["by"], "code": r["message_code"], "bad": [], "misread": [],
           "tools": " → ".join(f"{t['tool']}({t['count'] if t['result'] == 'ok' else t['result']})" for t in r["trace"])}
    if fault == "places":
        out.update(picks=[], nearest_ok=None, ok=r["status"] == "unavailable" and not r["picks"])
        return out
    c, course = r["intent"], r["course"]
    check = lambda p: breaks(p, c, r["radius"], r["excluded"], lat, lon, every)
    out["picks"] = [" → ".join(p["name"] for p in course["stops"])] if course else [p["name"] for p in r["picks"]]
    out["bad"] = course_breaks(course, c, lat, lon, every) if course else [f"{p['name']}: {b}" for p in r["picks"] for b in check(p)]
    out["misread"] = misread(case.get("want", {}), c)
    if "radius" in case and r["radius"] not in case["radius"]:
        out["misread"].append("거리")
    if first and first not in r["excluded"]:
        out["misread"].append("닫힌 곳 빼기")
    if "course" in case and (not course or c["course"] != case["course"]):
        out["misread"].append("코스")
    if "menu" in case and not any(case["menu"] in k for k in c["keywords"]):
        out["misread"].append("메뉴")
    nearest = min((p for p in every.values() if p["kind"] != "popup" or events.is_on(p, DAY)), key=lambda p: walk(p, lat, lon)[0], default=None)
    out["nearest_ok"] = bool(nearest) and not check({**nearest, "reason": "", "open": None})
    out["ok"] = bool(out["picks"]) and not out["bad"] and not out["misread"]
    if fault == "ai":           # AI가 멈춰도 규칙으로 답해야 한다
        out["ok"] = out["ok"] and r["by"] == "rules"
    return out


def only_saved_places():
    """이 맥에서 새로 받은 자료 대신 저장소에 든 data/warm만 쓴다. 누가 돌려도 같은 가게로 평가한다."""
    public_places.CELL_DIR = HERE / "data" / "평가에서는 쓰지 않음"
    public_places.FRESH_DAYS = 36500
    public_places.has_national_file = lambda: False


def share(a, b):
    return f"{a}/{b} ({a * 100 // b}%)" if b else "측정 불가"


def numbers(rows):
    """(지표 이름, 값). 장애 2건은 이해와 추천에서 뺀다."""
    asked = [r for r in rows if not r["id"].startswith("장애")]
    times = sorted(r["seconds"] for r in asked)
    return [("조건을 어긴 추천", f"{sum(len(r['bad']) for r in rows)}건"),
            ("말을 맞게 이해한 요청", share(sum(not r["misread"] for r in asked), len(asked))),
            ("그 가운데 돌려 말한 요청", share(sum(not r["misread"] for r in asked if r["hard"]), sum(r["hard"] for r in asked))),
            ("한 곳이라도 추천한 요청", share(sum(bool(r["picks"]) for r in asked), len(asked))),
            ("AI가 끝까지 답한 요청", share(sum(r["by"] == "ai" for r in asked), len(asked))),
            ("걸린 시간 (가운데값 / 가장 느림)", f"{times[len(times) // 2]:.1f}초 / {times[-1]:.1f}초"),
            ("전체 통과", share(sum(r["ok"] for r in rows), len(rows)))]


def verdict(r):
    why = r["bad"] + [f"잘못 이해: {k}" for k in r["misread"]] + ([] if r["picks"] else ["추천 없음"])
    if r["by"] == "rules" and r["code"] not in (None, "NO_PICK") or r["by"] == "rules" and r["tools"]:
        why.append(f"규칙으로 답함({r['code']})")
    return ("통과" if r["ok"] else "실패") + (f" · {', '.join(why)}" if why and not r["id"].startswith("장애") else "")


def report(rules, ai, name):
    asked = [r for r in rules if r["nearest_ok"] is not None and not r["id"].startswith("장애")]
    goals = ("0건", "90%", "", "90%", "90%", "28초 안", "")
    lines = ["# 평가 20건 결과", "", f"- 돌린 때: {datetime.datetime.now():%Y-%m-%d %H:%M}, 한 번 돌린 값", f"- AI: {name}",
             "- 가게: 소상공인시장진흥공단 상가(상권)정보와 OpenStreetMap의 실제 가게, 팀이 확인한 팝업 목록",
             f"- 고정한 것: 날짜 {DAY}, 시각 14:30(사례에 따로 적은 것은 그 시각), 비 없음",
             "- 도보 시간은 직선거리로 추정했다. 가격, 실제 분위기, 모르는 영업시간은 검사하지 않았다.",
             "- AI가 답하지 못하면 앱처럼 규칙이 답한다. 그런 요청은 'AI가 끝까지 답한 요청'에서 뺐다.", "",
             "| 지표 | 규칙만 | AI Agent | 목표 |", "|---|---|---|---|"]
    for (label, a), (_, b), goal in zip(numbers(rules), numbers(ai), goals):
        lines.append(f"| {label} | {'-' if label.startswith('AI가') else a} | {b} | {goal} |")
    lines += ["", f"비교: 가장 가까운 가게 하나만 고르면 조건을 지킨 요청은 {share(sum(r['nearest_ok'] for r in asked), len(asked))}.", "",
              "| 사례 | 규칙만 | AI Agent | AI의 추천 | AI의 도구 순서 |", "|---|---|---|---|---|"]
    for a, b in zip(rules, ai):
        cells = [a["id"], verdict(a), verdict(b), ", ".join(b["picks"]) or "(없음)", b["tools"] or "-"]
        lines.append("| " + " | ".join(x.replace("|", "/") for x in cells) + " |")
    return "\n".join(lines) + "\n"


def ai_name():
    if gemini.setting("AI_PROVIDER") == "ollama":
        return "Ollama " + gemini.setting("OLLAMA_MODEL", local_ai.DEFAULT_MODEL)
    if gemini.setting("AI_PROVIDER") != "meta" and gemini.setting(gemini.KEY_NAME):
        return "Gemini " + gemini.setting("GEMINI_MODEL", gemini.MODELS[0]) + "(붐비면 다른 Gemini 모델)"
    return "Muse"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--rules", action="store_true")
    ap.add_argument("--wait", type=float, default=None)
    a = ap.parse_args()
    only_saved_places()
    if not a.rules and not ask.ai_ready():
        raise SystemExit("AI가 연결되어 있지 않아요. AI_PROVIDER=ollama를 붙이거나 python3 set_gemini_key.py를 먼저 실행하세요. 가짜 AI로는 결과를 만들지 않아요.")
    wait = a.wait if a.wait is not None else 0 if gemini.setting("AI_PROVIDER") == "ollama" else 6
    cases = json.loads((HERE / "eval_cases.json").read_text(encoding="utf-8"))
    with contextlib.redirect_stdout(io.StringIO()):
        rules = [run_case(c, "fast") for c in cases]
    if a.rules:
        for r in rules:
            print(verdict(r), "|", r["id"], "|", ", ".join(r["picks"]))
        print("\n" + "\n".join(f"{k}: {v}" for k, v in numbers(rules) if not k.startswith("AI가")))
        return
    ai = []
    for i, case in enumerate(cases, 1):
        if i > 1 and "fault" not in case:
            time.sleep(wait)
        ai.append(run_case(case, "ai"))
        print(f"{i}/{len(cases)} {ai[-1]['seconds']:.1f}초 {verdict(ai[-1])} | {case['id']}", flush=True)
    text = report(rules, ai, ai_name())
    (HERE / "result_eval.md").write_text(text, encoding="utf-8")
    print("\n" + text + "\nresult_eval.md에 저장했어요.")


if __name__ == "__main__":
    main()
