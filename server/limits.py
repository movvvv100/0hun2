"""공개 주소에서 무료 한도를 한 사람이 다 쓰지 못하게 막는다. 접속 주소는 메모리에 1분만 두고 기록하지 않는다."""
from __future__ import annotations

import threading
import time
from collections import deque


class Limit:
    def __init__(self, per_client_minute, per_minute, per_day, now=time.time):
        self.sizes, self.now = (per_client_minute, per_minute, per_day), now
        self.calls, self.lock = deque(), threading.Lock()
        self.day, self.today = None, 0

    def allow(self, client):
        with self.lock:
            now = self.now()
            while self.calls and now - self.calls[0][0] >= 60:
                self.calls.popleft()
            day = int((now + 9 * 3600) // 86400)        # 한국 날짜
            if day != self.day:
                self.day, self.today = day, 0
            mine, everyone, daily = self.sizes
            if self.today >= daily or len(self.calls) >= everyone or sum(c == client for _, c in self.calls) >= mine:
                return False
            self.calls.append((now, client))
            self.today += 1
            return True
