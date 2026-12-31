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


# 총 시간, 편도 한도, 최소 체류, 왕복 도보 한도
DETAILS = [
    ("30분 남았어. 편도 5분 이내 카페에서 최소 20분은 작업할래.", 30, 5, 20, None),
    ("최소 20분 작업할래. 총 30분 있어", 30, None, 20, None),
    ("30분 남았어. 20분 이상 작업할 곳", 30, None, 20, None),
    ("30분 뒤에 다시 여기로 와야 해. 편도 5분 이내 카페에서 20분은 작업할래.", 30, 5, 20, None),
    ("지금부터 딱 30분 비는데 적어도 15분은 앉아 있고 싶어", 30, None, 15, None),
    ("왕복 10분 안에 다녀올 수 있는 카페에서 20분 정도 쉬고 싶어", None, None, 20, 10),
    ("2시 반에 여기서 만나기로 했어. 5분 안쪽 카페에서 작업할래", 30, 5, None, None),
    ("15:10 기차, 10분 전 복귀. 최소 체류 25분, 왕복 도보 7분", 60, None, 25, 7),
    ("최소 20분 체류할 카페", None, None, 20, None),
    ("편도 5분 이상 못 걸어. 30분 남았어", 30, 5, None, None),
    ("3시 20분은 기차 출발 시각이야", 80, None, None, None),
    ("1~2시간 작업할 곳", 120, None, None, None),
]


class TimeConstraints(unittest.TestCase):
    def test_server(self):
        for text, total, walk in CASES:
            with self.subTest(text=text):
                c = fast(text, now=NOW)["intent"]
                self.assertEqual((c["max_minutes"], c["max_walk_minutes"]), (total, walk))

    def test_separate_time_constraints(self):
        for text, *wanted in DETAILS:
            with self.subTest(text=text):
                c = fast(text, now=NOW)["intent"]
                self.assertEqual([c[k] for k in ("max_minutes", "max_walk_minutes", "minimum_stay", "max_round_walk")], wanted)

    @unittest.skipUnless(shutil.which("swift"), "Swift가 설치된 환경에서 앱 파서 실행")
    def test_swift(self):
        # SwiftUI나 시뮬레이터가 없어도 Foundation만으로 검사할 수 있다.
        source = (ROOT / "IntentParser.swift").read_text(encoding="utf-8")
        source += """
let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 14))!
let texts = try JSONDecoder().decode([String].self, from: FileHandle.standardInput.readDataToEndOfFile())
let values = texts.map { [IntentParser.minutes(in: $0, now: now)?.max, IntentParser.walkLimit(in: $0),
                           IntentParser.minimumStay(in: $0), IntentParser.roundWalkLimit(in: $0)] }
print(String(decoding: try JSONEncoder().encode(values), as: UTF8.self))
"""

        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "Check.swift"
            path.write_text(source, encoding="utf-8")
            result = subprocess.run(["swift", "-module-cache-path", tmp, str(path)], input=json.dumps([row[0] for row in CASES + DETAILS]),
                                    text=True, capture_output=True, timeout=120, env={**os.environ, "TZ": "Asia/Seoul"})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout), [[t, w, None, None] for _, t, w in CASES] + [list(row[1:]) for row in DETAILS])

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

    def test_hard_floor_survives_refresh_and_can_be_lifted(self):
        first = fast(DETAILS[0][0], now=NOW)
        self.assertEqual(first["picks"], [])  # 19분만 머물 수 있다.
        again = fast(before=first, event="refresh", now=NOW)
        self.assertFalse(again["picks"])
        self.assertEqual(again["intent"]["minimum_stay"], 20)
        shorter = fast("최소 19분은 작업할래", before=again, now=NOW)
        self.assertEqual(shorter["intent"]["max_minutes"], 30)
        self.assertEqual([p["stay_minutes"] for p in shorter["picks"]], [19])
        lifted = fast(first["ways"][0]["say"], before=first, now=NOW)
        self.assertIsNone(lifted["intent"]["minimum_stay"])
        self.assertEqual(lifted["intent"]["max_walk_minutes"], 5)

    def test_unknown_total_still_checks_closing_and_round_trip(self):
        closing = {**SHOPS[0], "hours": "Mo 12:00-14:21"}
        self.assertFalse(fast("최소 20분 체류할 카페", shops=[closing], now=NOW)["picks"])
        self.assertTrue(fast("왕복 4분 이내 카페", now=NOW)["picks"])
        empty = fast("왕복 3분 이내 카페", now=NOW)
        self.assertFalse(empty["picks"])
        self.assertTrue(fast(empty["ways"][0]["say"], before=empty, now=NOW)["picks"])

    def test_agent_cannot_relax_stay_or_extend_total(self):
        closer = {**SHOPS[0], "id": "closer", "lat": REQ["lat"] + .0002}
        shops = [*SHOPS, closer]
        req = {**REQ, "text": DETAILS[0][0]}
        for steps in ((find(available_minutes=90), pick("near"), pick("closer")), ()):
            r = play(*steps, req=req, now=NOW, shops=shops)
            self.assertEqual(r["by"], "ai" if steps else "rules")
            self.assertEqual([(p["id"], p["stay_minutes"]) for p in r["picks"]], [("closer", 21)])

    def test_course_floor_and_invalid_limits(self):
        self.assertIsNone(course.split_stay(["meal", "coffee"], 79, minimum=40))
        self.assertEqual(course.split_stay(["meal", "coffee"], 120, minimum=60), (60, 60))
        for key in ("minimum_stay", "max_round_walk"):
            for invalid in (True, -1, 0, 1441, 1.5):
                with self.assertRaises(ask.InvalidRequest):
                    ask._read_before({key: invalid})
