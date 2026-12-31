"""테스트에서 공식 서버나 실제 시간표에 쓰지 않는다."""
import io
import sqlite3
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import sync_store_hours as sync

RAW = """[{ StoreNo : '92', StoreName : '커피서울 가상역점', StoreAddress : '서울시 중구 시험로 12 3층',
 StoreOpendate : '월-금 07:30~21:00 | 토·일 09:00~20:00', StoreLAT : '37.55', StoreLNG : '126.97',
 StoreShortDesc : '' }]"""
SHOP = ("example", "커피빈 가상역점", "서울특별시 중구 시험로 12", 37.55, 126.97)
DATE = "2026-12-31"


class StoreSync(unittest.TestCase):
    def setUp(self):
        self.catalog = sync.parse_catalog(RAW)

    def test_formats(self):
        self.assertEqual(sync.schedule("월~목 7:30~22:00ㅣ금 07:30-23:00 | 주말 및 공휴일 08:00~22:00"),
                         "Mo-Th 07:30-22:00; Fr 07:30-23:00; Sa-Su 08:00-22:00")
        self.assertEqual(sync.schedule("월-금 07:00-19:00 | 토/일/공휴일 휴점"), "Mo-Fr 07:00-19:00")
        self.assertEqual(sync.schedule("매일 8:00~24:00"), "Mo-Su 08:00-24:00")
        self.assertEqual(sync.schedule("일~목 8:00-20:00 I 금,토 8:00-21:00 I"),
                         "Mo-Th 08:00-20:00; Fr-Sa 08:00-21:00; Su 08:00-20:00")

    def test_incomplete_or_ambiguous(self):
        for raw in ("매일 25:30~26:00", "월~금 08:00~20:00", "매일 9:00~20:00 | 1/2 휴무",
                    "매일 9:00~18:00 | 금 08:00~17:00", "평일 9:00-10:00 | 토,일 10:00-10:00",
                    "매일 08:00~20:00(라스트오더 19:00)", "매일 8:60-22:00", "매일 07:00-24:10"):
            with self.subTest(raw=raw), self.assertRaises(ValueError):
                sync.schedule(raw)
        for raw in ("[]", "<html>service error</html>", RAW[:-1], RAW[:-1] + "," + RAW[1:]):
            with self.assertRaises(ValueError):
                sync.parse_catalog(raw)

    def test_exact_match_and_no_duplicate(self):
        rows, report = sync.reconcile(self.catalog, [SHOP, SHOP], [], DATE)
        self.assertEqual((len(rows), report[0]["status"]), (1, "신규"))
        self.assertEqual(rows[0]["hours"], "Mo-Fr 07:30-21:00; Sa-Su 09:00-20:00")
        for address in ("서울시 중구 시험로 120", "서울시 중구 시험로 12-1", "서울시 중구 시험로 12길 7"):
            self.assertFalse(sync.same_place(SHOP, dict(self.catalog["92"], Address=address)))
        for store in (dict(LAT="37.60"), dict(ShortDesc="주말 휴무"), dict(Name="가상역2호점")):
            self.assertFalse(sync.reconcile({"92": dict(self.catalog["92"], **store)}, [SHOP], [], DATE)[0])
        self.assertFalse(sync.reconcile(self.catalog, [SHOP, ("other", *SHOP[1:])], [], DATE)[0])
        self.assertFalse(sync.reconcile({**self.catalog, "93": self.catalog["92"]}, [SHOP], [], DATE)[0])

    def test_new_changed_missing_and_protected(self):
        rows, _ = sync.reconcile(self.catalog, [SHOP], [], DATE)
        again, report = sync.reconcile(self.catalog, [SHOP], rows, DATE)
        self.assertEqual((rows, report[0]["status"]), (again, "재확인"))
        changed = {"92": dict(self.catalog["92"], Opendate="매일 9:00~18:00")}
        after, report = sync.reconcile(changed, [SHOP], rows, "2027-01-01")
        self.assertEqual((report[0]["status"], after[0]["hours"]), ("변경", "Mo-Su 09:00-18:00"))
        for old in (dict(rows[0], last_order="19:00"), dict(rows[0], source="https://example.org/")):
            self.assertEqual(sync.reconcile(changed, [SHOP], [old], "2027-01-01")[0], [old])
        self.assertEqual(sync.reconcile({}, [SHOP], rows, "2027-01-01")[0], rows)

    def test_national_database(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "shops.sqlite"
            db = sqlite3.connect(path)
            db.execute("CREATE TABLE shops (id, name, address, lat, lon, kind)")
            db.execute("INSERT INTO shops VALUES (?,?,?,?,?,'cafe')", SHOP)
            db.commit()
            db.close()
            with patch.object(sync.public_places, "SHOPS_DB", path):
                self.assertEqual(list(sync.shops(True)), [SHOP])

    def test_preview_failure_and_apply(self):
        with tempfile.TemporaryDirectory() as folder, redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()):
            table = Path(folder) / "store_hours.csv"
            sync.write_table(table, [])
            empty = table.read_bytes()
            with patch.object(sync, "TABLE", table), patch.object(sync, "shops", return_value=[SHOP]), \
                    patch.object(sync, "download", return_value=RAW) as fetch, patch.object(sys, "argv", ["sync"]):
                sys.argv.extend(["--output", str(Path(folder) / "preview")])
                self.assertEqual(sync.main(), 0)
                self.assertTrue((Path(folder) / "preview" / "review.json").is_file())
                self.assertEqual(table.read_bytes(), empty)
                sys.argv.append("--apply")
                self.assertEqual(sync.main(), 0)
                applied = table.read_bytes()
                self.assertNotEqual(applied, empty)
                fetch.side_effect = TimeoutError()
                self.assertEqual(sync.main(), 1)
                self.assertEqual(table.read_bytes(), applied)
