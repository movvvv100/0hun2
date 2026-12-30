"""추천 결과와 시간 지도의 경계값·재탐색·휴무·통신 검증."""
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import threading
import unittest
import urllib.request
from http.server import ThreadingHTTPServer
from unittest.mock import patch
from test_ask import REQ, SHOPS, AT
import app
import ask
import ranking
import time_map


class TimeMap(unittest.TestCase):
    def setUp(self):
        self.rows = SHOPS + [
            {**SHOPS[0], "id": "closed", "hours": "Mo 08:00-09:00"},
            {**SHOPS[0], "id": "closing", "hours": "Mo 08:00-14:48"},
            {**SHOPS[0], "id": "excluded"},
            {**SHOPS[0], "id": "movie", "kind": "culture", "category": "영화관"},
        ]
        self.conditions = ranking.conditions(exclude_place_ids=["excluded"])
        self.req = {**REQ, "event": "refresh", "text": "", "before": self.conditions}
        for obj, name, value in [(ask, "with_popups", self.rows), (ranking, "sky_of", None),
                                 (time_map.public_places, "is_partial", False)]:
            mock = patch.object(obj, name, return_value=value)
            mock.start()
            self.addCleanup(mock.stop)

    def test_threshold_matches_rank_at_every_minute(self):
        data = time_map.preview(self.req, AT)
        for minutes in range(1, 181):
            ranked = ranking.rank(self.rows, REQ["lat"], REQ["lon"], {**self.conditions, "max_minutes": minutes}, AT)
            want = {p["id"]: p["stay_minutes"] for p in ranked if ranking.can_walk_in(p)}
            got = {p["id"]: min(p["stay_cap"], minutes - p["walk"] - p["back"] - data["buffer"])
                   for p in data["places"] if p["required"] <= minutes}
            self.assertEqual(got, want, minutes)
        ids = {p["id"] for p in data["places"]}
        self.assertTrue({"near", "closing", "movie"} <= ids)
        self.assertFalse(ids & {"excluded", "closed"})

    def test_walk_cap_and_different_return_point(self):
        self.conditions.update(kind="work", max_walk_minutes=5)
        self.assertCountEqual([p["id"] for p in time_map.preview(self.req, AT)["places"]], ["near", "closing"])
        here = {k: SHOPS[1][k] for k in ("lat", "lon", "name")}
        self.assertEqual(time_map.preview({**self.req, "here": here}, AT)["places"], [])
        self.conditions.update(max_walk_minutes=None)
        far = next(p for p in time_map.preview({**self.req, "here": here}, AT)["places"] if p["id"] == "far")
        self.assertLess(far["walk"], far["back"])

    def test_bad_request(self):
        with self.assertRaises(ask.InvalidRequest):
            time_map.preview(REQ, AT)

    @unittest.skipUnless(shutil.which("swift"), "Swift로 앱의 시간 계산 실행")
    def test_app_preview_and_timeline(self):
        source = (Path(__file__).resolve().parents[2] / "TimeVisuals.swift").read_text(encoding="utf-8")
        source += """
let decoder = JSONDecoder()
decoder.keyDecodingStrategy = .convertFromSnakeCase
let map = try decoder.decode(TimeMapData.self, from: FileHandle.standardInput.readDataToEndOfFile())
let closing = map.places.first { $0.id == "closing" }!
precondition(!map.available(closing.required - 1).contains { $0.id == closing.id })
precondition(map.available(closing.required).contains { $0.id == closing.id })
precondition(closing.stay(180, buffer: map.buffer) == closing.stayCap)
let one = Journey(legs: [(4, 15)], back: 4, budget: 30, buffer: map.buffer)!
precondition(one.leave == 19 && one.reserve == 7)
let trip = Journey(legs: [(5, 15), (2, 10)], back: 6, budget: 50, buffer: map.buffer)!
precondition(trip.walk == 7 && trip.stay == 25 && trip.back == 6 && trip.reserve == 12)
precondition(trip.slices.reduce(0) { $0 + $1.minutes } == trip.budget)
precondition(Journey(legs: [(4, 15)], back: 4, budget: 29, buffer: map.buffer) == nil)
precondition(Journey(legs: [], back: 0, budget: 30, buffer: map.buffer) == nil)
"""
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "TimeCheck.swift"
            path.write_text(source, encoding="utf-8")
            result = subprocess.run(["swift", "-module-cache-path", tmp, str(path)],
                                    input=json.dumps(time_map.preview(self.req, AT)), text=True,
                                    capture_output=True, timeout=120)
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_http(self):
        with ThreadingHTTPServer(("127.0.0.1", 0), app.Handler) as server:
            threading.Thread(target=server.serve_forever, daemon=True).start()
            try:
                url = f"http://127.0.0.1:{server.server_port}/v1/time-map"
                with urllib.request.urlopen(url, json.dumps(self.req).encode(), timeout=4) as response:
                    self.assertEqual(json.load(response)["buffer"], ranking.BUFFER)
            finally:
                server.shutdown()
