import json
import sys
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
sys.path.insert(0, str(Path(__file__).resolve().parent))

import agent
import run_eval
from test_agent import find, pick, script

LAT, LON = run_eval.SPOTS["성수역"]
SHOPS = [{"id": i, "name": i, "kind": k, "category": "", "hours": None, "lat": LAT + d / 111_000, "lon": LON, "address": ""} for i, k, d in (("스터디", "study", 200), ("국밥", "restaurant", 20))]


class EvalTest(unittest.TestCase):
    def setUp(self):
        p = mock.patch.object(agent.kakao, "ready", lambda: False)
        p.start()
        self.addCleanup(p.stop)

    def case(self, **k):
        return {"id": "x", "at": "성수역", "text": "말", **k}

    def go(self, case, *turns):
        return run_eval.run_case(case, script(*turns), lambda *a: SHOPS)

    def test_pass_and_baseline(self):
        r = self.go(self.case(want={"kind": "work", "max_minutes": 60}), [find(max_minutes=60)], [pick("스터디")])
        self.assertEqual((r["ok"], r["nearest_ok"]), (True, False))
        self.assertIn("| 조건을 어긴 추천 | 0건 |", run_eval.report([r]))

    def test_misread_and_missing_pick_fail(self):
        self.assertEqual(self.go(self.case(want={"max_minutes": 30}), [find(max_minutes=60)], [pick("스터디")])["misread"], ["max_minutes"])
        self.assertFalse(self.go(self.case(), [find()], [pick("없음")])["ok"])

    def test_violations_are_found(self):
        c = {**agent.default_conditions(), "kind": "work", "radius_m": 200, "max_minutes": 20, "exclude_place_ids": ["z"]}
        far = {"id": "z", "kind": "restaurant", "lat": LAT + 900 / 111_000, "lon": LON, "name": "z"}
        c["keywords"] = ["라멘"]
        self.assertEqual(run_eval.breaks(far, c, LAT, LON, set()), ["없는 가게", "거리", "시간", "목적", "뺀 곳", "메뉴"])

    def test_faults(self):
        self.assertTrue(self.go(self.case(fault="ai", want_error="AI_TIMEOUT"))["ok"])
        r = self.go(self.case(fault="places", want_error="PROVIDER_ERROR"), [find()])
        self.assertTrue(r["ok"])
        r["ok"] = False
        self.assertIn("0/1 (0%) | 90%", run_eval.report([r]))      # 뜻밖의 오류는 분모에서 빠지지 않는다

    def test_cases_file(self):
        cases = json.loads((run_eval.HERE / "eval_cases.json").read_text(encoding="utf-8"))
        self.assertEqual((len(cases), len({c["id"] for c in cases})), (20, 20))
        self.assertTrue(all(c["at"] in run_eval.SPOTS and set(c.get("want", {})) <= set(agent.default_conditions()) for c in cases))


if __name__ == "__main__":
    unittest.main()
