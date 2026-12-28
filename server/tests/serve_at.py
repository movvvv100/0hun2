"""시험용 서버. 시각을 낮 2시 반으로 맞춰 켠다(그 뒤로는 실제처럼 흐른다). screens.sh가 쓴다."""
import datetime
import sys
from http.server import ThreadingHTTPServer
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import app
import ask

started = datetime.datetime.now(ask.KST)
shift = datetime.datetime(2026, 12, 29, 14, 30, tzinfo=ask.KST) - started


class Clock(datetime.datetime):
    @classmethod
    def now(cls, tz=None):
        return datetime.datetime.now(tz) + shift


ask.datetime = app.datetime = Clock
ThreadingHTTPServer(("127.0.0.1", 8000), app.Handler).serve_forever()
