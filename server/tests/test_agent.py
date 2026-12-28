import io
import json
import sys
import threading
import unittest
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import agent
import app

LAT, LON = 37.5, 127.0
PLACES = [{"id": i, "name": n, "kind": k, "category": {"r1": "국/탕/찌개류"}.get(i, ""), "hours": None, "lat": LAT + d / 111_000, "lon": LON, "address": "주소"} for i, n, k, d in
          (("s1", "집중스터디", "study", 300), ("c1", "가까운카페", "cafe", 50), ("c2", "먼카페", "cafe", 900), ("r1", "국밥", "restaurant", 100))]


def search(lat, lon, radius, kind):
    return PLACES


def script(*turns):
    """정해진 순서로 도구를 부르는 가짜 모델. 받은 내용은 seen에 남긴다."""
    seen, turns = [], list(turns)

    def model(contents, allowed, deadline):
        seen.append((json.loads(json.dumps(contents)), list(allowed)))
        calls = turns.pop(0)
        return {"candidates": [{"content": {"role": "model", "parts": [
            {"functionCall": {"name": n, "args": a, "id": f"id{i}"}, "thoughtSignature": "sig"} for i, (n, a) in enumerate(calls)]}}]}, "fake"
    model.seen = seen
    return model


def find(**k):
    return ("search_places", {"kind": "work", "quiet": True, "radius_m": 1000, **k})


def pick(*ids, reasons=agent.REASONS):
    return ("present_result", {"picks": [{"place_id": i, "reasons": list(reasons)} for i in ids]})


def run(model, text="말", **k):
    with mock.patch.object(agent.kakao, "ready", lambda: False):
        return agent.run(text, LAT, LON, model=model, search=search, weather=lambda *a: {"temperature_c": 3, "sky": "비"}, **k)


def on_map(**status):
    return lambda places: {p["id"]: {"status": status.get(p["id"], "found"), "url": "https://place.map.kakao.com/1"} for p in places}


