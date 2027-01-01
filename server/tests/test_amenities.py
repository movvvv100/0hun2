import gzip
import json
import sys
import unittest
from datetime import date, datetime
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import amenities, ask, quality
from test_ask import fast


class Amenities(unittest.TestCase):
    def setUp(self):
        self.row = next(iter(amenities.registry().values()))
        self.shop = {**{k: self.row[k] for k in ("id", "name", "address")}, "kind": "cafe",
                     "lat": 37.5299, "lon": 126.9648}
        self.day = date(2027, 1, 1)
        self.now = datetime(2027, 1, 1, 14, 30, tzinfo=ask.KST)

    def test_identity_and_recency(self):
        self.assertEqual(amenities.facts(self.shop, self.day)["amenities"], ["콘센트", "와이파이"])
        for bad in ({**self.shop, "id": "different"}, {**self.shop, "address": "wrong"}, {**self.shop, "name": "wrong"}):
            self.assertEqual(amenities.facts(bad, self.day), {})
        for day in (date(2026, 12, 31), date(2027, 4, 2)):
            self.assertEqual(amenities.facts(self.shop, day), {})

    def test_actual_warm_records_match(self):
        matched = set()
        for path in (Path(__file__).resolve().parents[1] / "data" / "warm").glob("*.gz"):
            with gzip.open(path, "rt", encoding="utf-8") as stream:
                data = json.load(stream)
            for row in data["rows"]:
                place = dict(zip(data["fields"], row))
                if place["id"] in amenities.registry():
                    self.assertTrue(amenities.facts(place, self.day), place)
                    curated = {**place, "name": quality.tidy_name(quality.tidy_name(place["name"]))}
                    self.assertTrue(amenities.facts(curated, self.day), curated)
                    matched.add(place["id"])
        self.assertEqual(matched, set(amenities.registry()))

    def test_card_has_evidence_only_for_matching_place(self):
        other = {**self.shop, "id": "unverified"}
        reply = fast("카페 추천", shops=[self.shop, other], now=self.now)
        by_id = {p["id"]: p for p in reply["picks"]}
        self.assertIn("콘센트", by_id[self.shop["id"]]["reason"])
        self.assertEqual(by_id[self.shop["id"]]["amenities_source"], self.row["source"])
        self.assertNotIn("amenities", by_id[other["id"]])
        self.assertNotIn("와이파이", by_id[other["id"]]["reason"])

    def test_explicit_question_has_checked_evidence(self):
        before = fast("카페 추천", shops=[self.shop], now=self.now)
        reply = fast("첫 번째 콘센트 있어?", before=before, shops=[self.shop], now=self.now)
        self.assertIn("공식 지점 안내", reply["note"])
        self.assertIn("2027-01-01", reply["note"])


if __name__ == "__main__":
    unittest.main()
