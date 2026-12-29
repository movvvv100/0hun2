"""Gemini 연결. 따로 설치할 것 없이 파이썬 기본 기능만 쓴다. 키는 server/.env의 GEMINI_API_KEY."""
from __future__ import annotations

import json
import os
import time
import urllib.error
import urllib.request

import public_places

URL = "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"
KEY_NAME = "GEMINI_API_KEY"
# 앞에서부터 쓰고, 붐비거나 늦으면 다음 것으로 넘어간다. GEMINI_MODEL을 정해 두면 그것을 맨 먼저 쓴다.
# 2026-12-29에 재 보니 3.8-flash는 30초가 지나도 답이 없었고, 3.5-flash-lite는 1~2초에 답했다.
MODELS = ("gemini-3.5-flash-lite", "gemini-flash-lite-latest", "gemini-3.1-flash-lite", "gemini-3.6-flash", "gemini-3.8-flash")
_resting: dict = {}       # 한도에 걸린 모델 -> 다시 써도 되는 시각. 물을 때마다 막힌 모델부터 부르지 않게 한다
REST_S = 60
ONE_TRY = 6       # 모델 하나를 기다리는 시간(초)


def setting(name, default=""):
    value = os.environ.get(name, "")
    if not value and public_places.ENV_FILE.is_file():
        for line in public_places.ENV_FILE.read_text(encoding="utf-8").splitlines():
            key, _, text = line.partition("=")
            if key.strip() == name:
                value = text.strip()
    return value or default


def _post(body, timeout, url=URL, key_name=KEY_NAME):
    req = urllib.request.Request(url, json.dumps(body).encode(), {
        "Authorization": "Bearer " + setting(key_name), "Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.load(r)


def make_model(system, specs, post=_post, sleep=time.sleep, models=None, one_try=ONE_TRY):
    first = setting("GEMINI_MODEL")
    names = list(models or dict.fromkeys([*([first] if first else []), *MODELS]))

    if post is _post:
        names.sort(key=lambda n: _resting.get(n, 0) > time.monotonic())        # 순서는 그대로 두고 쉬는 모델만 뒤로

    def step(messages, remaining):
        out = [{"role": "system", "content": system}]
        for m in messages:
            if m["role"] == "user":
                out.append(m)
            elif m["role"] == "assistant":
                out.append(m["raw"])
            else:
                out.append({"role": "tool", "tool_call_id": m["id"], "content": json.dumps(m["content"], ensure_ascii=False)})
        body = {"messages": out, "reasoning_effort": "low",
                "tool_choice": "auto", "tools": [{"type": "function", "function": f} for f in specs]}
        end = time.monotonic() + remaining
        while True:
            left = end - time.monotonic()
            try:
                data = post({"model": names[0], **body}, min(left, one_try))
                break                           # 되는 모델을 찾으면 이 대화가 끝날 때까지 그것만 쓴다
            except (urllib.error.HTTPError, OSError) as e:
                code = getattr(e, "code", None)
                if code in (400, 401, 403) or end - time.monotonic() < 2:
                    raise
                print(f"[AI] {names[0]} {code or '늦음'}, 다음 모델로", flush=True)
                if code == 429 and post is _post:
                    _resting[names[0]] = time.monotonic() + REST_S
                names.append(names.pop(0))      # 맨 뒤로 보내고, 시간이 남으면 다시 차례가 온다
                sleep(0.3)
        message = data["choices"][0]["message"]
        calls = message.get("tool_calls") or []
        if not calls:
            return None
        call = calls[0]                         # 한 번에 하나씩만 실행한다
        return {"tool": call["function"]["name"], "args": json.loads(call["function"]["arguments"]), "id": call["id"],
                "raw": {**message, "role": "assistant", "tool_calls": [call]}}
    return step
