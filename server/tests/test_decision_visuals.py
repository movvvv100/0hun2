"""새 표시가 실제 측정값에만 의존하는지 확인."""
import unittest
import agent
import decision_report


class DecisionVisuals(unittest.TestCase):
    def test_actual_tool_trace_and_returned_error(self):
        actions = iter([
            {"tool": "check_weather", "args": {}, "raw": {}, "id": "1"},
            {"tool": "finish", "args": {}, "raw": {}, "id": "2"},
        ])
        status, trace = agent.run(lambda *_: next(actions),
                                  {"check_weather": lambda: {"error": "자료 없음"},
                                   "finish": lambda: {"count": 1}}, "요청")
        self.assertEqual(status, "done")
        self.assertTrue(trace[0]["returned_error"])
        self.assertEqual(trace[1]["count"], 1)
        self.assertLessEqual(trace[0]["elapsed_ms"], trace[1]["elapsed_ms"])
        for row in trace:
            self.assertGreaterEqual(row["elapsed_ms"], row["tool_ms"])
            self.assertGreaterEqual(row["tool_ms"], 0)

    def test_report_does_not_invent_ai_scores(self):
        rules = [("A역", 15, True, False, True), ("B역", 20, False, False, False)]
        report = decision_report.render(rules, [("조건", 1, 3)])
        self.assertIn("1/2 (50.0%)", report)
        self.assertIn("미측정", report)
        self.assertIn("AI를 호출하지 않았습니다", report)
        # 추천 가능한 사례 중 대체 응답은 직접 AI 성공에서 제외한다.
        ai = [("A역", 15, True, True, True), ("B역", 15, True, False, True), ("C역", 20, True, False, False)]
        report = decision_report.render(rules, [], ai, "<측정>")
        self.assertIn("1/2 (50.0%)", report)
        self.assertIn("1/1 (100.0%)", report)
        self.assertIn("&lt;측정&gt;", report)
