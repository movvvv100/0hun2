import io, json, sys, threading, unittest, urllib.error, urllib.request
from datetime import datetime
from http.server import ThreadingHTTPServer
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import app, ask, gemini, local_ai, public_places

AT = datetime(2026, 12, 28, 14, 30, tzinfo=ask.KST)
SHOPS = [{"id": "near", "name": "가까운 카페", "kind": "cafe", "lat": 37.5308, "lon": 126.9648, "address": ""},
         {"id": "far", "name": "먼 스터디카페", "kind": "study", "lat": 37.5370, "lon": 126.9648, "address": ""}]
REQ = {"text": "3시 10분 기차 전까지 작업할 곳", "lat": 37.5299, "lon": 126.9648, "fixed_minutes": None, "fixed_kind": None}
call = lambda tool, **args: {"tool": tool, "args": args, "id": "c", "raw": {}}
find = lambda **a: call("search_places", **{"kind": "work", "radius": 1000, **a})
pick = lambda *ids: call("finish", picks=[{"id": i, "reason": "가까워요"} for i in ids])


def play(*steps, req=REQ, shops=SHOPS):
    left = iter(steps)
    search = lambda *a: (shops if a[3] != "meal" else [], False)
    return ask.ask(req, model=lambda m, t: next(left, None), search=search, now=AT)


class Ask(unittest.TestCase):
    def test_clock_time_becomes_minutes_left(self):
        r = play(find(until="15:10"), pick("near"))
        self.assertEqual((r["status"], r["intent"]["max_minutes"], r["picks"][0]["id"]), ("ok", 40, "near"))
        self.assertEqual(r["picks"][0]["stay_minutes"], 40 - 2 * r["picks"][0]["walk_minutes"] - 7)

    def test_past_clock_is_returned_to_ai(self):
        r = play(find(until="03:10"), find(until="15:10"), pick("near"))
        self.assertEqual([t["result"] for t in r["trace"]], ["error", "ok", "ok"])

    def test_invented_time_and_unchecked_claims_are_removed(self):
        quiet = call("finish", picks=[{"id": "near", "reason": "조용한 곳이라 책 읽기 좋다"}])
        r = play(find(available_minutes=120), quiet, req={**REQ, "text": "비 오는데 분위기 있게 책 읽을 곳"})
        self.assertIsNone(r["intent"]["max_minutes"])
        self.assertNotIn("조용", r["picks"][0]["reason"])
        for said in ("한 시간 반 작업", "40분 남았어", "세 시 기차", "삼십 분"):
            self.assertTrue(ask.SAYS_TIME.search(said), said)

    def test_retry_with_other_kind(self):
        r = play(find(kind="meal"), find(kind="coffee"), pick("near"))
        self.assertEqual([t["count"] for t in r["trace"]], [0, 2, 1])

    def test_time_never_grows_and_far_place_is_dropped(self):
        r = play(find(available_minutes=200), pick("far"), pick("near"), req={**REQ, "fixed_minutes": 30})
        self.assertEqual((r["intent"]["max_minutes"], [p["id"] for p in r["picks"]]), (30, ["near"]))
        r = play(find(), find(available_minutes=30, radius=500), pick("far"))
        self.assertEqual(r["picks"], [])

    def test_made_up_place_is_rejected(self):
        self.assertEqual(play(find(), pick("없는 곳"))["status"], "empty")

    def test_user_choice_is_kept(self):
        r = play(find(kind="coffee"), find(kind="work"), pick("near"), req={**REQ, "fixed_kind": "work"})
        self.assertEqual((r["trace"][0]["result"], r["intent"]["kind"]), ("error", "work"))

    def test_failures_let_app_continue(self):
        def down(*a): raise TimeoutError
        def closed(*a): raise public_places.PlacesError("NO_KEY", "")
        self.assertEqual(ask.ask(REQ, model=down, now=AT)["message_code"], "AI_ERROR")
        steps = iter([find()])
        self.assertEqual(ask.ask(REQ, model=lambda m, t: next(steps, None), search=closed, now=AT)["message_code"], "NO_KEY")
        with mock.patch.object(gemini, "setting", lambda *a: ""):
            self.assertEqual(ask.ask(REQ)["message_code"], "NO_AI_KEY")

    def test_gemini_format_and_one_retry(self):
        c = {"id": "1", "type": "function", "function": {"name": "finish", "arguments": "{\"picks\": []}"}, "extra_content": {"google": {"thought_signature": "s"}}}
        sent = []
        def post(body, timeout):
            sent.append(body)
            if len(sent) == 1:
                raise urllib.error.HTTPError("", 503, "busy", {}, io.BytesIO())
            return {"choices": [{"message": {"content": None, "tool_calls": [c, c]}}]}
        step = gemini.make_model("s", ask.SPECS, post, sleep=lambda s: None)([{"role": "user", "content": "q"}], 10)
        self.assertEqual((len(sent), step["tool"], step["raw"]["tool_calls"]), (2, "finish", [c]))

    def test_ollama_two_turns(self):
        calls = [("search_places", {"kind": "work", "radius": 1000}), None, ("finish", {"picks": [{"id": "near", "reason": "가까워요"}]})]
        sent = []
        def post(body, timeout):
            sent.append(json.loads(json.dumps(body)))
            c = calls[len(sent) - 1]
            return {"message": {"role": "assistant", "content": "", **({"tool_calls": [{"function": {"name": c[0], "arguments": c[1]}}]} if c else {})}}
        r = ask.ask(REQ, model=local_ai.make_model(ask.SYSTEM, ask.SPECS, post), search=lambda *a: (SHOPS, False), now=AT)
        self.assertEqual((r["status"], [t["tool"] for t in r["trace"]]), ("ok", ["search_places", "finish"]))
        self.assertEqual([m["role"] for m in sent[2]["messages"]], ["system", "user", "assistant", "tool", "user"])

    def test_http(self):
        server = ThreadingHTTPServer(("127.0.0.1", 0), app.Handler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        def send(body):
            r = urllib.request.Request(f"http://127.0.0.1:{server.server_port}/v1/ask", body, {"Content-Type": "application/json"})
            try:
                with urllib.request.urlopen(r) as x: return x.status, json.load(x)
            except urllib.error.HTTPError as e: return e.code, json.load(e)
        try:
            with mock.patch.object(gemini, "setting", lambda *a: ""):
                self.assertEqual(send(json.dumps(REQ).encode())[1]["message_code"], "NO_AI_KEY")
                self.assertEqual(send(b"{}")[0], 422); self.assertEqual(send(b"x")[0], 422)
        finally:
            server.shutdown(); server.server_close()


if __name__ == "__main__":
    unittest.main()
