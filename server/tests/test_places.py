import csv
import datetime
import io
import json
import os
import sys
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
import zipfile
from http.server import ThreadingHTTPServer
from pathlib import Path
from unittest import mock
from urllib.parse import parse_qs, urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import app
import build_osm
import build_shops
import hours
import public_places as pp
import ranking

ranking.sky_of = lambda *a: None        # 시험할 때는 날씨를 묻지 않는다

KEY = "abc+def/ghi==secret-secret"
LAT, LON = 37.5, 127.0


def item(i, code="I21201", name="카페", **k):
    return {"bizesId": f"M{i}", "bizesNm": f"{name}{i}", "brchNm": "", "indsSclsCd": code, "indsSclsNm": k.pop("sname", ""),
            "lat": LAT, "lon": LON, "rdnmAdr": "주소", **k}


def reply(items, total=None, code="00"):
    return json.dumps({"header": {"resultCode": code, "resultMsg": "x"}, "body": {"items": items, "totalCount": total or len(items)}}).encode()


def only_food(items):
    """음식점 질문에만 답하는 가짜 서버"""
    return lambda url: reply(items if "indsLclsCd" in url else [])


class PlacesTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        for job in list(pp._loading.values()):      # 앞 시험이 뒤에서 하던 일이 이 시험에 섞이지 않게 기다린다
            job.exception(timeout=10)
        pp._loading.clear()
        pp._cells.clear()
        pp._merged.clear()
        for p in (mock.patch.dict(os.environ, {pp.KEY_NAME: KEY}), mock.patch.object(pp, "CELL_DIR", self.folder / "cells"),
                  mock.patch.object(pp, "WARM_DIR", self.folder / "warm"),
                  mock.patch.object(pp, "SHOPS_DB", self.folder / "shops.sqlite"), mock.patch.object(pp, "_osm", ([], [])),
                  mock.patch.object(pp.time, "sleep", lambda s: None)):
            p.start()
            self.addCleanup(p.stop)

    def test_both_key_forms_send_the_same_value_and_only_the_grid(self):
        sent = []
        for form in (KEY, urllib.parse.quote(KEY, safe="")):
            with mock.patch.dict(os.environ, {pp.KEY_NAME: form}):
                pp._cells.clear()
                pp._merged.clear()
                pp.search(37.50123, 127.00087, 1000, "meal", lambda u: sent.append(parse_qs(urlsplit(u).query)) or reply([]))
        self.assertEqual({q["serviceKey"][0] for q in sent}, {KEY})
        self.assertEqual({(q["cx"][0], q["cy"][0]) for q in sent}, {("127.000000", "37.500000")})      # 정확한 위치는 보내지 않는다

    def test_pages_kinds_and_saved_cells(self):
        calls = []

        def opener(url):
            q = parse_qs(urlsplit(url).query)
            calls.append(q)
            if q.get("indsMclsCd") == ["R102"]:
                return reply([item(9001, "R10202", "스터디"), item(9002, "R10299", "X", sname="기타"), item(9003, "R10201", "시립", sname="도서관")])
            if "indsSclsCd" in q:
                return reply([item(9004, "G21301", "책방")])
            page = int(q["pageNo"][0])
            return reply([item(i) for i in range((page - 1) * pp.PAGE_SIZE, min(page * pp.PAGE_SIZE, 1500))], 1500)
        self.assertEqual(len(pp.search(LAT, LON, 1000, "work", opener)), 1502)
        self.assertEqual({p["kind"] for p in pp.search(LAT, LON, 1000, "see", opener)}, {"library", "book"})
        self.assertEqual(len(calls), 7)
        pp._cells.clear()       # 서버를 껐다 켜도 저장한 파일로 답한다
        self.assertEqual(len(pp.search(LAT + 0.001, LON, 1000, "work", opener)), 1502)
        self.assertEqual(len(calls), 7)

    def test_radius_is_exact(self):
        far = item(2, lat=LAT + 1200 / 111_000)
        self.assertEqual([p["id"] for p in pp.search(LAT, LON, 1000, "coffee", only_food([item(1), far]))], ["M1"])

    def test_old_cell_answers_even_when_provider_is_down(self):
        pp.search(LAT, LON, 1000, "coffee", only_food([item(1)]), now=lambda: 0)

        def down(url):
            raise urllib.error.URLError("x")
        got = pp.search(LAT, LON, 1000, "coffee", down, now=lambda: 90 * 86400)
        self.assertEqual(len(got), 1)

    def test_one_failure_is_retried(self):
        seen = set()

        def flaky(url):
            if url not in seen:
                seen.add(url)
                raise urllib.error.URLError("x")
            return only_food([item(1)])(url)
        self.assertEqual(len(pp.search(LAT, LON, 1000, "coffee", flaky)), 1)

    def test_slow_provider_keeps_loading_behind(self):
        gate = threading.Event()

        def slow(url):
            gate.wait(5)
            return only_food([item(1)])(url)
        with self.assertRaises(pp.PlacesError) as e:
            pp.search(LAT, LON, 1000, "coffee", slow, wait=0.05)
        self.assertEqual(e.exception.code, "STILL_LOADING")
        gate.set()
        self.assertEqual(len(pp.search(LAT, LON, 1000, "coffee", slow, wait=5)), 1)

    def test_near_places_come_first_in_a_new_area(self):
        """전체를 받는 요청이 늦어도, 가까운 곳만 물은 답이 오면 그것부터 준다. 전체가 오면 그다음부터 쓴다."""
        gate, shops, near = threading.Event(), only_food([item(1)]), []
        def opener(url):
            if f"radius={pp.NEAR_RADIUS}&" not in url:
                gate.wait(5)
            else:
                near.append(parse_qs(urlsplit(url).query))
            return shops(url)
        with mock.patch.object(pp, "GRACE_S", 0.05), mock.patch.object(pp, "NEAR_AFTER_S", 0.05):
            t0 = time.monotonic()
            self.assertEqual(len(pp.search(LAT, LON, 1000, "coffee", opener, wait=4)), 1)
            self.assertLess(time.monotonic() - t0, 2)
        self.assertEqual({(q["cx"][0], q["cy"][0]) for q in near}, {(f"{LON:.6f}", f"{LAT:.6f}")})
        self.assertNotIn(pp.cell_of(LAT, LON), pp._cells)       # 일부만 받은 것은 저장하지 않는다
        gate.set()
        self.assertEqual(len(pp.search(LAT, LON, 1000, "coffee", opener, wait=4)), 1)
        self.assertIn(pp.cell_of(LAT, LON), pp._cells)

    def test_wrong_categories_are_corrected_by_name(self):
        import quality
        for name, was, want in (("쉐이크쉑잠실", "피자", "버거"), ("KFC 건대입구역점", "피자", "치킨"), ("피자와치킨", "피자", "피자"), ("봉산묵집", "백반/한정식", "백반/한정식")):
            self.assertEqual(quality.true_category(name, was), want, name)

    def test_non_sights_are_left_out(self):
        import quality
        for name, kind, category in (("농구장", "park", "공원"), ("멸치어묵생국수", "culture", "전망"), ("와이에듀", "book", "서점")):
            self.assertEqual(quality.fits({"name": name, "kind": kind, "category": category})["see"], 0, name)

    def test_bars_and_canteens_are_left_out(self):
        got = [pp.kind_of(c, "") for c in ("I21104", "I20701", "I20702", "I20101", "I21001", "I21006")]
        self.assertEqual(got, [None, None, "restaurant", "restaurant", "bakery", "restaurant"])

    def test_company_words_are_removed_from_names(self):
        self.assertEqual(pp.shop("1", "(주)모퉁이  커피", "역점", "I21201", "카페", LAT, LON, "")["name"], "모퉁이 커피 역점")
        self.assertIsNone(pp.shop("1", "업소명없음", "", "I21201", "카페", LAT, LON, ""))
        self.assertIsNone(pp.shop("1", "주식회사", "", "I21201", "카페", LAT, LON, ""))

    def test_errors_are_named_and_never_show_the_key(self):
        def http(code, reason, body):
            def f(url):
                raise urllib.error.HTTPError(url, code, reason, {}, io.BytesIO(body))
            return f

        def down(url):
            raise urllib.error.URLError(f"fail {url}")
        for opener, code in ((lambda u: b"<r><returnAuthMsg>SERVICE_KEY_IS_NOT_REGISTERED_ERROR</returnAuthMsg></r>", "KEY_REJECTED"),
                             (http(401, "Unauthorized", b"Unauthorized"), "KEY_REJECTED"), (http(500, "Err", b"x"), "PROVIDER_ERROR"),
                             (lambda u: b"LIMITED_NUMBER_OF_SERVICE_REQUESTS_EXCEEDS_ERROR", "QUOTA_EXCEEDED"),
                             (down, "PROVIDER_ERROR"), (lambda u: b"", "PROVIDER_ERROR")):
            with self.subTest(code), self.assertRaises(pp.PlacesError) as e:
                pp.search(LAT, LON, 1000, "meal", opener)
            self.assertEqual(e.exception.code, code)
            self.assertNotIn("secret", str(e.exception))
        self.assertEqual(pp.search(LAT, LON, 1000, "meal", lambda u: reply([], code="03")), [])

    def test_osm_adds_places_and_hours(self):
        rows = [{"id": "n1", "name": "카페1", "kind": "hours", "category": "", "lat": LAT, "lon": LON, "hours": "Mo-Su 09:00-18:00"},
                {"id": "n2", "name": "성수미술관", "kind": "culture", "category": "갤러리", "lat": LAT + 0.001, "lon": LON, "hours": ""}]
        with mock.patch.object(pp, "_osm", ([r["lat"] for r in rows], rows)):
            got = pp.search(LAT, LON, 1000, "any", only_food([item(1), item(2)]))
        self.assertEqual({p["name"]: p["hours"] for p in got}, {"카페1": "Mo-Su 09:00-18:00", "카페2": None, "성수미술관": None})

    def test_sightseeing_works_without_the_provider(self):
        rows = [{"id": "n2", "name": "성수미술관", "kind": "culture", "category": "갤러리", "lat": LAT, "lon": LON, "hours": ""}]

        def down(url):
            raise urllib.error.URLError("x")
        with mock.patch.object(pp, "_osm", ([LAT], rows)):
            self.assertEqual([p["id"] for p in pp.search(LAT, LON, 1000, "see", down)], ["osm-n2"])
            self.assertRaises(pp.PlacesError, pp.search, LAT, LON, 1000, "any", down)

    def test_merge_runs_once_until_the_source_changes(self):
        with mock.patch.object(pp, "_with_osm", side_effect=lambda places, *a: [{**p, "hours": None} for p in places]) as merge:
            for _ in range(3):
                self.assertEqual(len(pp.search(LAT, LON, 1000, "coffee", only_food([item(1)]))), 1)
            self.assertEqual(merge.call_count, 1)
            pp._cells[pp.cell_of(LAT, LON)] = (time.time(), [])
            self.assertEqual(pp.search(LAT, LON, 1000, "coffee"), [])

    def test_trim_keeps_rare_menu(self):
        near = [{"id": str(i), "kind": "restaurant", "category": "백반/한정식", "lat": LAT, "lon": LON} for i in range(100)]
        far = {"id": "far", "kind": "restaurant", "category": "국밥", "lat": LAT + 0.005, "lon": LON}
        got = pp.trim(near + [far], LAT, LON)
        self.assertIn(far, got)
        self.assertEqual(len(got), 81)

    def test_trim_keeps_every_kind(self):
        many = [{"id": f"{k}{i}", "kind": k, "lat": LAT + i / 111_000, "lon": LON} for k in ("cafe", "park") for i in range(100, 0, -1)]
        got = pp.trim(many, LAT, LON, 5)
        self.assertEqual([p["id"] for p in got], [f"{k}{i}" for k in ("cafe", "park") for i in range(1, 6)])

    def test_national_file(self):
        def csv_text(cities):
            f = io.StringIO()
            w = csv.writer(f)
            w.writerow([*build_shops.COLUMNS, "시도코드"])
            for c in cities:
                w.writerow([f"MA{c}", f"가게{c}", "역점", "I21201", "카페", LAT, LON, "주소", c])
            return f.getvalue()
        for cities, encoding, ok in ((range(11, 28), "utf-8-sig", True), (range(11, 28), "cp949", True), (range(11, 13), "utf-8", False)):
            path = self.folder / "a.zip"
            with zipfile.ZipFile(path, "w") as z:
                z.writestr("상가_서울.csv", csv_text(cities).encode(encoding))
                z.writestr("설명.txt", "x")
            with mock.patch.object(sys, "argv", ["x", str(path)]), mock.patch("builtins.print"):
                if ok:
                    build_shops.main()
                else:
                    pp.SHOPS_DB.unlink()
                    self.assertRaises(SystemExit, build_shops.main)
                    self.assertFalse(pp.has_national_file())
                    continue

            def never(url):
                raise AssertionError("파일이 있으면 API를 부르지 않는다")
            pp._merged.clear()
            got = pp.search(LAT, LON, 1000, "coffee", never)
            self.assertEqual((len(got), got[0]["name"]), (17, "가게11 역점"))

    def test_http(self):
        server = ThreadingHTTPServer(("127.0.0.1", 0), app.Handler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        base = f"http://127.0.0.1:{server.server_port}"

        def get(path):
            try:
                with urllib.request.urlopen(base + path) as r:
                    return r.status, json.load(r)
            except urllib.error.HTTPError as e:
                return e.code, json.load(e)
        with mock.patch.object(pp, "_page", lambda *a: ([item(1)], 1)), mock.patch("builtins.print"):
            status, body = get("/v1/places?lat=37.5&lon=127&kind=work")
            self.assertEqual((status, body["places"][0]["name"]), (200, "카페1"))
            for bad in ("lat=1&lon=127", "lat=x&lon=1", "lat=37&lon=127&kind=zz", "lat=37&lon=127&radius=5000", "lat=nan&lon=127"):
                self.assertEqual(get("/v1/places?" + bad)[0], 422, bad)
        with mock.patch.object(pp, "load_key", lambda: ""), mock.patch("builtins.print"):
            self.assertEqual(get("/v1/places?lat=35&lon=129"), (503, {"message_code": "NO_KEY", "weather": None, "places": []}))


class HoursTest(unittest.TestCase):
    MONDAY = datetime.datetime(2026, 12, 28, 14, 0)

    def test_states(self):
        for text, is_open, until in (("Mo-Fr 08:00-22:00; Sa-Su 10:00-22:00", True, 480), ("24/7", True, None), ("Tu-Su 13:00-23:00", False, None),
                                     ("Su-Sa 10:00-03:00", True, 780), ("Mo-Fr 11:30-15:00,17:00-21:30", True, 60), ("09:00~18:00", True, 240),
                                     ("Mo off; Tu-Su 09:00-18:00", False, None), ("PH off; Mo 09:00-14:01", True, 1)):
            got = hours.state(text, self.MONDAY)
            self.assertEqual((got["open"], got["until"]), (is_open, until), text)

    def test_after_midnight_belongs_to_yesterday(self):
        self.assertEqual(hours.state("Sa 18:00-02:00", datetime.datetime(2026, 12, 27, 1, 0))["until"], 60)

    def test_unknown_stays_unknown(self):
        for text in (None, "", "Korean", "Mo-Fr 09:00-18:00, Sa 09:00-12:00", "sunrise-sunset", "월~금 09:00-18:00", "Mo 9-18", "Mo off"):
            self.assertIsNone(hours.state(text, self.MONDAY), text)
        self.assertIsNone(hours.state("24/7", datetime.datetime(2027, 1, 1, 9, 0)))     # 공휴일은 모른다

    def test_osm_rows(self):
        def e(i, **t):
            return {"type": "node", "id": i, "lat": 37.5, "lon": 127, "tags": t}
        got = list(build_osm.rows([e(1, name="뚝섬미술관", tourism="gallery"), e(2, name="햇님놀이터", leisure="park"), e(3, name="가게", amenity="cafe", opening_hours="Korean"),
                                   e(4, name="Cafe", **{"name:ko": "카페"}, amenity="cafe", opening_hours="24/7")]))
        self.assertEqual([(r[1], r[2], r[6]) for r in got], [("뚝섬미술관", "culture", ""), ("카페", "hours", "24/7")])


if __name__ == "__main__":
    unittest.main()
