"""평가 채점기가 틀린 답을 정말 잡는지 확인한다. 실제 AI는 부르지 않는다."""
import json, sys, unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import ask, run_eval

CASES = {c["id"]: c for c in json.loads((run_eval.HERE / "eval_cases.json").read_text(encoding="utf-8"))}
LAT, LON = run_eval.SPOTS["성수역"]
CAFE = {"id": "a", "name": "가까운 카페", "kind": "cafe", "category": "카페", "lat": LAT + 0.001, "lon": LON, "address": "", "reason": "걸어서 3분"}
call = lambda tool, **args: {"tool": tool, "args": args, "id": "c", "raw": {}}


def script(*steps):
    left = iter(steps)
    return lambda messages, remaining: next(left, None)


class Eval(unittest.TestCase):
    def test_twenty_cases_with_known_places(self):
        self.assertEqual((len(CASES), sum(c.get("hard", False) for c in CASES.values())), (20, 8))
        self.assertTrue(all(c["at"] in run_eval.SPOTS for c in CASES.values()))

    def test_checker_finds_each_violation(self):
        c = {**ask.ranking.conditions(), "kind": "coffee", "max_minutes": 60}
        check = lambda p=CAFE, radius=500, excluded=(), **more: run_eval.breaks(p, {**c, **more}, radius, excluded, LAT, LON, {"a": CAFE})
        self.assertEqual(check(), [])
        self.assertEqual(check({**CAFE, "id": "지어낸 곳"}), ["없는 가게"])
        self.assertEqual(check(radius=50), ["거리"])
        self.assertEqual(check(max_minutes=15), ["시간"])
        self.assertEqual(check(excludes_cafe=True), ["목적"])
        self.assertEqual(check(excluded=["a"]), ["뺀 곳"])
        self.assertEqual(check(keywords=["라멘"]), ["메뉴"])
        self.assertEqual(check({**CAFE, "open": False}), ["닫힌 곳"])
        self.assertEqual(check({**CAFE, "reason": "조용해요"}), ["확인 안 된 이유"])

    def test_right_and_wrong_ai(self):
        case, search = CASES["돌려 말한 식사"], lambda *a: SHOPS
        at = run_eval.SPOTS[case["at"]]
        SHOPS = [{"id": k, "name": n, "kind": kind, "category": cat, "lat": at[0] + 0.001, "lon": at[1], "address": ""}
                 for k, n, kind, cat in (("m", "국밥집", "restaurant", "국/탕/찌개류"), ("c", "카페", "cafe", "카페"))]
        done = lambda i: call("finish", picks=[{"id": i, "reason": "가까운 곳"}])
        good = run_eval.run_case(case, "ai", script(call("search_places", kind="meal", radius=500, until="16:00"), done("m")), search)
        self.assertEqual((good["ok"], good["by"], good["misread"]), (True, "ai", []))
        bad = run_eval.run_case(case, "ai", script(call("search_places", kind="coffee", radius=500, until="16:00"), done("c")), search)
        self.assertEqual((bad["ok"], bad["misread"]), (False, ["kind"]))

    def test_rule_answer_is_not_counted_as_ai(self):
        def down(*a): raise TimeoutError
        with mock.patch("builtins.print"):
            row = run_eval.run_case(CASES["작업 1~2시간"], "ai", down)
        self.assertEqual(row["by"], "rules")
        self.assertEqual(dict(run_eval.numbers([row]))["AI가 끝까지 답한 요청"], "0/1 (0%)")
        self.assertIn("규칙으로 답함", run_eval.verdict({**row, "tools": "search_places(3)"}))
        self.assertIn("| 작업 1~2시간 |", run_eval.report([row], [row], "시험"))

    def test_failures_are_part_of_the_twenty(self):
        with mock.patch("builtins.print"):
            self.assertTrue(all(run_eval.run_case(CASES[k], "ai")["ok"] for k in CASES if k.startswith("장애")))


if __name__ == "__main__":
    unittest.main()
