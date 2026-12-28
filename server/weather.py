"""지금 날씨를 잠깐 기억해 둔다. 추천이 날씨를 기다리느라 늦어지지 않게 한다."""
from __future__ import annotations

import threading
import time

KEEP = 15 * 60      # 이만큼 지난 날씨는 다시 묻는다
RETRY = 60          # 실패하면 이만큼 쉰다
_known: dict = {}   # 칸 -> (받은 시각, 날씨 또는 None)
_asking: dict = {}
_lock = threading.Lock()


def now(lat, lon, fetch, wait=1.2, clock=time.time):
    """{"temperature_c", "sky"} 또는 None. 처음 묻는 곳은 wait초까지만 기다리고, 늦으면 다음 요청부터 쓴다."""
    cell = round(lat, 1), round(lon, 1)
    with _lock:
        saved = _known.get(cell)
        if saved and clock() - saved[0] < (KEEP if saved[1] else RETRY):
            return saved[1]
        done = _asking.get(cell)
        if done is None:
            done = _asking[cell] = threading.Event()
            threading.Thread(target=_ask, args=(cell, fetch, done, clock), daemon=True).start()
    done.wait(wait)
    saved = _known.get(cell)
    return saved[1] if saved and clock() - saved[0] < KEEP else None


def _ask(cell, fetch, done, clock):
    try:
        sky = fetch(*cell)
    except (OSError, ValueError, KeyError, TypeError):
        sky = None
    with _lock:
        if len(_known) > 500:
            _known.clear()
        _known[cell] = (clock(), sky)
        _asking.pop(cell, None)
    done.set()
