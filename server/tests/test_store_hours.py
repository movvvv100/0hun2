"""공식 안내를 다른 지점에 적용하거나 이전 시간표를 현재 정보처럼 보이지 않게 한다."""
import csv
from datetime import datetime, timedelta
from pathlib import Path
import unittest
from unittest.mock import patch

from test_ask import REQ, fast
import ask
import hours
import ranking
import time_map

DATE = datetime(2027, 1, 5, 14, 0, tzinfo=ask.KST)


class StoreHours(unittest.TestCase):
    def setUp(self):
        self.rows = hours.store_schedules()
        self.onion = self.rows["MA0101202502A0074235"]
        self.place = {k: self.onion[k] for k in ("id", "name", "address")}
        self.place.update(kind="cafe", lat=REQ["lat"], lon=REQ["lon"])
        self.shop = hours.with_schedule(self.place)

    def test_schedule_provenance(self):
        with (Path(hours.__file__).parent / "data" / "store_hours.csv").open(encoding="utf-8") as f:
            records = list(csv.DictReader(f))
        self.assertTrue(self.rows)
        self.assertEqual(len(self.rows), len(records), "중복 매장 ID")
        for row in self.rows.values():
            self.assertTrue(all(row[k].strip() for k in ("name", "address", "id")))
            datetime.fromisoformat(row["checked"])
            self.assertTrue(row["source"].startswith("https://"))
            self.assertIsNotNone(hours.parse(row["hours"]))
            if row["last_order"]:
                cutoff = datetime.strptime(row["last_order"], "%H:%M")
                minute = cutoff.hour * 60 + cutoff.minute
                for spans in hours.parse(row["hours"]).values():
                    if spans:
                        self.assertTrue(any(start < minute <= end for start, end in spans))
        self.assertEqual(self.shop["hours_checked"], self.onion["checked"])
        self.assertEqual(self.shop["hours_source"], self.onion["source"])
        compact = {**self.place, "name": self.place["name"].replace(" ", "")}
        self.assertEqual(hours.with_schedule(compact)["hours"], self.shop["hours"])
        for key in ("name", "address", "id"):
            self.assertNotIn("hours", hours.with_schedule({**self.place, key: "다른 지점"}))
        self.assertEqual(hours.with_schedule({**self.place, "hours": "24/7"})["hours"], "24/7")

    def test_until_when_is_answered_with_hours(self):
        """앱 입력칸의 예시 문장이다. 이미 닫아서 추천에서 빠진 곳도 시간표는 알려 준다."""
        say = lambda place, at: ask._hours_line(place["name"], place, None, at)
        self.assertIn("08:00-22:00이에요. 주문은 21:30까지예요.", say(self.place, DATE))
        self.assertNotIn("닫혀", say(self.place, DATE))
        self.assertIn("지금은 닫혀 있어요", say(self.place, DATE.replace(hour=23)))
        self.assertIn("오늘 휴무예요", say({"name": "가게", "hours": "Mo 09:00-18:00"}, DATE))
        self.assertIsNone(say({"name": "가게"}, DATE))
        self.assertIsNone(ask._hours_line("가게", None, None, DATE))

    def test_closing_questions(self):
        import rules
        shown = [{"id": "a", "name": "첫 가게"}, {"id": "b", "name": "둘째 가게"}]
        for text, want in (("주문 마감 몇 시야?", 0), ("라스트오더 언제야?", 0), ("두 번째 마감 몇 시야?", 1)):
            self.assertEqual(rules.question(text, shown), ("hours", want), text)
        self.assertIsNone(rules.question("과제 마감이 5시야 작업할 곳", shown))

    def test_popup_hours(self):
        """기간이 있는 팝업도 '몇 시에 닫아?'에는 시간으로, '언제까지 해?'에는 기간으로 답한다."""
        import check_demo as demo
        send = lambda text, before=None: ask.ask(demo.request(text, demo.HONGDAE, before, "fast"), now=DATE, sky_of=lambda *a: None)
        r = send("홍대에서 데이트할래")
        popup = next(i for i, p in enumerate(r["picks"]) if p["until"] and p["hours_today"])
        nth = ("첫", "두", "세")[popup]
        self.assertIn(r["picks"][popup]["hours_today"], send(f"{nth} 번째 몇 시에 닫아?", r)["note"])
        self.assertIn(r["picks"][popup]["until"], send(f"{nth} 번째 언제까지 해?", r)["note"])

    def test_validity_and_holiday(self):
        checked = datetime.fromisoformat(self.shop["hours_checked"]).replace(hour=14)
        for days in (-1, 90):
            self.assertIsNone(hours.at_place(self.shop, checked + timedelta(days=days), 0))
        self.assertIsNone(hours.at_place(self.shop, DATE.replace(day=1), 1))
        for day in range(6, 10):
            self.assertIsNone(hours.at_place(self.shop, DATE.replace(month=2, day=day), 0))
        self.assertTrue(hours.at_place(self.shop, DATE.replace(month=2, day=10), 0)["open"])
        self.assertTrue(hours.at_place(self.shop, DATE, 1)["open"])
        self.assertFalse(hours.at_place(self.shop, DATE.replace(day=9, hour=9), 1)["open"])
        self.assertTrue(hours.at_place(self.shop, DATE.replace(hour=9), 1)["open"])

    def test_same_building_and_weekend(self):
        shop = hours.with_schedule({**self.place, "id": "MA0106202201A2364654",
                                    "address": "서울특별시 용산구 한강대로23길 55",
                                    "name": "스타벅스 용산아이파크몰"})
        self.assertEqual(hours.at_place(shop, DATE, 0)["today"], "08:30-22:00")
        other = {"name": "스타벅스 용산아이파크몰1F", "id": "MA0106202411A2476484", "address": shop["address"]}
        self.assertNotIn("hours", hours.with_schedule(other))
        weekday = self.rows["MA0106202201A0153234"]
        self.assertFalse(hours.at_place(weekday, DATE.replace(day=9), 0)["open"])
        midnight = self.rows["MA0106202201A0153100"]
        self.assertEqual(hours.at_place(midnight, DATE.replace(hour=23, minute=59), 0)["until"], 1)
        self.assertFalse(hours.at_place(midnight, DATE.replace(hour=23, minute=59), 1)["open"])

    def test_pick_shows_only_valid_schedule(self):
        def pick(at):
            return fast("30분 작업할 카페", shops=[self.place], now=at)["picks"][0]
        current = pick(DATE)
        self.assertEqual(current["last_order"], "21:30")
        self.assertEqual(current["hours_source"], self.onion["source"])
        expired = pick(DATE + timedelta(days=90))
        self.assertIsNone(expired["open"])
        self.assertIsNone(expired["hours_today"])
        self.assertNotIn("last_order", expired)
        self.assertNotIn("hours_source", expired)

    def test_last_order_and_simulation(self):
        # 21시 28분에 출발해 1분 걸으면 주문 가능. 1분 더 미루면 주문 마감이다.
        now = DATE.replace(hour=21, minute=28)
        req = {**REQ, "event": "refresh", "text": "", "before": ranking.conditions(kind="work"),
               "fixed_minutes": 60, "minimum_stay": 15, "simulation": True}
        with patch.object(ask, "with_popups", return_value=[self.place]), patch.object(ranking, "sky_of", return_value=None):
            frames = time_map.preview(req, now)["frames"]
        self.assertEqual([f["count"] for f in frames[:2]], [1, 0])
        p = frames[0]["places"][0]
        self.assertEqual(p["order_closes_in"], 2)
        self.assertEqual(p["closes_in"], 32)
        self.assertEqual(p["stay_cap"], 31)
        self.assertEqual(p["hours_source"], self.onion["source"])
