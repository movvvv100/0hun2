"""Gemini 연결. 따로 설치할 것 없이 파이썬 기본 기능만 쓴다. 키는 server/.env의 GEMINI_API_KEY."""
from __future__ import annotations

import json
import os
import time
import urllib.error
import urllib.request

import public_places

URL = "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"
KEY_NAME, DEFAULT_MODEL = "GEMINI_API_KEY", "gemini-3.8-flash"


def setting(name, default=""):
    value = os.environ.get(name, "")
    if not value and public_places.ENV_FILE.is_file():
        for line in public_places.ENV_FILE.read_text(encoding="utf-8").splitlines():
            key, _, text = line.partition("=")
            if key.strip() == name:
                value = text.strip()
    return value or default


def _post(body, timeout):
    req = urllib.request.Request(URL, json.dumps(body).encode(), {
        "Authorization": "Bearer " + setting(KEY_NAME), "Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.load(r)


def make_model(system, specs, post=_post, sleep=time.sleep):
    def step(messages, remaining):
        out = [{"role": "system", "content": system}]
        for m in messages:
            if m["role"] == "user":
                out.append(m)
            elif m["role"] == "assistant":
                out.append(m["raw"])
            else:
                out.append({"role": "tool", "tool_call_id": m["id"], "content": json.dumps(m["content"], ensure_ascii=False)})
        body = {"model": setting("GEMINI_MODEL", DEFAULT_MODEL), "messages": out, "reasoning_effort": "low",
                "tool_choice": "auto", "tools": [{"type": "function", "function": s} for s in specs]}
        end = time.monotonic() + remaining
        try:
            data = post(body, remaining)
        except urllib.error.HTTPError as e:
            left = end - time.monotonic() - 1
            if e.code not in (429, 500, 503) or left < 2:
                raise
            sleep(1)                            # 붐빌 때 한 번만 다시 시도
            data = post(body, left)
        message = data["choices"][0]["message"]
        calls = message.get("tool_calls") or []
        if not calls:
            return None
        call = calls[0]                         # 한 번에 하나씩만 실행한다
        return {"tool": call["function"]["name"], "args": json.loads(call["function"]["arguments"]), "id": call["id"],
                "raw": {**message, "role": "assistant", "tool_calls": [call]}}
    return step
