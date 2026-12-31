"""직접 만든 AI Agent의 반복 구조. AI가 도구를 고르고, 서버가 실행하고, 결과를 보고 다음 행동을 정한다.

멈추는 때: finish 성공 / 도구 5번 / 제한 시간 / 같은 도구를 같은 입력으로 또 부름 / 없는 도구 / AI 오류
"""
from __future__ import annotations

import json
import time

MAX_CALLS, DEADLINE_S = 6, 28       # 규칙으로 고른 답을 먼저 보여 주므로 AI는 조금 더 기다려도 된다


def run(model, tools, request, clock=time.monotonic, deadline=DEADLINE_S):
    """model(messages, 남은 초) -> {"tool", "args", "id", "raw"} 또는 None(도구를 부르지 않음)"""
    messages, trace, seen, t0 = [{"role": "user", "content": request}], [], set(), clock()
    nudged = False
    measured_start = time.monotonic()
    while len(trace) < MAX_CALLS:
        remaining = deadline - (clock() - t0)
        if remaining <= 0:
            return "deadline", trace
        try:
            step = model(messages, remaining)
        except Exception as e:                  # 키 오류, 시간 초과, 연결 끊김, 이상한 답
            print(f"[AI_ERROR] {type(e).__name__}: {e}", flush=True)
            return "ai_error", trace
        if step is None:                        # 말로만 답하면 한 번만 다시 알려 준다
            if nudged:
                return "no_call", trace
            nudged = True
            messages.append({"role": "user", "content": "말로 답하지 말고 도구를 부를 것. 다 찾았으면 finish로 고를 것."})
            continue
        name, args = step["tool"], step["args"]
        tool_start = time.monotonic()
        row = {"tool": name, "count": None}

        def record_time():
            finished = time.monotonic()
            row["elapsed_ms"] = max(0, round((finished - measured_start) * 1000))
            row["tool_ms"] = max(0, round((finished - tool_start) * 1000))
        trace.append(row)
        if name not in tools:
            row["result"] = "blocked"
            record_time()
            return "blocked", trace
        key = name + json.dumps(args, sort_keys=True, ensure_ascii=False)
        if key in seen:
            row["result"] = "no_progress"
            record_time()
            return "no_progress", trace
        seen.add(key)
        try:
            content, row["result"] = tools[name](**args), "ok"
        except (TypeError, ValueError, KeyError) as e:      # 잘못 넣은 값은 AI에게 돌려줘 고치게 한다
            content, row["result"] = {"error": str(e)[:200]}, "error"
        record_time()
        if isinstance(content, dict):
            row["count"] = content.get("count")
            if content.get("error"):
                row["returned_error"] = True
        if name == "finish" and row["result"] == "ok":
            return "done", trace
        messages.append({"role": "assistant", "raw": step["raw"]})
        messages.append({"role": "tool", "id": step["id"], "content": content})
    return "max_calls", trace
