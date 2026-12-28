"""내 맥의 Ollama 연결. 키와 요금이 없다. 시험할 때: AI_PROVIDER=ollama python3 try_ask.py"""
from __future__ import annotations

import json
import urllib.request

import gemini

URL, DEFAULT_MODEL, DEADLINE_S = "http://127.0.0.1:11434/api/chat", "qwen3:8b", 120


def _post(body, timeout):
    req = urllib.request.Request(URL, json.dumps(body).encode(), {"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.load(r)


def make_model(system, specs, post=_post):
    def step(messages, remaining):
        out = [{"role": "system", "content": system}]
        for m in messages:
            if m["role"] == "user":
                out.append(m)
            elif m["role"] == "assistant":
                out.append(m["raw"])
            else:
                out.append({"role": "tool", "tool_name": m["id"], "content": json.dumps(m["content"], ensure_ascii=False)})
        data = post({"model": gemini.setting("OLLAMA_MODEL", DEFAULT_MODEL), "messages": out, "stream": False, "think": False,
                     "tools": [{"type": "function", "function": s} for s in specs],
                     "options": {"num_ctx": 8192, "temperature": 0}}, remaining)
        message = data["message"]
        calls = message.get("tool_calls") or []
        if not calls:
            return None
        call = calls[0]                         # 한 번에 하나씩만 실행한다
        name, args = call["function"]["name"], call["function"]["arguments"]
        return {"tool": name, "args": json.loads(args) if isinstance(args, str) else args, "id": name,
                "raw": {"role": "assistant", "content": message.get("content") or "", "tool_calls": [call]}}
    return step
