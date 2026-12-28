import datetime
import json
import re
import sys
import threading
import unittest
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))

import agent
import app
import public_places as pp
import rules
import spots

NOW = datetime.datetime(2026, 12, 28, 16, 40)


def read(text, **base):
    c, understood = rules.apply(text, {**agent.default_conditions(), **base}, NOW)
    return {k: v for k, v in c.items() if v and k not in ("radius_m", "pace", "buffer_min")} if understood else None


class RulesTest(unittest.TestCase):
    def test_sentences(self):
        for text, want in (
                ("기차 전까지 1~2시간 정도 조용히 작업할 공간", {"kind": "work", "min_minutes": 60, "max_minutes": 120, "quiet": True}),
                ("30분밖에 없는데 배고파", {"kind": "meal", "max_minutes": 30}),
                ("5시 40분 기차인데 그 전에 커피 한잔", {"kind": "coffee", "max_minutes": 60}),
                ("만오천원 안에서 점심", {"kind": "meal", "budget_krw": 15000}),
                ("커피만 원해", {"kind": "coffee"}),
                ("카페 말고 조용히 공부할 데", {"kind": "work", "quiet": True, "excludes_cafe": True}),
                ("쌀국수 먹자", {"kind": "meal", "keywords": ["쌀국수", "베트남"]}),
                ("걸어서 5분 거리 미술관", {"kind": "see", "keywords": ["미술관", "갤러리"]}),
                ("한 시간 반 쉬고 싶어", {"kind": "coffee", "max_minutes": 90}),
                ("두 시간 안에 회 먹고 싶어", {"kind": "meal", "max_minutes": 120, "keywords": ["횟집", "회/초밥", "수산"]}),
                ("회의할 곳", {"kind": "work"}), ("회사 근처 밥집", {"kind": "meal"}),
                ("전시 구경", {"kind": "see", "keywords": ["미술관", "갤러리", "박물관", "문화공간", "전시"]}),
                ("잠깐 산책", {"kind": "see", "keywords": ["공원", "정원", "전망"]}),
                ("음 글쎄", None)):
            self.assertEqual(read(text), want and {"kind": "any", **want}, text)

    def test_everyday_sentences(self):
        """상황 문장 110개. 앞의 40개는 규칙을 만들 때 썼고, 뒤의 70개는 만든 뒤에 처음 써 본 문장이다(처음에는 56개를 맞혔다)."""
        now = datetime.datetime(2026, 12, 29, 15, 0, tzinfo=agent.KST)
        for case in json.loads((ROOT / "tests" / "sentences.json").read_text(encoding="utf-8")):
            c, _ = rules.understand(case["text"], {**agent.default_conditions(), **case["base"]}, now)
            for name, want in case["want"].items():
                if name in ("has", "hasnt"):
                    self.assertEqual(any(want in k for k in c["keywords"]), name == "has", case["text"])
                else:
                    self.assertIn(c[name], want if isinstance(want, list) else [want], (case["text"], name))

    def test_course_and_rejected(self):
        self.assertEqual(rules.course_kinds("밥 먹고 카페까지 갈래"), ("meal", "coffee"))
        self.assertIsNone(rules.course_kinds("밥은 먹었고 커피나 한잔"))
        shown = [{"id": "a", "name": "스타벅스 성수"}, {"id": "b", "name": "도토리"}]
        for text, want in (("스타벅스 닫혔어", ["a"]), ("두 번째 자리 없대", ["b"]), ("거기 문 닫았어", ["a"]), ("다 닫았네", ["a", "b"]), ("40분 남았어", [])):
            self.assertEqual(rules.rejected(text, shown), want, text)

    def test_closed_place_is_not_a_search_word(self):
        shown = [{"id": "a", "name": "리얼스터디카페용산역점"}, {"id": "b", "name": "국밥명가"}, {"id": "c", "name": "스타벅스 용산역점"}]
        base = {**agent.default_conditions(), "kind": "work", "max_minutes": 120}
        for text, gone, minutes, words in (("리얼스터디카페 닫혔고 40분밖에 없어", ["a"], 40, []), ("스타벅스는 자리 없어", ["c"], 120, []),
                                           ("국밥명가 줄이 너무 길어", ["b"], 120, []), ("카페 자리 없어", ["a"], 120, [])):
            c, understood = rules.read(text, base, shown)
            self.assertEqual((c["exclude_place_ids"], c["max_minutes"], c["keywords"], understood), (gone, minutes, words, True), text)
        self.assertEqual(rules.read("리얼스터디카페 닫혔고 40분밖에 없어", base, shown)[0]["kind"], "work")

    def test_only_what_changed(self):
        self.assertEqual(read("40분으로 줄었어", kind="work", max_minutes=120, quiet=True), {"kind": "work", "max_minutes": 40, "quiet": True})
        self.assertEqual(read("그냥 카페", kind="meal", keywords=["라멘"]), {"kind": "coffee"})

    def test_same_rules_as_the_app(self):
        swift = ROOT.parent / "IntentParser.swift"
        if not swift.is_file():
            self.skipTest("앱 코드가 없는 곳에서는 비교하지 않는다")
        text = swift.read_text(encoding="utf-8")
        for name, pattern in re.findall(r'static let (\w+)Pattern = #"(.*?)"#', text):
            self.assertEqual(getattr(rules, re.sub("([A-Z])", r"_\1", name).upper()), pattern, name)
        menus = [(a, re.findall('"([^"]+)"', b)) for a, b in re.findall(r'\("((?:[^"\\]|\\.)+)", \[([^\]]*)\]\)', text)]
        self.assertEqual([(a.replace("\\\\", "\\"), b) for a, b in menus], [(a, list(b)) for a, b in rules.MENUS])


