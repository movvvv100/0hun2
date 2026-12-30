"""시연 전 점검. 켜져 있는 서버에 시연 문장을 그대로 보내 보고, 막히는 곳이 있으면 무엇을 해야 하는지 알려 준다.

python3 check_demo.py                              http://127.0.0.1:8000 을 점검
python3 check_demo.py http://127.0.0.1:8002        다른 주소
python3 check_demo.py --no-ai                      AI를 부르지 않는다(무료 한도를 아낄 때)
"""
from __future__ import annotations

import datetime
import json
import re
import sys
import time
import urllib.error
import urllib.request

import events

KST = datetime.timezone(datetime.timedelta(hours=9))
HONGDAE, YONGSAN = (37.5572, 126.9245), (37.5299, 126.9648)
DATE = "여자친구랑 데이트 왔는데 예약했던 장소가 문을 닫아서 3시간 정도 둘러볼 곳 알려줘. 애니 캐릭터 좋아해. 팝업 추천 좀"
NAMES = {"course": "코스가 나오는지", "picks": "추천이 나오는지", "popup": "팝업이 들어 있는지", "work": "작업할 곳으로 읽었는지", "meal": "밥집으로 읽었는지", "dropped": "닫힌 곳이 빠졌는지", "forty": "40분으로 줄었는지", "answer": "기간을 답했는지", "later": "2시간으로 늘었는지", "move": "성수로 옮길지 묻는지"}


def places(reply):
    return (reply["course"]["stops"] if reply.get("course") else []) + reply["picks"]


def ok(name, reply, before=None):
    if name == "course":
        return bool(reply.get("course")) and len(reply["course"]["stops"]) == 3
    if name == "popup":
        return any(p["kind"] == "popup" for p in places(reply))
    if name in ("work", "meal"):
        return reply["intent"]["kind"] == name
    if name == "dropped":
        return bool(places(reply)) and places(before)[0]["id"] not in {p["id"] for p in places(reply)}
    if name == "answer":
        return bool(reply.get("hold")) and re.search("까지|기간", reply["note"] or "") is not None
    if name == "later":
        return reply["intent"]["max_minutes"] == 120
    if name == "move":
        return (reply.get("elsewhere") or {}).get("name") == "성수역"
    if name == "forty":
        return reply["intent"]["max_minutes"] == 40
    return bool(places(reply))


# (제목, 문장, 위치, 앞의 답에 이어서 하는 말인지, 확인할 것)
RULES_ONLY = {"질문에 답하기", "기차가 늦어짐", "다른 동네"}          # AI 무료 한도를 아낀다
STEPS = (
    ("홍대 데이트", DATE, HONGDAE, False, ("course", "popup")),
    ("질문에 답하기", "첫 번째는 언제까지 해?", HONGDAE, True, ("answer",)),
    ("도착했는데 닫힘", "여기 문 닫았어", HONGDAE, True, ("picks", "dropped")),
    ("시간이 줄어듦", "시간이 40분으로 줄었어", HONGDAE, True, ("picks", "forty")),
    ("용산역 작업", "기차 전까지 1시간 반 남았어. 작업할 곳 알려줘", YONGSAN, False, ("picks", "work")),
    ("배고파짐", "배고파졌어", YONGSAN, True, ("picks", "meal")),
    ("기차가 늦어짐", "기차가 30분 늦어진대", YONGSAN, True, ("picks", "later")),
    ("다른 동네", "성수에서 두 시간 놀래", YONGSAN, False, ("picks", "move")),
)


def request(text, at, before, mode):
    body = {"text": text, "lat": at[0], "lon": at[1], "fixed_minutes": None, "fixed_kind": None, "mode": mode}
    if before:
        body |= {"before": {**before["intent"], "radius_m": before["radius"], "exclude_place_ids": before["excluded"]},
                 "shown": [{"id": p["id"], "name": p["name"]} for p in places(before)]}
    return body


