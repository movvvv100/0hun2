import csv
import json
import sys
import tempfile
import unittest
from dataclasses import replace
from datetime import datetime
from pathlib import Path

SERVER = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(SERVER))

import evidence
import make_fixtures
import make_replay
import service
import shops
from planner import Place, recommend

FAST = Place("fast", 410, 8, 8000, 5, 5, (600, 1080), False, "fixture-fast")
CALM = Place("calm", 680, 30, 12000, 7, 8, (600, 1080), True, "fixture-calm")
ARGS = dict(start=840, radius=1000, budget=15000)
WHEN, REQ = make_fixtures.WHEN, make_fixtures.REQ


class PlannerTest(unittest.TestCase):
    """실행제안서 11쪽 테스트"""

    def test_sixty_to_twenty_five(self):
        plan_a = recommend([CALM, FAST], limit=60, **ARGS)
        plan_b = recommend([CALM, FAST], limit=25, **ARGS)
        self.assertEqual([p["place_id"] for p in plan_a], ["fast", "calm"])
        self.assertEqual([p["plan_minutes"] for p in plan_a], [25, 52])
        self.assertEqual([p["place_id"] for p in plan_b], ["fast"])
        self.assertEqual(recommend([FAST], limit=24, **ARGS), [])

    def test_missing_or_outside_limits(self):
        for change in (dict(cost_krw=None), dict(return_min=None), dict(window=None), dict(proof_id=""),
                       dict(cost_krw=15001), dict(radial_m=1001), dict(radial_m=None), dict(dwell_min=None),
                       dict(window=(600, 850)), dict(window=(0, 0))):
            with self.subTest(change):
                self.assertEqual(recommend([replace(FAST, **change)], limit=60, **ARGS), [])

    def test_tie_break_by_id(self):
        other = replace(FAST, id="aaa", calm=True)
        for order in ([FAST, other], [other, FAST]):
            self.assertEqual([p["place_id"] for p in recommend(order, limit=60, **ARGS)], ["aaa"])


class EvidenceTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        self.db = self.dir / "t.db"
        with open(SERVER / "data" / "evidence_sample.csv", encoding="utf-8-sig", newline="") as f:
            self.row = next(csv.DictReader(f))

    def load(self, *changes, encoding="utf-8-sig"):
        path = self.dir / "t.csv"
        with open(path, "w", encoding=encoding, newline="") as f:
            w = csv.DictWriter(f, evidence.COLUMNS)
            w.writeheader()
            w.writerows({**self.row, **c} for c in changes)
        return evidence.import_csv(path, self.db, "sample")

    def ids(self, when=WHEN, **req):
        return [s["place_id"] for s in service.discover(self.db, {**REQ, **req}, when)["scenes"]]

    def test_excel_korean_encoding_and_formats(self):
        self.load({"비용_원": "8,000", "확인일": "2026. 12. 26", "유효기한": "2027/1/5"}, encoding="cp949")
        self.assertEqual(self.ids(), ["sample-01"])

    def test_bad_cell_keeps_old_data(self):
        self.load({})
        with self.assertRaises(evidence.ImportFailed) as e:
            self.load({"비용_원": "약 8천원", "월": "10시-22시"}, {"유효기한": "2027-02-30"})
        self.assertEqual(len(e.exception.errors), 4)     # 형식 3건 + ID 중복 1건
        self.assertEqual(self.ids(), ["sample-01"])

    def test_blank_row_is_skipped_and_gap_is_reported(self):
        count, gaps = self.load({c: "" for c in evidence.COLUMNS}, {"오는시간_분": "", "일": ""})
        self.assertEqual(count, 1)
        self.assertIn("오는시간_분", gaps[0])
        self.assertIn("영업시간(일)", gaps[0])
        self.assertEqual(self.ids(), [])

    def test_closed_expired_and_unknown_day(self):
        for change in ({"월": "휴무"}, {"월": ""}, {"임시휴무일": "2026-12-28"}, {"유효기한": "2026-12-27"},
                       {"확인일": "2026-12-29"}, {"출처": ""}, {"월": "11:00-14:00, 17:00-21:00"}):
            with self.subTest(change):
                self.load(change)
                self.assertEqual(self.ids(), [])

    def test_second_window_and_past_midnight(self):
        self.load({"월": "11:00-14:00, 17:00-02:00"})
        self.assertEqual(self.ids(WHEN.replace(hour=18)), ["sample-01"])
        self.assertEqual(self.ids(WHEN.replace(hour=23, minute=50)), [])

    def test_calm_only_in_observed_hours_and_when_asked(self):
        calm = {"장소ID": "calm", "체류_분": "30", "차분함_시간대": "13:00-17:00"}
        self.load({}, calm)
        self.assertEqual(self.ids(), ["sample-01", "calm"])
        self.assertEqual(self.ids(WHEN.replace(hour=18)), ["sample-01"])
        self.assertEqual(self.ids(mood=None), ["sample-01"])

    def test_no_budget_limit(self):
        self.load({"비용_원": "90000"})
        self.assertEqual(self.ids(), [])
        self.assertEqual(self.ids(budget_krw=None), ["sample-01"])


