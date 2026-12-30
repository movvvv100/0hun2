"""같은 문장을 한국 시각 오후 2시에 앱과 서버 양쪽에서 확인한다."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "server"))
from test_ask import AT, REQ, SHOPS, fast, find, pick, play
import ask
import course
import ranking

NOW = AT.replace(hour=14, minute=0)
# (사용자 문장, 복귀까지 남은 시간, 편도 도보 한도)
CASES = [
    ("15시 10분 KTX 타야 해. 10분 전에는 역으로 돌아올래.", 60, None),
    ("14:45 기차라 그 전에 카페 가고 싶어", 45, None),
    ("짐이 무거워서 편도 5분 넘게 못 걸어. 카페 가고 싶어", None, 5),
    ("14:45 기차인데 편도 5분 이내 카페", 45, 5),
    ("오후 3시 반 기차, 15분 전까지 도착하고 싶어", 75, None),
    ("15:10 출발, 10분 여유 두고 편도 5분 이내", 60, 5),
    ("기차 전까지 1시간 반 남았어. 작업할 곳 알려줘", 90, None),
    ("도보 5분 이내에 1시간 작업할 곳", 60, 5),
    ("3시 10분 기차 전까지 작업할 곳", 70, None),
    ("5분 거리 안에서 밥 먹을 데", None, 5),
    ("카페에 40분 있을래", 40, None),
    ("14:06 기차", 6, None),
    ("14：45 기차", 45, None),
    ("14:70 기차", None, None),
]


class TimeConstraints(unittest.TestCase):
    def test_server(self):
        for text, total, walk in CASES:
            with self.subTest(text=text):
                c = fast(text, now=NOW)["intent"]
                self.assertEqual((c["max_minutes"], c["max_walk_minutes"]), (total, walk))

    @unittest.skipUnless(shutil.which("swift"), "Swift가 설치된 환경에서 앱 파서 실행")
    def test_swift(self):
        # SwiftUI나 시뮬레이터가 없어도 Foundation만으로 검사할 수 있다.
        source = (ROOT / "IntentParser.swift").read_text(encoding="utf-8")
        source += """
let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 14))!
let texts = try JSONDecoder().decode([String].self, from: FileHandle.standardInput.readDataToEndOfFile())
let values = texts.map { [IntentParser.minutes(in: $0, now: now)?.max, IntentParser.walkLimit(in: $0)] }
print(String(decoding: try JSONEncoder().encode(values), as: UTF8.self))
"""

        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "Check.swift"
            path.write_text(source, encoding="utf-8")
            result = subprocess.run(["swift", "-module-cache-path", tmp, str(path)], input=json.dumps([s for s, _, _ in CASES]),
                                    text=True, capture_output=True, timeout=120, env={**os.environ, "TZ": "Asia/Seoul"})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout), [[t, w] for _, t, w in CASES])

    def test_walk_limit_survives_replan_and_can_be_removed(self):
        first = fast("편도 5분 이내 카페", now=NOW)
        self.assertEqual([p["id"] for p in first["picks"]], ["near"])
        short = fast("시간은 60분으로", before=first, now=NOW)
        self.assertEqual(short["intent"]["max_walk_minutes"], 5)
        empty = fast("편도 5분 이내 작업할 곳", now=NOW, shops=SHOPS[1:])
        self.assertFalse(empty["picks"])
        self.assertTrue(empty["ways"])
        again = fast(empty["ways"][0]["say"], before=empty, now=NOW, shops=SHOPS[1:])
        self.assertIsNone(again["intent"]["max_walk_minutes"])
        self.assertEqual(again["picks"][0]["id"], "far")

    def test_ai_cannot_replace_walk_or_margin_with_duration(self):
        for text, expected in ((CASES[0][0], 60), (CASES[1][0], 45), (CASES[2][0], None)):
            a = play(find(available_minutes=10), pick("near"), req={**REQ, "text": text}, now=NOW)
            self.assertEqual((a["by"], a["intent"]["max_minutes"]), ("ai", expected))
        b = play(find(), pick("far"), pick("near"), req={**REQ, "text": CASES[2][0]}, now=NOW)
        self.assertEqual([p["id"] for p in b["picks"]], ["near"])
        self.assertEqual(b["intent"]["max_walk_minutes"], 5)

    def test_walk_limit_also_applies_between_stops(self):
        # 서로 반대쪽에 있어 각각은 4분이지만 두 곳 사이는 8분이다.
        lat, lon = REQ["lat"], REQ["lon"]
        places = [{**SHOPS[0], "lat": lat + .0018},
                  {**SHOPS[0], "lat": lat - .0018, "id": "opposite", "name": "반대편 카페"}]
        def plan(limit):
            return course.plan(places, lat, lon, ranking.conditions(max_walk_minutes=limit),
                               ["coffee", "coffee"], NOW)
        self.assertTrue(plan(None))
        self.assertFalse(plan(5))

    def test_invalid_walk_limit(self):
        with self.assertRaises(ask.InvalidRequest):
            ask._read_before({"max_walk_minutes": True})