class WebTest(unittest.TestCase):
    def setUp(self):
        server = ThreadingHTTPServer(("127.0.0.1", 0), app.Handler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        self.base = f"http://127.0.0.1:{server.server_port}"
        for p in (mock.patch("builtins.print"), mock.patch.object(app.PLACES_LIMIT, "allow", lambda c: True)):
            p.start()
            self.addCleanup(p.stop)

    def get(self, path, body=None):
        try:
            with urllib.request.urlopen(self.base + path, json.dumps(body).encode() if body else None) as r:
                return r.status, r.headers, r.read()
        except urllib.error.HTTPError as e:
            return e.code, e.headers, e.read()

    def test_only_listed_files_are_served(self):
        for path in ("/", "/app.js", "/style.css", "/icon.png"):
            status, headers, body = self.get(path)
            self.assertEqual((status, bool(body)), (200, True), path)
            self.assertIn("default-src 'self'", headers["Content-Security-Policy"])
        for path in ("/.env", "/../.env", "/web/../.env", "/app.py", "/%2e%2e/.env", "/data/osm_korea.csv"):
            self.assertEqual(self.get(path)[0], 404, path)

    def test_connection_is_reused_and_compressed(self):
        import gzip
        import http.client
        c = http.client.HTTPConnection(self.base[7:])
        for _ in range(2):
            c.request("GET", "/app.js", headers={"Accept-Encoding": "gzip"})
            r = c.getresponse()
            body = r.read()
            self.assertEqual((r.version, r.headers["Content-Encoding"]), (11, "gzip"))
            self.assertIn("LOCALMATE", gzip.decompress(body).decode())
        c.request("POST", "/nope", b"x" * 50)
        self.assertEqual(c.getresponse().headers["Connection"], None)

    def test_spots(self):
        names = [(s["name"], s["region"]) for s in json.loads(self.get("/v1/spots?q=%EC%84%B1%EC%88%98")[2])["spots"]]
        self.assertEqual(names[0], ("성수역", "서울특별시"))
        self.assertEqual(spots.find("부산 서면")[0]["name"], "서면역")
        self.assertEqual((spots.find(""), spots.find("ㅁㅁㅁ")), ([], []))

    def test_find_spreads_over_rings(self):
        shops = [{"id": f"{d}-{i}", "name": f"카페{i}", "kind": "cafe", "category": "카페", "hours": None, "lat": 37.5 + (d + i) / 111_000, "lon": 127.0, "address": ""}
                 for d in (50, 300, 700) for i in range(20)]
        ask = {"text": "커피 마실 곳", "lat": 37.5, "lon": 127.0}
        with mock.patch.object(pp, "search", lambda *a: shops):
            got = json.loads(self.get("/v1/find", ask)[2])
        self.assertEqual((got["conditions"]["kind"], got["total"], len(got["places"]), got["message_code"]), ("coffee", 60, 36, None))
        with mock.patch.object(pp, "search", side_effect=pp.PlacesError("STILL_LOADING", "x")):
            status, _, body = self.get("/v1/find", ask)
        self.assertEqual((status, json.loads(body)["message_code"]), (200, "STILL_LOADING"))
        self.assertEqual(self.get("/v1/find", {**ask, "lat": 1})[0], 422)


if __name__ == "__main__":
    unittest.main()
