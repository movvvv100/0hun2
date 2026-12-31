"""추천 결과와 시간 지도의 경계값·재탐색·휴무·통신 검증."""
import json
from datetime import timedelta
from pathlib import Path
import shutil
import subprocess
import tempfile
import threading
import unittest
import urllib.request
from http.server import ThreadingHTTPServer
from unittest.mock import patch
from test_ask import REQ, SHOPS, AT, find, pick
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

    def test_selection_counts_follow_real_rank_and_deduplicate(self):
        self.rows.append(self.rows[0].copy())
        self.rows.append({**self.rows[0], "id": "outside", "lat": REQ["lat"] + 0.01})
        self.conditions.update(kind="work", max_walk_minutes=5)
        result = time_map.preview(self.req, AT)
        a = result["selection_counts"]
        counts = [a[k] for k in ("collected", "scope", "query", "walk_search")]
        counts.append(len(result["places"]) + len(result["extra"]))
        self.assertEqual(counts, sorted(counts, reverse=True))
        self.assertEqual(a["collected"], len({p["id"] for p in self.rows}))
        self.assertGreater(a["collected"], a["scope"])
        self.assertGreater(a["scope"], a["query"])
        self.assertEqual(len({p["id"] for p in result["places"] + result["extra"]}), counts[-1])
        c = {**self.conditions, "max_minutes": 1440, "min_minutes": None,
             "minimum_stay": None, "max_walk_minutes": 10}
        ranked = ranking.rank(self.rows, REQ["lat"], REQ["lon"], c, AT)
        audited = {}
        self.assertEqual(ranked, ranking.rank(self.rows, REQ["lat"], REQ["lon"], c, AT, audit=audited))
        self.assertEqual(a["walk_search"], len(audited["walk_search"]))

    def test_empty_selection_counts(self):
        self.rows.clear()
        data = time_map.preview(self.req, AT)
        self.assertEqual(data["selection_counts"], dict.fromkeys(("collected", "scope", "query", "walk_search"), 0))
        self.assertFalse(data["places"])

    def test_bad_request(self):
        with self.assertRaises(ask.InvalidRequest):
            time_map.preview(REQ, AT)

    def test_walk_expansion_requires_a_choice(self):
        # 0.0025도는 여기서 편도 6분이다. 한도 안의 장소와 별도 목록으로 받는다.
        other = {**SHOPS[0], "id": "extra", "lat": REQ["lat"] + 0.0025}
        self.rows.append(other)
        self.conditions.update(kind="work", max_walk_minutes=5)
        data = time_map.preview(self.req, AT)
        self.assertEqual([p["id"] for p in data["extra"]], ["extra"])
        self.assertNotIn("extra", [p["id"] for p in data["places"]])
        request = {**self.req, "mode": "fast", "fixed_minutes": 40, "minimum_stay": 20}
        self.assertEqual(time_map.preview(request, AT)["ids"], ["near"])
        self.conditions.update(max_walk_minutes=6)
        self.assertCountEqual(time_map.preview(request, AT)["ids"], ["near", "extra"])

    def test_decision_stay_closing_and_invalid_input(self):
        self.conditions.update(kind="work", max_walk_minutes=5)
        request = {**self.req, "mode": "fast", "fixed_minutes": 30, "minimum_stay": 19}
        # 왕복 4분 + 여유 7분을 뺀 19분. 마감까지 16분인 장소는 탈락한다.
        self.assertEqual(time_map.preview(request, AT), {"by": "rules", "ids": ["near"]})
        self.assertFalse(time_map.preview({**request, "minimum_stay": 20}, AT)["ids"])
        for value in (-1, None, 1441, 1.5, True, "15"):
            with self.assertRaises(ask.InvalidRequest):
                time_map.preview({**request, "minimum_stay": value}, AT)
        with self.assertRaises(ask.InvalidRequest):
            time_map.preview({**request, "fixed_minutes": None}, AT)

    def test_map_can_preview_a_different_floor(self):
        self.conditions.update(kind="work", max_walk_minutes=5, minimum_stay=20)
        req = {**self.req, "mode": "fast", "fixed_minutes": 30}
        self.assertFalse(time_map.preview({**req, "minimum_stay": 20}, AT)["ids"])
        self.assertEqual(time_map.preview({**req, "minimum_stay": 19}, AT)["ids"], ["near"])
        self.assertEqual(self.conditions["minimum_stay"], 20)
        frame = self.simulate()["frames"][0]
        self.assertEqual((frame["hours_known_count"], frame["count"]), (1, 2))

    def test_decision_agent_and_fallback(self):
        self.conditions.update(kind="work", max_walk_minutes=5)
        request = {**self.req, "mode": "ai", "fixed_minutes": 30, "minimum_stay": 19}
        original = ask.ask
        steps = iter([find(), pick("far"), pick("near")])

        def run(payload, **kwargs):
            self.assertEqual([p["id"] for p in kwargs["search"](0, 0)], ["near"])
            return original(payload, model=lambda *_: next(steps, None), **kwargs)

        with patch.object(ask, "ai_ready", return_value=True), patch.object(ask, "ask", side_effect=run):
            self.assertEqual(time_map.preview(request, AT), {"by": "ai", "ids": ["near"]})
        bad = {"by": "ai", "picks": [{"id": "invented"}, {"id": "closing"}]}
        with patch.object(ask, "ai_ready", return_value=True), patch.object(ask, "ask", return_value=bad):
            self.assertEqual(time_map.preview(request, AT), {"by": "rules", "ids": ["near"]})
        with patch.object(ask, "ai_ready", return_value=False), patch.object(ask, "ask") as agent:
            self.assertEqual(time_map.preview(request, AT), {"by": "rules", "ids": ["near"]})
            agent.assert_not_called()

    def simulate(self, minutes=30, minimum=15, **kwargs):
        return time_map.preview({**self.req, "simulation": True, "fixed_minutes": minutes,
                                 "minimum_stay": minimum, **kwargs}, AT)

    def test_delayed_opening_closing_and_return_budget(self):
        self.conditions.update(kind="work", max_walk_minutes=5)
        self.rows.append({**SHOPS[0], "id": "opening", "hours": "Mo 14:34-17:00"})
        result = self.simulate()
        ask.with_popups.assert_called_once()
        ranking.sky_of.assert_called_once()
        frames = result["frames"]
        self.assertEqual(len(frames), 11)
        ids = lambda i: {p["id"] for p in frames[i]["places"]}
        self.assertEqual(ids(0), {"near", "closing"})
        self.assertEqual(ids(1), {"near", "closing"})
        self.assertEqual(ids(2), {"near", "opening"})
        self.assertEqual(ids(4), {"near", "opening"})
        self.assertEqual(ids(5), set())
        for frame in frames:
            delay = frame["delay"]
            req = {**self.req, "mode": "fast", "fixed_minutes": 30-delay, "minimum_stay": 15}
            answer = time_map.preview(req, AT + timedelta(minutes=delay))
            self.assertEqual(set(answer["ids"]), ids(delay))
            for place in frame["places"]:
                self.assertLessEqual(delay + place["walk"] + place["stay_cap"] + place["back"] + result["buffer"], 30)

    def test_replan_from_closed_shop_keeps_original_return_and_exclusions(self):
        self.conditions.update(kind="work", exclude_place_ids=["near", "excluded"])
        here = {k: SHOPS[1][k] for k in ("lat", "lon", "name")}
        frame = self.simulate(60, here=here)["frames"][0]
        far = next(p for p in frame["places"] if p["id"] == "far")
        self.assertEqual(far["walk"], 1)
        self.assertGreater(far["back"], far["walk"])
        self.assertFalse({"near", "excluded"} & {p["id"] for p in frame["places"]})
        self.assertEqual(self.simulate(20, here=here)["frames"][0]["count"], 0)

    def test_simulation_limits_and_target(self):
        self.assertEqual([f["count"] for f in self.simulate(2)["frames"]], [0, 0, 0])
        for invalid in (1, "yes", None):
            with self.assertRaises(ask.InvalidRequest):
                self.simulate(simulation=invalid)
        with self.assertRaises(ask.InvalidRequest):
            time_map.preview({**self.req, "simulation": True}, AT)
        self.rows[:] = [{**SHOPS[0], "id": f"x{n:03d}"} for n in range(112)]
        self.rows[-1]["hours"] = "Mo 10:00-19:00"
        self.rows.append(self.rows[0])
        self.assertEqual(self.simulate()["frames"][0]["hours_known_count"], 1)
        frame = self.simulate(target="x111")["frames"][0]
        self.assertEqual((frame["count"], len(frame["places"])), (112, 100))
        self.assertIn("x111", [p["id"] for p in frame["places"]])

    def test_arrival_and_closing_are_separate_from_budget(self):
        self.conditions.update(kind="work", max_walk_minutes=5)
        frames = self.simulate(25, 10)["frames"]
        first = {p["id"]: p for p in frames[0]["places"]}
        self.assertEqual(first["closing"]["closes_in"], 18)
        self.assertEqual(first["closing"]["stay_cap"], 14)
        self.assertIsNone(first["near"]["closes_in"])
        one_later = next(p for p in frames[1]["places"] if p["id"] == "closing")
        self.assertEqual(one_later["closes_in"], 17)

    def test_time_map_connects_to_simulator(self):
        # SwiftUI가 없는 환경에서 누락된 진입점이 다시 배포되는 것을 방지한다.
        source = (Path(__file__).resolve().parents[2] / "TimeVisuals.swift").read_text(encoding="utf-8")
        controls = source.split("private func controls(", 1)[1].split("private var legend:", 1)[0]
        self.assertIn('accessibilityIdentifier("timeMap.openSimulation")', controls)
        self.assertIn("scenario = DepartureScenario(window: window, preferred: choice, deadline: deadline)", controls)
        self.assertIn(".fullScreenCover(item: $scenario", source)
        self.assertIn("DepartureSimulator(input: input, plan: plan)", source)

    @unittest.skipUnless(shutil.which("swift"), "Swift로 앱의 시간 계산 실행")
    def test_app_preview_and_timeline(self):
        source = (Path(__file__).resolve().parents[2] / "TimeVisuals.swift").read_text(encoding="utf-8")
        source += """
let decoder = JSONDecoder()
decoder.keyDecodingStrategy = .convertFromSnakeCase
let map = try decoder.decode(TimeMapData.self, from: FileHandle.standardInput.readDataToEndOfFile())
let near = map.places.first { $0.id == "near" }!
let closing = map.places.first { $0.id == "closing" }!
precondition(!map.available(closing.required - 1).contains { $0.id == closing.id })
precondition(map.available(closing.required).contains { $0.id == closing.id })
precondition(closing.stay(180, buffer: map.buffer) == closing.stayCap)
let limited = TimeChoices(map, VisitWindow(minutes: 30, minimum: 19, walkLimit: 5))
precondition(limited.eligible.map { $0.id } == ["near"])
precondition(limited.longestStay == 19)
precondition(map.selectionCounts != nil)
let analysis = DecisionAnalysis(data: map, window: VisitWindow(minutes: 30, minimum: 19, walkLimit: 5))
precondition(analysis.eligible.map { $0.id } == limited.eligible.map { $0.id })
precondition(analysis.stages.first?.id == "collected")
precondition(analysis.stages.last?.count == limited.eligible.count)
precondition(zip(analysis.stages, analysis.stages.dropFirst()).allSatisfy { $0.0.count >= $0.1.count })
precondition(analysis.bins.reduce(0) { $0 + $1.total } == analysis.walking.count)
precondition(analysis.bins.reduce(0) { $0 + $1.passed } == limited.eligible.count)
precondition(analysis.officialHours + analysis.otherHours + analysis.unknownHours == limited.eligible.count)
let oldMap = TimeMapData(places: map.places, buffer: map.buffer, partial: false, extra: map.extra, aiReady: false)
let oldAnalysis = DecisionAnalysis(data: oldMap, window: VisitWindow(minutes: 30, minimum: 19, walkLimit: 5))
precondition(oldAnalysis.stages.first?.id == "base")
precondition(oldAnalysis.eligible.map { $0.id } == analysis.eligible.map { $0.id })
for minutes in 0...60 {
    for minimum in [0, 10, 15, 20, 30] {
        let w = VisitWindow(minutes: minutes, minimum: minimum, walkLimit: 5)
        let summary = DecisionAnalysis(data: map, window: w)
        precondition(summary.eligible.map { $0.id } == TimeChoices(map, w).eligible.map { $0.id })
        precondition(summary.bins.reduce(0) { $0 + $1.passed } == summary.eligible.count)
        precondition(summary.bins.reduce(0) { $0 + $1.total } == summary.walking.count)
    }
}
precondition(TimeChoices(map, VisitWindow(minutes: 18, minimum: 20)).longestStay == nil)
let many = TimeMapData(places: Array(repeating: closing, count: 100) + [near],
                       buffer: map.buffer, partial: false, extra: nil, aiReady: false)
precondition(TimeChoices(many, VisitWindow(minutes: 30, minimum: 15)).longestStay == 19)
precondition(TimeChoices(many, VisitWindow(minutes: 30, minimum: 15, walkLimit: 1)).longestStay == nil)
precondition(limited.alternatives.first?.window.minimum == 15)
precondition(limited.alternatives.first?.count == 2)
let advice = MapAdvice(by: "ai", ids: ["missing", "near", "closing"])
precondition(advice.matches(in: limited.eligible).map { $0.id } == ["near"])
precondition(StayBand(minutes: 14) == .short && StayBand(minutes: 15) == .medium)
precondition(StayBand(minutes: 19) == .medium && StayBand(minutes: 20) == .long)
let onlyClosing = TimeMapData(places: [closing], buffer: map.buffer, partial: false, extra: nil, aiReady: false)
precondition(TimeChoices(onlyClosing, VisitWindow(minutes: 30, minimum: 20)).alternatives.allSatisfy { $0.window.minutes == 30 })
for minutes in 1...90 {
    for minimum in [0, 10, 15, 20, 30, 45] {
        let selected = VisitWindow(minutes: minutes, minimum: minimum, walkLimit: 5)
        let choices = TimeChoices(map, selected)
        for option in choices.alternatives {
            let changed = option.window
            let differences = [changed.minutes != minutes, changed.minimum != minimum, changed.walkLimit != 5]
            precondition(differences.filter { $0 }.count == 1)
            precondition(option.count > choices.eligible.count)
            precondition(TimeChoices(map, changed).eligible.count == option.count)
        }
    }
}
let demo = DepartureScenario(window: VisitWindow(minutes: 30, minimum: 15, walkLimit: 5),
                             preferred: near, deadline: Date(timeIntervalSince1970: 1800))
precondition(demo.remaining(at: Date(timeIntervalSince1970: 300)) == 25)
precondition(demo.remaining(at: Date(timeIntervalSince1970: 1801)) == 0)
let initial = try JSONSerialization.data(withJSONObject: ["lat": 37.55, "before": ["exclude_place_ids": ["old"]]])
let body = try demo.payload(initial, minutes: 25, excluded: ["old","near"], here: near, selected: nil, backup: false)
let sent = try JSONSerialization.jsonObject(with: body) as! [String: Any]
let before = sent["before"] as! [String: Any]
precondition(before["exclude_place_ids"] as! [String] == ["old","near"])
precondition(before["max_walk_minutes"] as? Int == 5 && sent["minimum_stay"] as? Int == 15)
precondition(sent["fixed_minutes"] as? Int == 25 && sent["lat"] as? Double == 37.55)
precondition((sent["here"] as! [String: Any])["lat"] as? Double == near.lat)
let frames = [DepartureForecast.Frame(delay: 0, count: 2, places: [near,closing]),
              DepartureForecast.Frame(delay: 1, count: 1, places: [near])]
let forecast = DepartureForecast(frames: frames, minutes: 30, buffer: 7, aiReady: true, partial: false)
precondition(forecast.warning?.contains("1분 뒤") == true)
precondition(frames[0].fraction(of: 2) == 1 && frames[1].fraction(of: 2) == 0.5)
precondition(DepartureForecast.Frame(delay: 2, count: 0, places: []).fraction(of: 0) == 0)
precondition(frames[0].first("closing")?.id == "closing")
precondition(frames[0].backup(for: "near", advice: advice)?.id == "closing")
precondition(frames[1].backup(for: "near", advice: advice) == nil)
let clock = ReturnClock(deadline: demo.deadline)
precondition(clock.label(at: Date(timeIntervalSince1970: 61)) == "28:59")
precondition(clock.minutes(at: Date(timeIntervalSince1970: 1799)) == 1)
precondition(clock.minutes(at: demo.deadline) == 0)
precondition(clock.seconds(at: Date(timeIntervalSince1970: 1900)) == 0)
let moving = DepartureForecast(frames: frames + [.init(delay: 2, count: 0, places: [])],
                               minutes: 30, buffer: 7, aiReady: false, partial: false)
let shifted = moving.advanced(to: 29)!
precondition(shifted.minutes == 29 && shifted.frames.map { $0.delay } == [0,1])
precondition(shifted.frames.map { $0.count } == [1,0])
precondition(shifted.advanced(to: 28) == nil && moving.advanced(to: 0) == nil)
func assess(_ p: TimeMapData.Place, _ delay: DelayAssumptions, _ route: WalkPair? = nil) -> VisitAssessment {
    VisitAssessment(place: p, window: demo.window, buffer: map.buffer, route: route, delays: delay)
}
let roundLimit = VisitWindow(minutes: 30, minimum: 15, roundWalk: 5)
let routed = VisitAssessment(place: near, window: roundLimit, buffer: 7,
                             route: WalkPair(out: 2, back: 4), delays: DelayAssumptions())
precondition(!routed.fits && routed.exceedsRoundWalk && routed.margin == 2)
var lastOrder = near
lastOrder.orderClosesIn = 7
precondition(assess(lastOrder, DelayAssumptions()).fits)
let tooLate = assess(lastOrder, DelayAssumptions(order: true))
precondition(tooLate.missesOrder && !tooLate.fits)
precondition(assess(lastOrder, DelayAssumptions(), WalkPair(out: 7, back: 2)).missesOrder)
let normal = assess(near, DelayAssumptions())
precondition(normal.fits && normal.usable == 19 && normal.margin == 4)
let queue = assess(near, DelayAssumptions(order: true))
precondition(!queue.fits && queue.usable == 14 && queue.margin == -1)
let slow = assess(near, DelayAssumptions(slow: true), WalkPair(out: 4, back: 4))
precondition(slow.out == 5 && slow.back == 5 && slow.margin == -2)
let closingSoon = assess(closing, DelayAssumptions(detour: true))
precondition(closingSoon.limitedByClosing && closingSoon.usable == 13 && closingSoon.margin == -2)
let cap = assess(near, DelayAssumptions(), WalkPair(out: 1, back: 6))
precondition(!cap.fits && cap.exceedsWalk && cap.margin == 1)
let both = assess(near, DelayAssumptions(order: true, rain: true, detour: true))
precondition(both.out == 8 && both.waiting == 5 && both.usable == 8)
let exact = assess(near, DelayAssumptions(), WalkPair(out: 5, back: 3))
precondition(exact.fits && exact.margin == 0)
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