class ShopsTest(unittest.TestCase):
    def test_radius_order_and_unique(self):
        near, far = shops.search({"radius_m": 200}), shops.search({"radius_m": 1000})
        self.assertTrue(0 < len(near) < len(far))
        self.assertTrue(all(h["radial_m"] <= 200 for h in near))
        self.assertEqual(far, sorted(far, key=lambda h: (h["radial_m"], h["place_id"])))
        self.assertEqual(len({h["place_id"] for h in far}), len(far))

    def test_survey_ids_exist_in_search(self):
        with open(SERVER / "data" / "evidence_real.csv", encoding="utf-8-sig", newline="") as f:
            ids = {r["장소ID"] for r in csv.DictReader(f) if r["장소ID"]}
        self.assertLessEqual(ids, {h["place_id"] for h in shops.search({"radius_m": 1000})})


class ServiceTest(unittest.TestCase):
    def test_fixtures_match_code(self):
        for name, body in make_fixtures.build().items():
            saved = json.loads((make_fixtures.FIXTURES / f"{name}.json").read_text(encoding="utf-8"))
            self.assertEqual(saved, body, f"{name}: make_fixtures.py를 다시 실행하세요")

    def test_replay_file_matches_code(self):
        saved = json.loads(make_replay.OUT.read_text(encoding="utf-8"))
        self.assertEqual(saved, json.loads(json.dumps(make_replay.build())), "make_replay.py를 다시 실행하세요")

    def replan(self, changes, exclude=(), selected="sample-02", previous=REQ):
        with tempfile.TemporaryDirectory() as tmp:
            db = Path(tmp) / "t.db"
            evidence.import_csv(SERVER / "data" / "evidence_sample.csv", db, "sample")
            r = service.replan(db, {"previous": previous, "changes": changes, "exclude_place_ids": list(exclude),
                                    "selected_place_id": selected}, WHEN)
        return [s["place_id"] for s in r["scenes"]], r["change_reason"]

    def test_replan_for_each_kind_of_change(self):
        for changes, exclude, why in (({"available_minutes": 45}, (), "OVER_TIME"), ({"budget_krw": 10000}, (), "OVER_BUDGET"),
                                      ({"radius_m": 500}, (), "OUT_OF_RADIUS"), ({}, ("sample-02",), "EXCLUDED"),
                                      ({"mood": None}, (), "NOT_TOP_CHOICE")):
            with self.subTest(changes=changes, exclude=exclude):
                ids, reason = self.replan(changes, exclude)
                self.assertEqual(ids, ["sample-01"])
                self.assertEqual((reason["code"], reason["dropped_by"]), ("PLACE_CHANGED", why))
                self.assertEqual(reason["changed_fields"], list(changes))

    def test_replan_kept_none_and_relaxed(self):
        self.assertEqual(self.replan({"budget_krw": 10000}, selected="sample-01")[1]["code"], "PLACE_KEPT")
        self.assertEqual(self.replan({"available_minutes": 20})[1]["code"], "NO_ALTERNATIVE")
        ids, _ = self.replan({"available_minutes": 90}, selected=None, previous={**REQ, "available_minutes": 30})
        self.assertEqual(ids, ["sample-01", "sample-02"])
        self.assertEqual(self.replan({}, ["sample-01"], selected="sample-01")[0], ["sample-03", "sample-02"])

    def test_invalid_replan(self):
        ok = {"previous": REQ, "changes": {}, "exclude_place_ids": [], "selected_place_id": None}
        for change in ({"changes": {"anchor_id": "x"}}, {"changes": {"available_minutes": 0}}, {"changes": None},
                       {"exclude_place_ids": "a"}, {"selected_place_id": 1}, {"extra": 1}):
            with self.subTest(change), self.assertRaises(service.InvalidRequest):
                service.replan("none.db", {**ok, **change}, WHEN)

    def test_invalid_requests(self):
        for change in ({"radius_m": 1001}, {"available_minutes": 0}, {"available_minutes": True},
                       {"budget_krw": -1}, {"budget_krw": "15000"}, {"mood": "happy"}, {"anchor_id": "x"}, {"extra": 1}):
            with self.subTest(change), self.assertRaises(service.InvalidRequest):
                service.discover("none.db", {**REQ, **change}, WHEN)

    def test_search_failure_and_unknown_ids(self):
        def down(_):
            raise evidence.EvidenceUnavailable("timeout")
        self.assertEqual(service.discover("none.db", REQ, WHEN, down)["status"], "unavailable")
        with tempfile.TemporaryDirectory() as tmp:
            db = Path(tmp) / "t.db"
            evidence.import_csv(SERVER / "data" / "evidence_sample.csv", db, "real")
            hits = [{"place_id": "sample-01", "radial_m": 400}] * 2 + [{"place_id": "unknown", "radial_m": 1}]
            r = service.discover(db, REQ, WHEN, lambda _: hits)
            self.assertEqual([s["place_id"] for s in r["scenes"]], ["sample-01"])
            self.assertEqual(r["data_mode"], "live")


if __name__ == "__main__":
    unittest.main()
