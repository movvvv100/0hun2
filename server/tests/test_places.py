import io
import json
import os
import sys
import threading
import unittest
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer
from pathlib import Path
from unittest import mock
from urllib.parse import parse_qs, urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import app
import public_places as pp

KEY = "abc+def/ghi==secret-secret"


def item(i, code="I21201", name="카페", **k):
    return {"bizesId": f"M{i}", "bizesNm": f"{name}{i}", "brchNm": "", "indsSclsCd": code, "indsSclsNm": k.pop("sname", ""),
            "lat": 37.5, "lon": 127.0, "rdnmAdr": "주소", **k}


def reply(items, total=None, code="00"):
    return json.dumps({"header": {"resultCode": code, "resultMsg": "x"}, "body": {"items": items, "totalCount": total or len(items)}}).encode()


class PlacesTest(unittest.TestCase):
    def setUp(self):
        pp._cache.clear()
        p = mock.patch.dict(os.environ, {pp.KEY_NAME: KEY})
        p.start()
        self.addCleanup(p.stop)

    def test_both_key_forms_send_the_same_value(self):
        sent = []
        for form in (KEY, urllib.parse.quote(KEY, safe="")):
            with mock.patch.dict(os.environ, {pp.KEY_NAME: form}):
                pp._cache.clear()
                pp.search(37.5, 127, 1000, "meal", lambda u: sent.append(parse_qs(urlsplit(u).query)) or reply([]))
        self.assertEqual([q["serviceKey"] for q in sent], [[KEY], [KEY]])
        self.assertEqual((sent[0]["cx"], sent[0]["cy"]), (["127.000000"], ["37.500000"]))

    def test_pages_kinds_and_cache(self):
        calls = []

        def opener(url):
            q = parse_qs(urlsplit(url).query)
            calls.append(q)
            if q.get("indsMclsCd") == ["R102"]:
                return reply([item(9001, "R10202", "스터디"), item(9002, "R10299", "X", sname="기타"), item(9003, "R10201", "시립", sname="도서관")])
            page = int(q["pageNo"][0])
            return reply([item(i) for i in range((page - 1) * 1000, min(page * 1000, 1500))], 1500)
        places, truncated = pp.search(37.5, 127, 1000, "work", opener)
        self.assertEqual((len(places), truncated, len(calls)), (1502, False, 3))
        self.assertEqual({p["kind"] for p in places}, {"cafe", "study", "library"})
        pp.search(37.50001, 127, 1000, "work", opener)
        self.assertEqual(len(calls), 3)

    def test_bars_and_canteens_are_left_out(self):
        got = [pp.kind_of(item(1, c)) for c in ("I21104", "I20701", "I20702", "I20101", "I21001", "I21006")]
        self.assertEqual(got, [None, None, "restaurant", "restaurant", "bakery", "restaurant"])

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
                pp.search(37.5, 127, 1000, "meal", opener)
            self.assertEqual(e.exception.code, code)
            self.assertNotIn("secret", str(e.exception))
        self.assertEqual(pp.search(37.5, 127, 1000, "meal", lambda u: reply([], code="03")), ([], False))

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
            self.assertEqual(get("/v1/places?lat=35&lon=129"), (503, {"message_code": "NO_KEY"}))


if __name__ == "__main__":
    unittest.main()
