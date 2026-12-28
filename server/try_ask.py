"""앱 없이 Agent만 시험한다. python3 try_ask.py  또는  python3 try_ask.py "3시 10분 기차 전까지 작업할 곳" """
import sys
import time

import ask
import gemini

print("AI:", gemini.setting("AI_PROVIDER", "gemini"))
for text in sys.argv[1:] or ["한 시간 반 정도 조용히 작업할 곳", "40분 남았는데 배고파", "비 오는데 책 읽을 곳"]:
    t = time.perf_counter()
    r = ask.ask({"text": text, "lat": 37.5299, "lon": 126.9648, "fixed_minutes": None, "fixed_kind": None})
    print(f"\n“{text}” → {r['status']} {r['message_code'] or ''} ({time.perf_counter() - t:.1f}초)")
    print("  이해한 조건:", r["intent"])
    print("  도구 순서:", " → ".join(f"{x['tool']}({x['result']}, {x['count']})" for x in r["trace"]) or "없음")
    for p in r["picks"]:
        print(f"  - {p['name']} · 걸어서 {p['walk_minutes']}분 · {p['reason']}")
