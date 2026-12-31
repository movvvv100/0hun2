"""모델이나 네트워크 없이 시간 조건 평가의 판정과 실패 처리를 검증한다."""
import io
import unittest
from contextlib import redirect_stdout
from unittest.mock import patch
from urllib.error import URLError

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import check_time_integrity as check


class TimeEvaluation(unittest.TestCase):
    def test_model_check(self):
        tags = b'{"models":[{"name":"qwen3:8b"}]}'
        with patch.object(check.urllib.request, "urlopen", return_value=io.BytesIO(tags)):
            self.assertIsNone(check.check_ollama("qwen3:8b"))
        with patch.object(check.urllib.request, "urlopen", return_value=io.BytesIO(tags)):
            self.assertIn("찾지 못", check.check_ollama("qwen3:4b"))
        for error, detail in [(PermissionError(), "차단"), (ConnectionRefusedError(), "거절")]:
            with patch.object(check.urllib.request, "urlopen", side_effect=URLError(error)):
                self.assertIn(detail, check.check_ollama("qwen3:8b"))

    def test_cutoff_and_duplicate(self):
        frame = dict(count=1, places=[dict(id="a", walk=1, back=1, stay_cap=17)])
        pick = dict(id="a", walk_minutes=1, back_minutes=1, stay_minutes=17)
        reply = dict(status="ok", course=None, picks=[pick],
                     intent=dict(max_minutes=30, max_walk_minutes=5, minimum_stay=15, kind="work"))
        self.assertTrue(check.matches(reply, frame, 15))
        for change in [dict(stay_minutes=18), dict(stay_minutes=14), dict(id="b"), dict(back_minutes=2)]:
            self.assertFalse(check.matches(dict(reply, picks=[dict(pick, **change)]), frame, 15))
        self.assertFalse(check.matches(dict(reply, picks=[pick, pick]), frame, 15))
        empty = dict(count=0, places=[])
        self.assertTrue(check.matches(dict(reply, picks=[], status="empty"), empty, 15))
        self.assertFalse(check.matches(dict(reply, picks=[], status="unavailable"), empty, 15))

    def test_empty_is_separate_and_fallback_is_not_ai(self):
        # 추천 가능한 건에서 규칙 대체가 섞이면 최종 조건이 맞아도 AI 검증은 실패한다.
        for direct in (True, False):
            rows = [(True, direct, True), (True, False, False)] * 2
            output = io.StringIO()
            with patch.object(check, "STATIONS", ("용산역", "서울역")), \
                    patch.object(check, "evaluate", side_effect=rows), redirect_stdout(output):
                self.assertEqual(check.run_suite("ai"), direct)
            self.assertIn("후보 없는 사례의 앱 응답 일치 1/1", output.getvalue())
            if not direct:
                self.assertIn("측정 불가", output.getvalue())