class AgentTest(unittest.TestCase):
    def test_normal_flow(self):
        m = script([find(min_minutes=60, max_minutes=120, why="조용한  작업 공간")], [pick("s1", "c1")])
        r = run(m)
        self.assertEqual((r["conditions"]["min_minutes"], r["conditions"]["max_minutes"], r["conditions"]["kind"]), (60, 120, "work"))
        self.assertEqual([p["id"] for p in r["picks"]], ["s1", "c1"])
        self.assertIn("공부·작업용 공간이에요", r["picks"][0]["reasons"])
        self.assertNotIn("공부·작업용 공간이에요", r["picks"][1]["reasons"])
        self.assertFalse(any("비가" in t for p in r["picks"] for t in p["reasons"]))     # 날씨를 안 봤으면 비 이야기를 하지 않는다
        self.assertEqual(r["tool_trace"][0]["why"], "조용한 작업 공간")
        second, allowed = m.seen[1]
        self.assertEqual(second[1]["parts"][0]["thoughtSignature"], "sig")
        self.assertEqual(second[2]["parts"][0]["functionResponse"]["id"], "id0")
        self.assertNotIn("present_result", m.seen[0][1])
        self.assertIn("present_result", allowed)
        self.assertNotIn("verify_places", allowed)      # 카카오 키가 없으면 보여주지 않는다

    def test_location_is_never_sent_to_the_model(self):
        m = script([find()], [pick("s1")])
        run(m)
        sent = json.dumps([x[0] for x in m.seen], ensure_ascii=False)
        self.assertNotIn("37.5", sent)
        self.assertNotIn('"lat"', sent)

    def test_made_up_places_are_dropped(self):
        r = run(script([find()], [pick("없는곳", "s1", "s1", "r1")]))
        self.assertEqual([p["id"] for p in r["picks"]], ["s1"])
        r = run(script([find()], [("present_result", {"picks": [{"place_id": ["s1"]}, 3]})]))
        self.assertEqual(r["picks"], [])

    def test_change_keeps_other_conditions_and_excludes(self):
        base = {**agent.default_conditions(), "kind": "work", "max_minutes": 120, "quiet": True, "budget_krw": 10000}
        r = run(script([find(max_minutes=40, exclude_place_ids=["s1", "해킹"])], [pick("s1", "c1")]),
                conditions=base, shown=[{"id": "s1", "name": "집중스터디"}])
        self.assertEqual((r["conditions"]["max_minutes"], r["conditions"]["budget_krw"]), (40, 10000))
        self.assertEqual(r["conditions"]["exclude_place_ids"], ["s1"])
        self.assertEqual([p["id"] for p in r["picks"]], ["c1"])

    def test_locked_conditions_win(self):
        base = {**agent.default_conditions(), "kind": "work", "max_minutes": 90}
        r = run(script([find(kind="meal", max_minutes=20)], [pick("c1")]), conditions=base, locked=True)
        self.assertEqual((r["conditions"]["kind"], r["conditions"]["max_minutes"]), ("work", 90))

    def test_weather_tool_and_reason(self):
        r = run(script([("check_weather", {}), find()], [pick("c1")]))
        self.assertEqual(r["weather"], "지금 3°C · 비")
        self.assertIn("비가 오니 가까운 실내예요", r["picks"][0]["reasons"])
        self.assertEqual([t["tool"] for t in r["tool_trace"]], ["check_weather", "search_places"])

    def test_clock_time_is_calculated_by_code(self):
        now = agent.datetime.datetime(2026, 12, 28, 16, 40, tzinfo=agent.KST)
        for clock, want in (("17:20", 40), ("00:10", 450), ("16:45", 10), ("16:39", None), ("05:20", 40), ("25:00", None), ("5시", None), (None, None)):
            self.assertEqual(agent.minutes_until(clock, now), want, clock)
        r = run(script([find(until_clock="17:20", max_minutes=999)], [pick("c1")]), now=now)
        self.assertEqual(r["conditions"]["max_minutes"], 40)

    def test_verify_tool(self):
        m = script([find()], [("verify_places", {"place_ids": ["s1", "c1", "없음"], "why": "폐업 확인"})], [pick("s1", "c1")])
        r = run(m, verify=on_map(s1="not_found"))
        self.assertEqual([(p["id"], p["on_map"]) for p in r["picks"]], [("c1", "found")])
        self.assertEqual([(t["tool"], t["count"]) for t in r["tool_trace"]], [("search_places", 3), ("verify_places", 1)])
        self.assertEqual(r["tool_trace"][1]["why"], "폐업 확인")
        self.assertNotIn("place.map", json.dumps(m.seen[2][0]))

    def test_code_verifies_when_model_forgets(self):
        r = run(script([find()], [pick("s1")]), verify=on_map(s1="not_found"))
        self.assertEqual((r["picks"][0]["on_map"], r["tool_trace"][-1]["tool"]), ("not_found", "verify_places"))     # 하나뿐이면 경고와 함께 남긴다
        r = run(script([find()], [pick("s1")]))
        self.assertIsNone(r["picks"][0]["on_map"])
        self.assertEqual(len(r["tool_trace"]), 1)

    def test_kakao_compare(self):
        place = {"id": "1", "name": "모퉁이 커피", "lat": 1, "lon": 2}
        doc = [{"place_name": "모퉁이커피 성수점", "place_url": "http://place.map.kakao.com/9"}]
        self.assertEqual(agent.kakao.check_one(place, lambda p: doc), {"status": "found", "url": "https://place.map.kakao.com/9"})
        self.assertEqual(agent.kakao.check_one(place, lambda p: [])["status"], "not_found")

        def down(p):
            raise TimeoutError
        self.assertEqual(agent.kakao.check_one(place, down)["status"], "unavailable")

    def test_limits(self):
        clock = [0]
        limit = app.limits.Limit(2, 3, 4, now=lambda: clock[0])
        self.assertEqual([limit.allow(c) for c in "aaabb"], [True, True, False, True, False])
        clock[0] = 61
        self.assertEqual([limit.allow(c) for c in "ab"], [True, False])      # 하루 4번
        clock[0] = 86400 * 2
        self.assertTrue(limit.allow("b"))

    def test_keywords_filter_by_name_or_category(self):
        base = {**agent.default_conditions(), "kind": "meal"}
        for words, want in ((["국밥"], ["r1"]), (["찌개"], ["r1"]), (["라멘", "일식 면 요리"], []), ([], ["r1"])):
            self.assertEqual([p["id"] for p in agent.rank(PLACES, LAT, LON, {**base, "keywords": words})[0]], want, words)
        r = run(script([find(kind="meal", keywords=["국밥", "", 3, "국밥"])], [pick("r1")]))
        self.assertEqual(r["conditions"]["keywords"], ["국밥"])
        self.assertIn("찾던 메뉴·종류와 맞아요 (국/탕/찌개류)", r["picks"][0]["reasons"])

    def test_pace_and_buffer_belong_to_the_user(self):
        base = {**agent.default_conditions(), "max_minutes": 60, "pace": 45, "buffer_min": 15}
        r = run(script([find(pace=100, buffer_min=0)], [pick("s1")]), conditions=base)
        self.assertEqual((r["conditions"]["pace"], r["conditions"]["buffer_min"]), (45, 15))
        slow, fast = (agent.rank(PLACES[:1], LAT, LON, {**base, "kind": "work", "pace": p})[0][0] for p in (45, 90))
        self.assertEqual([(p["walk_min"], p["stay_min"]) for p in (slow, fast)], [(9, 27), (5, 35)])

    def test_one_building_does_not_fill_the_list(self):
        mall = [{**PLACES[1], "id": f"m{i}", "name": f"몰{i}"} for i in range(6)]
        top, total = agent.rank(mall + [PLACES[2]], LAT, LON, {**agent.default_conditions(), "kind": "coffee"})
        self.assertEqual(([p["id"] for p in top][:4], total), (["m0", "m1", "m2", "c2"], 7))

    def test_opening_hours_change_order_and_stay(self):
        now = agent.datetime.datetime(2026, 12, 28, 14, 0, tzinfo=agent.KST)
        shops = [{**PLACES[1], "hours": "Mo off; Tu-Su 09:00-18:00"}, {**PLACES[2], "hours": "Mo-Su 09:00-15:00"}]
        top, total = agent.rank(shops, LAT, LON, {**agent.default_conditions(), "kind": "coffee", "max_minutes": 120}, now=now)
        self.assertEqual([(p["id"], p["open"], p["stay_min"]) for p in top], [("c2", True, 42), ("c1", False, 111)])

    def test_course(self):
        m = script([("plan_course", {"first_kind": "meal", "second_kind": "coffee", "quiet": False, "radius_m": 1000, "max_minutes": 120})],
                   [("present_result", {"course_id": "course1"})])
        r = run(m)
        self.assertEqual([s["id"] for s in r["course"]["stops"]], ["r1", "c1"])
        self.assertEqual((r["picks"], r["conditions"]["kind"], r["tool_trace"][0]["purpose"]), ([], "meal", "meal-coffee"))
        self.assertLessEqual(r["course"]["total_min"], 120)
        self.assertNotIn('"lat"', json.dumps(m.seen[1][0]))
        short = run(script([("plan_course", {"first_kind": "meal", "second_kind": "coffee", "max_minutes": 40})], *[[find(max_minutes=40)]] * 3, [pick("c1")]))
        self.assertIsNone(short["course"])

    def test_course_skips_places_closed_on_arrival(self):
        now = agent.datetime.datetime(2026, 12, 28, 14, 0, tzinfo=agent.KST)
        shops = [PLACES[3], {**PLACES[1], "hours": "Mo-Su 09:00-15:00"}, PLACES[2]]
        got = agent.make_courses(lambda *a: shops, LAT, LON, agent.default_conditions(), ("meal", "coffee"), [], now)
        self.assertEqual([[s["id"] for s in x["stops"]] for x in got], [["r1", "c2"]])

    def test_bad_values_and_endless_calls(self):
        r = run(script([find(kind="drink", max_minutes=-5, radius_m=430, quiet="yes")], [find()], [find()], [pick("c1")]))
        self.assertEqual(len(r["tool_trace"]), 3)
        c = agent.clean({"kind": "drink", "max_minutes": -5, "radius_m": 430, "quiet": "yes"}, agent.default_conditions())
        self.assertEqual((c["kind"], c["max_minutes"], c["radius_m"], c["quiet"]), ("any", None, 500, False))
        for broken in ({}, {"candidates": []}, {"candidates": [{"content": {"parts": [{"text": "안녕"}]}}]}):
            with self.assertRaises(agent.AgentError):
                run(lambda *a, b=broken: (b, "x"))

    def test_empty_result(self):
        empty = find(kind="see")
        r = run(script(*[[empty]] * agent.MAX_ROUNDS))
        self.assertEqual((r["picks"], r["conditions"]["kind"], len(r["tool_trace"])), ([], "see", agent.MAX_TOOL_CALLS))

    def test_model_fallback_and_errors_hide_key(self):
        used = []

        def fail(code, body=b"{}"):
            def f(request, timeout):
                used.append(request.full_url)
                if "3.5" in request.full_url and code == 429:
                    return io.BytesIO(b'{"candidates": []}')
                raise urllib.error.HTTPError(request.full_url, code, "x", {}, io.BytesIO(body))
            return f
        with mock.patch.object(agent.public_places, "load_setting", lambda n: "secret-key" if n == agent.KEY_NAME else ""):
            far = agent.time.monotonic() + 9
            with mock.patch("urllib.request.urlopen", fail(429)):
                self.assertEqual(agent.call_gemini([], ["x"], far)[1], "gemini-3.5-flash-lite")
            for code, body, want in ((400, b"API_KEY_INVALID", "AI_KEY_REJECTED"), (403, b"", "AI_KEY_REJECTED"), (500, b"", "AI_ERROR")):
                with mock.patch("urllib.request.urlopen", fail(code, body)), self.assertRaises(agent.AgentError) as e:
                    agent.call_gemini([], ["x"], far)
                self.assertEqual(e.exception.code, want)
                self.assertNotIn("secret", str(e.exception))
        self.assertTrue(all("secret" not in u for u in used))

    def test_http(self):
        server = ThreadingHTTPServer(("127.0.0.1", 0), app.Handler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)

        def post(body):
            request = urllib.request.Request(f"http://127.0.0.1:{server.server_port}/v1/agent", json.dumps(body).encode())
            try:
                with urllib.request.urlopen(request) as r:
                    return r.status, json.load(r)
            except urllib.error.HTTPError as e:
                return e.code, json.load(e)
        ok = {"text": "작업할 곳", "lat": 37.5, "lon": 127.0, "conditions": {"kind": "work"}, "shown": [{"id": "s1", "name": "가"}]}
        with mock.patch.object(app.AI_LIMIT, "allow", lambda c: False):
            with mock.patch.object(app.PLACES_LIMIT, "allow", lambda c: False):
                self.assertEqual(post(ok), (429, {"message_code": "TOO_MANY_REQUESTS"}))
            with mock.patch.object(agent, "patient_search", search), mock.patch.object(app, "sky_of", lambda *a: None), mock.patch("builtins.print"):
                self.assertEqual(post(ok)[1]["fallback"], "AI_QUOTA")
        patcher = mock.patch.object(app.AI_LIMIT, "allow", lambda c: True)
        patcher.start()
        self.addCleanup(patcher.stop)
        with mock.patch.object(agent, "run", lambda *a: {"tool_trace": [], "picks": [], "model": "m", "got": [a[0], a[3]["kind"], a[5]]}), mock.patch("builtins.print"):
            self.assertEqual(post(ok)[1]["got"], ["작업할 곳", "work", [{"id": "s1", "name": "가"}]])
        with mock.patch.object(agent, "patient_search", search):
            with urllib.request.urlopen(f"http://127.0.0.1:{server.server_port}/v1/course?lat=37.5&lon=127&max_minutes=120") as r:
                self.assertEqual(len(json.load(r)["courses"]), 1)
        for bad in ({"text": ""}, {"text": "가" * 501}, {"lat": 1}, {"lat": "x"}, {"shown": "x"}, {"shown": [1]}, {"locked": 1}, {"conditions": [1]}):
            self.assertEqual(post({**ok, **bad})[0], 422, bad)
        self.assertEqual(post([1])[0], 422)
        with mock.patch.object(agent.public_places, "load_setting", lambda n: ""), mock.patch("builtins.print"), \
                mock.patch.object(agent, "patient_search", search), mock.patch.object(app, "sky_of", lambda *a: None):
            status, body = post({**ok, "text": "1~2시간 조용히 작업할 공간", "conditions": {}})
            self.assertEqual((status, body["fallback"], body["model"], body["conditions"]["max_minutes"]), (200, "NO_AI_KEY", None, 120))
            self.assertEqual(body["picks"][0]["id"], "s1")
            self.assertEqual([t["tool"] for t in body["tool_trace"]], ["search_places"])
            self.assertEqual(len(post({**ok, "text": "두 시간 동안 밥 먹고 카페까지"})[1]["course"]["stops"]), 2)
            self.assertNotIn("s1", [p["id"] for p in post({**ok, "text": "집중스터디 문 닫았어", "shown": [{"id": "s1", "name": "집중스터디"}]})[1]["picks"]])


if __name__ == "__main__":
    unittest.main()