def send(base, body):
    req = urllib.request.Request(base + "/v1/ask", json.dumps(body).encode(), {"Content-Type": "application/json"})
    began = time.monotonic()
    for _ in range(12):         # 처음 찾는 동네는 가게 목록을 받는 동안 기다린다
        with urllib.request.urlopen(req, timeout=90) as r:
            reply = json.load(r)
        if reply.get("message_code") != "STILL_LOADING":
            break
        time.sleep(1.5)
    return reply, time.monotonic() - began


def main(args):
    base = next((a for a in args if a.startswith("http")), "http://127.0.0.1:8000").rstrip("/")
    bad = 0

    def say(good, text, fix=""):
        nonlocal bad
        bad += not good
        print(("✅ " if good else "❌ ") + text + (f"\n   → {fix}" if fix and not good else ""), flush=True)

    try:
        with urllib.request.urlopen(base + "/health", timeout=5) as r:
            health = json.load(r)
    except (urllib.error.URLError, OSError, ValueError):
        say(False, f"서버가 {base} 에서 대답하지 않아요", "서버를 먼저 켜 주세요. 포트가 다르면 주소를 뒤에 적어 주세요.")
        return 1
    say(True, "서버가 켜져 있어요")
    say(health["has_key"], "상가 공공데이터 키", "python3 set_key.py 로 넣어 주세요. 없어도 저장해 둔 역 주변은 나와요.")
    use_ai = "--no-ai" not in args
    if use_ai:
        say(health["ai_ready"], "AI 키", "python3 set_gemini_key.py 로 넣어 주세요. 없으면 규칙으로만 추천해요.")
    today = datetime.datetime.now(KST).date()
    left = [p for p in events.load() if events.is_on(p, today)]
    soon = [p["name"] for p in left if p.get("end") and (datetime.date.fromisoformat(str(p["end"])) - today).days < 2]
    say(len(left) >= 5, f"오늘 열려 있는 팝업 {len(left)}곳" + (f" (곧 끝남: {', '.join(soon)})" if soon else ""), "data/events.csv 를 새로 확인해 채워 주세요.")

    hour = datetime.datetime.now(KST).hour
    if not 10 <= hour < 20:
        print("⚠️  지금은 닫은 곳이 많은 시각이에요. 아래 결과는 발표할 시각과 달라요. 낮에 한 번 더 점검해 주세요.")
    before, slow = None, 0
    for title, text, at, follows, checks in STEPS:
        first = None
        for mode in ("fast", "ai") if use_ai and health["ai_ready"] and title not in RULES_ONLY else ("fast",):
            try:
                reply, took = send(base, request(text, at, before if follows else None, mode))
            except (urllib.error.URLError, OSError, ValueError) as e:
                say(False, f"{title}: 답을 받지 못했어요 ({e})", "서버 화면의 오류를 확인해 주세요.")
                continue
            wrong = [NAMES[c] for c in checks if not ok(c, reply, before)]
            who = "AI" if reply["by"] == "ai" else "규칙"
            names = reply["note"] if reply.get("hold") else " → ".join(p["name"] for p in (reply["course"]["stops"] if reply.get("course") else reply["picks"][:1]))
            if mode == "ai" and reply["by"] != "ai":
                say(False, f"{title}: AI가 답하지 못해 규칙으로 골랐어요 ({reply['message_code']}, {took:.1f}초)", "무료 한도이면 1분 뒤 다시 해 보세요. 이때도 앱에는 추천이 그대로 보여요.")
            else:
                say(not wrong, f"{title} [{who} {took:.1f}초] {names}", "다시 볼 것: " + ", ".join(wrong) if wrong else "")
            slow = max(slow, took) if mode == "ai" else slow
            first = first or reply
        before = before if first and first.get("hold") else first or before          # 질문은 화면의 목록을 바꾸지 않는다
    if slow > 12:
        print(f"⚠️  AI가 가장 느릴 때 {slow:.0f}초 걸렸어요. 그동안 먼저 고른 추천이 보이니, 기다리지 말고 설명을 이어 가세요.")
    print("\n모두 괜찮아요." if not bad else f"\n확인할 것이 {bad}개 있어요.")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
