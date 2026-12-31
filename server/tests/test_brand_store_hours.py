"""공식 사이트에 연결하지 않고 지점별 형식과 예외 처리를 검사한다."""
import csv
from datetime import datetime
import io
from contextlib import redirect_stdout, redirect_stderr
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import brand_hours as brands
import sync_store_hours as sync
import hours


TODAY = "2026-12-31"
SHOP = ("id", "메가커피 가상점", "서울특별시 중구 시험로 12", 37.55, 126.97)
SRC = dict(id=SHOP[0], name=SHOP[1], address=SHOP[2], source="https://sisul.or.kr/example",
           marker="시험상가점포명메가커피점포호수A-1호")
PAGE = "<script>영업시간00:00~24:00</script>상가명 시험상가 점포명 메가커피 점포호수 A-1호 " \
       "<div>영업시간</div> 평일 07:00~21:00 주말 08:00~20:00 휴무안내 첫째, 셋째 월요일 업종 카페"


class BrandHours(unittest.TestCase):
    def collect(self, page=PAGE, existing=(), places=(SHOP,)):
        with patch.object(brands, "download_page", return_value=page):
            return brands.collect([SRC], places, existing, TODAY, sync.schedule)

    def test_registered_sources(self):
        entries = brands.registry()
        self.assertTrue(entries)
        for row in entries:
            self.assertIn("https://", row["source"])

    def test_calendar_and_arrival(self):
        rows, _ = self.collect()
        self.assertEqual(len(rows), 1)
        place = dict(hours=rows[0]["hours"], hours_checked=TODAY)
        for day, expected in [(4, False), (11, True), (18, False), (25, True)]:
            self.assertIs(hours.at_place(place, datetime(2027, 1, day, 10), 0)["open"], expected)
        self.assertFalse(hours.at_place(place, datetime(2027, 1, 3, 23, 59), 481)["open"])
        self.assertTrue(hours.at_place(place, datetime(2027, 1, 3, 10), 0)["open"])
        self.assertIsNone(hours.parse("Mo-Su 08:00-19:00; Mo[2] off"))

    def test_weekend_exceptions(self):
        page = PAGE.replace("첫째, 셋째 월요일", "매주 일요일, 명절당일(구정, 추석)")
        self.assertEqual(self.collect(page)[0][0]["hours"], "Mo-Fr 07:00-21:00; Sa 08:00-20:00")
        rule, *_ = brands.starcity("스타벅스STARBUCKS영업시간09:00~23:00월,화,수,목,일09:00~23:30금,토전화번호", "")
        self.assertEqual(sync.schedule(rule), "Mo-Th 09:00-23:00; Fr-Sa 09:00-23:30; Su 09:00-23:00")

    def test_reject_changed_or_ambiguous_source(self):
        existing = [dict(self.collect()[0][0], checked="2026-12-10")]
        for page in ("", PAGE * 2, PAGE.replace("A-1호", "A-2호"), PAGE.replace("첫째", "둘째"),
                     PAGE.replace("07:00~21:00", "00:00~00:00")):
            rows, report = self.collect(page, existing)
            self.assertEqual((rows, report[0]["status"]), (existing, "보류"))
        for change in (dict(last_order="18:00"), dict(source="https://example.org"), dict(checked="2027-01-01")):
            old = [dict(existing[0], **change)]
            self.assertEqual(self.collect(PAGE, old)[0], old)
        self.assertEqual(self.collect(places=[SHOP, (SHOP[0], "다른 지점", *SHOP[2:])])[0], [])

    def test_store_notes(self):
        info = "가상점영업시간정상영업09:00~22:00연장영업:~:연락처123매장소개오픈시간:평일09:00,주말09:30※라스트오더:21:30"
        rule, order, _ = brands.ipark(info, "가상점")
        self.assertEqual(sync.schedule(rule), "Mo-Fr 09:00-22:00; Sa-Su 09:30-22:00")
        self.assertEqual(order, "21:30")
        with self.assertRaises(ValueError):
            brands.ipark(info + "임시휴무", "가상점")
        raw = "가상점매장안내사항매장주소서울시전화번호02-123-1234영업시간월~금:7:00~20:00토,일,공휴일:8:00~19:00매장서비스"
        self.assertEqual(sync.schedule(brands.paul(raw, "가상점")[0]), "Mo-Fr 07:00-20:00; Sa-Su 08:00-19:00")
        with self.assertRaises(ValueError):
            brands.paul(raw.replace("매장주소", "12/31영업시간변경매장주소"), "가상점")

    def test_shared_page_is_scoped_and_downloaded_once(self):
        first = dict(SRC, source="https://sev.severance.healthcare/example", marker="연세암병원지하1층아케이드")
        second = dict(first, id="two", name="매머드커피 시험점", marker="치과대학병원2층로비공간")
        page = ("카페(스타벅스)위치:연세암병원지하1층아케이드영업시간:07:00~21:00(연중무휴)Tel:123 "
                "카페(매머드커피)영업시간:07:30~18:00 07:30~20:00(수요일)08:00~13:00(토요일)"
                "(일요일및공휴일휴무)위치:치과대학병원2층로비공간")
        with patch.object(brands, "download_page", return_value=page) as fetch:
            rows, _ = brands.collect([first, second], [SHOP, ("two", second["name"], *SHOP[2:])], [], TODAY, sync.schedule)
            fetch.assert_called_once()
        self.assertEqual(rows[0]["hours"], "Mo-Su 07:00-21:00")
        self.assertEqual(hours.parse(rows[1]["hours"])[2], [(450, 1200)])
        self.assertFalse(hours.parse(rows[1]["hours"])[6])

    def test_order_formats(self):
        rule, order, _ = brands.hotel(
            "호텔에서직접운영하는카페'투썸플레이스'위치1층l좌석수44석l영업시간7:00~22:00(LastOrder21:00)l문의051-678-1100", "")
        self.assertEqual((sync.schedule(rule), order), ("Mo-Su 07:00-22:00", "21:00"))
        rule, order, _ = brands.onion(
            "testSTOREHOURSMonday-Friday:08:00am-10:00pmWeekends&Holidays:12:00pm-10:00pm(LastOrder:09:30pm)STORETELEPHONE", "test")
        self.assertEqual((sync.schedule(rule), order), ("Mo-Fr 08:00-22:00; Sa-Su 12:00-22:00", "21:30"))

    def test_reviewed_records(self):
        valid = dict(id=SHOP[0], name=SHOP[1], address=SHOP[2], checked="2026-12-29",
                     hours="매일 9:00~22:00", last_order="21:00", source="https://example.org/one")
        def check(records, existing=()):
            return brands.reviewed(records, [SHOP], existing, TODAY, sync.schedule)[0]
        result = check([valid])
        self.assertEqual(result, [dict(valid, hours="Mo-Su 09:00-22:00")])
        self.assertFalse(check([valid, valid]))
        self.assertEqual(check([valid], result), result)
        for change in (dict(id="unknown"), dict(address="다른 주소"), dict(checked="2027-01-01"),
                       dict(checked="2026-08-01"), dict(source="http://a"), dict(last_order="23:00"),
                       dict(hours="월 09:00~19:00")):
            self.assertFalse(check([dict(valid, **change)]))

    def test_partial_outage_and_offline_review(self):
        other = ("other", "이디야커피 가상점", *SHOP[2:])
        with tempfile.TemporaryDirectory() as folder, redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()):
            path = Path(folder)
            table = path / "store_hours.csv"
            sync.write_table(table, [])
            output = path / "preview"
            args = ["sync", "--all-brands", "--output", str(output)]
            with patch.object(sync, "TABLE", table), patch.object(sys, "argv", args), \
                    patch.object(sync, "shops", return_value=[SHOP, other, other]), patch.object(brands, "registry", return_value=[SRC]), \
                    patch.object(sync, "download", side_effect=TimeoutError) as catalog, \
                    patch.object(brands, "download_page", return_value=PAGE) as fetch:
                self.assertEqual(sync.main(), 0)
                with (output / "pending.csv").open(encoding="utf-8") as f:
                    pending = list(csv.DictReader(f))
                self.assertEqual([r["id"] for r in pending], ["other"])
                reviewed = path / "reviewed.csv"
                date = datetime.now(sync.KST).date().isoformat()
                sync.write_table(reviewed, [dict(pending[0], hours="매일 8:00~23:00", checked=date, source="https://example.org/two")])
                args[1:] = ["--reviewed", str(reviewed), "--apply"]
                self.assertEqual(sync.main(), 0)
                self.assertIn("이디야커피", table.read_text(encoding="utf-8"))
                self.assertNotIn("메가커피", table.read_text(encoding="utf-8"))
                catalog.assert_called_once()
                fetch.assert_called_once()
