"""Gemini 연결. 따로 설치할 것 없이 파이썬 기본 기능만 쓴다. 키는 server/.env의 GEMINI_API_KEY."""
from __future__ import annotations

import http.client
import io
import json
import os
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from concurrent.futures import FIRST_COMPLETED, ThreadPoolExecutor, wait

import public_places

URL = "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"
KEY_NAME = "GEMINI_API_KEY"
# 앞에서부터 쓰고, 붐비거나 늦으면 다음 것으로 넘어간다. GEMINI_MODEL을 정해 두면 그것을 맨 먼저 쓴다.
# 2026-12-29에 재 보니 3.8-flash는 30초가 지나도 답이 없었고, 3.5-flash-lite는 1~2초에 답했다.
MODELS = ("gemini-3.5-flash-lite", "gemini-flash-lite-latest", "gemini-3.1-flash-lite", "gemini-3.6-flash", "gemini-3.8-flash")
_resting: dict = {}       # 한도에 걸린 모델 -> 다시 써도 되는 시각. 물을 때마다 막힌 모델부터 부르지 않게 한다
REST_S = 60
ONE_TRY = 9       # 모델 하나를 기다리는 시간(초)
HEDGE_S = 2.5     # 이만큼 기다려도 답이 없으면 다음 모델에도 함께 묻는다


def setting(name, default=""):
    value = os.environ.get(name, "")
    if not value and public_places.ENV_FILE.is_file():
        for line in public_places.ENV_FILE.read_text(encoding="utf-8").splitlines():
            key, _, text = line.partition("=")
            if key.strip() == name:
                value = text.strip()
    return value or default


_lines: dict = {}         # 서버 이름 -> 쉬고 있는 연결. 물을 때마다 새로 잇지 않아서 한 번에 0.1~0.3초를 아낀다
_lines_lock = threading.Lock()
_racers = ThreadPoolExecutor(max_workers=8)


def _post(body, timeout, url=URL, key_name=KEY_NAME):
    data, headers = json.dumps(body).encode(), {"Authorization": "Bearer " + setting(key_name), "Content-Type": "application/json"}
    at = urllib.parse.urlsplit(url)
    if at.scheme != "https" or urllib.request.getproxies().get("https"):       # 프록시를 거치는 곳에서는 파이썬 기본 방식을 쓴다
        with urllib.request.urlopen(urllib.request.Request(url, data, headers), timeout=timeout) as r:
            return json.load(r)
    with _lines_lock:
        idle = _lines.setdefault(at.netloc, [])
        line = idle.pop() if idle else None
    for used in ([line] if line else []) + [None]:      # 쉬던 연결이 끊겨 있으면 새로 이어 한 번 더
        line = used or http.client.HTTPSConnection(at.netloc, timeout=timeout)
        line.timeout = timeout
        if line.sock:
            line.sock.settimeout(timeout)
        try:
            line.request("POST", at.path, data, headers)
            r = line.getresponse()
            status, reason, got = r.status, r.reason, r.read()
        except TimeoutError:
            line.close()
            raise
        except (OSError, http.client.HTTPException) as e:
            line.close()
            if used:
                continue
            raise e if isinstance(e, OSError) else ConnectionError(str(e)) from None
        if r.will_close:
            line.close()
        else:
            with _lines_lock:
                if len(idle) < 4:
                    idle.append(line)
                else:
                    line.close()
        if status != 200:
            raise urllib.error.HTTPError(url, status, reason, None, io.BytesIO(got))
        return json.loads(got)


def make_model(system, specs, post=_post, sleep=time.sleep, models=None, one_try=ONE_TRY, hedge=HEDGE_S):
    first = setting("GEMINI_MODEL")
    names = list(models or dict.fromkeys([*([first] if first else []), *MODELS]))
    if post is _post:
        names.sort(key=lambda n: _resting.get(n, 0) > time.monotonic())        # 순서는 그대로 두고 쉬는 모델만 뒤로

    def fastest(body, end):
        """앞의 모델이 hedge초 안에 답하지 않으면 다음 모델에도 묻고, 먼저 온 답을 쓴다. 실패하면 차례로 넘어간다."""
        running = {}

        def start():
            name = names[0]
            running[_racers.submit(post, {"model": name, **body}, max(0.5, min(end - time.monotonic(), one_try)))] = name
            names.append(names.pop(0))          # 맨 뒤로 보내고, 시간이 남으면 다시 차례가 온다
        start()
        while True:
            left = end - time.monotonic()
            can_race = len(running) < min(3, len(models or MODELS)) and len(names) > 1 and left > 2
            done, _ = wait(running, timeout=max(0.05, min(left, hedge) if can_race else left), return_when=FIRST_COMPLETED)
            if not done:
                if end - time.monotonic() <= 0.1:
                    raise TimeoutError("AI가 제한 시간 안에 답하지 않음")
                if can_race:
                    start()
                continue
            for job in done:
                name = running.pop(job)
                try:
                    data = job.result()
                except (urllib.error.HTTPError, OSError) as e:
                    code = getattr(e, "code", None)
                    if code in (400, 401, 403):
                        raise
                    print(f"[AI] {name} {code or '늦음'}, 다음 모델로", flush=True)
                    if code == 429 and post is _post:
                        _resting[name] = time.monotonic() + REST_S
                    if not running:
                        if end - time.monotonic() < 2:
                            raise
                        sleep(0.3)
                        start()
                    continue
                names.remove(name)
                names.insert(0, name)           # 되는 모델을 찾으면 이 대화가 끝날 때까지 그것부터 쓴다
                return data

    def step(messages, remaining):
        out = [{"role": "system", "content": system}]
        for m in messages:
            if m["role"] == "user":
                out.append(m)
            elif m["role"] == "assistant":
                out.append(m["raw"])
            else:
                out.append({"role": "tool", "tool_call_id": m["id"], "content": json.dumps(m["content"], ensure_ascii=False, separators=(",", ":"))})
        data = fastest({"messages": out, "reasoning_effort": "low",
                        "tool_choice": "auto", "tools": [{"type": "function", "function": f} for f in specs]}, time.monotonic() + remaining)
        message = data["choices"][0]["message"]
        calls = message.get("tool_calls") or []
        if not calls:
            return None
        call = calls[0]                         # 한 번에 하나씩만 실행한다
        return {"tool": call["function"]["name"], "args": json.loads(call["function"]["arguments"]), "id": call["id"],
                "raw": {**message, "role": "assistant", "tool_calls": [call]}}
    return step
