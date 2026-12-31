import http.client, http.server, io, json, sys, threading, time, unittest, urllib.error, urllib.request
from datetime import datetime
from http.server import ThreadingHTTPServer
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import app, ask, events, gemini, local_ai, muse, public_places, ranking

AT = datetime(2026, 12, 28, 14, 30, tzinfo=ask.KST)
SHOPS = [{"id": "near", "name": "가까운 카페", "kind": "cafe", "lat": 37.5308, "lon": 126.9648, "address": ""},
         {"id": "far", "name": "먼 스터디카페", "kind": "study", "lat": 37.5370, "lon": 126.9648, "address": ""}]
REQ = {"text": "3시 10분 기차 전까지 작업할 곳", "lat": 37.5299, "lon": 126.9648, "fixed_minutes": None, "fixed_kind": None}
call = lambda tool, **args: {"tool": tool, "args": args, "id": "c", "raw": {}}
find = lambda **a: call("search_places", **{"kind": "work", "radius": 1000, **a})
pick = lambda *ids: call("finish", picks=[{"id": i, "reason": "가까워요"} for i in ids])


def play(*steps, req=REQ, shops=SHOPS, now=AT):
    left = iter(steps)
    return ask.ask(req, model=lambda m, t: next(left, None), search=lambda *a: shops, now=now, sky_of=lambda *a: None)


def fast(text="", before=None, event=None, shops=SHOPS, now=AT, **more):
    """앱이 하는 것처럼 앞의 답을 다음 요청에 넣는다."""
    state = {"before": {**before["intent"], "radius_m": before["radius"], "exclude_place_ids": before["excluded"]},
             "shown": [{"id": p["id"], "name": p["name"]} for p in before["picks"]]} if before else {}
    return ask.ask({**REQ, "text": text, "mode": "fast", "event": event, **state, **more}, search=lambda *a: shops, now=now, sky_of=lambda *a: None)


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

    def test_korean_numbers_and_missing_menu(self):
        import datetime, events, rules
        now = datetime.datetime(2027, 1, 5, 14, 0)
        for text, left in (("사십 분 쉴 곳", 40), ("이십오분만", 25), ("다섯 시 기차", 180), ("부족한 시간", None), ("네 시작할게", None), ("분위기 좋은 데", None)):
            self.assertEqual(rules.minutes(text, now), (None, left) if left else None, text)
        for text in ("둘 다 애니 좋아함 팝업 위주로", "데이트하러 왔어, 갈 데가 없어졌어, 팝업 추천 좀"):
            self.assertIsNone(events.asked_name(text), text)
        meal = {**SHOPS[0], "id": "밥집", "name": "동네 밥집", "kind": "restaurant", "category": "한식"}
        r = fast("근처 파스타집 추천 좀", shops=[meal])
        self.assertEqual([p["id"] for p in r["picks"]], ["밥집"])
        self.assertIn("파스타", r["note"])          # 조용히 바꾸지 않고 말한다

    def test_long_course_is_varied_and_dry(self):
        at = lambda i, name, kind, category, n: {"id": i, "name": name, "kind": kind, "category": category, "lat": 37.5299 + n / 1000, "lon": 126.9648, "address": ""}
        shops = [at("b1", "가 서점", "book", "서점", 1), at("b2", "나 서점", "book", "서점", 1.2), at("park", "큰공원", "park", "공원", 1.4), at("cafe", "앉는 카페", "cafe", "카페", 1),
                 at("stage", "춤 스테이지", "culture", "명소", 0.5), at("museum", "동네박물관", "culture", "박물관", 3)]
        course = lambda text: [p["id"] for p in fast(text, shops=shops, now=datetime(2026, 12, 29, 14, 0, tzinfo=ask.KST))["course"]["stops"]]          # 월요일이 아닌 날
        dry = course("데이트 왔는데 3시간 정도 둘러볼 곳 알려줘")
        self.assertIn("museum", dry)
        self.assertNotIn("stage", dry)                      # 5분이면 보는 것은 코스에 넣지 않는다
        self.assertLess(len({"b1", "b2"} & set(dry)), 2)       # 서점 두 곳은 지루하다
        self.assertNotIn("park", course("비 오는데 데이트 3시간 둘러볼 곳 알려줘"))

    def test_demo_sentences_pass_the_checker(self):
        import check_demo
        now, before = datetime(2027, 1, 5, 14, 0, tzinfo=ask.KST), None          # 발표하는 날
        for title, text, at, follows, checks in check_demo.STEPS:
            r = ask.ask(check_demo.request(text, at, before if follows else None, "fast"), now=now, sky_of=lambda *a: None)
            self.assertEqual([c for c in checks if not check_demo.ok(c, r, before)], [], title)
            before = before if r.get("hold") else r

    def test_closed_stop_leaves_the_rest(self):
        import check_demo
        now = datetime(2027, 1, 5, 14, 0, tzinfo=ask.KST)
        for at in (check_demo.HONGDAE, check_demo.YONGSAN, (37.5446, 127.0559)):
            first = ask.ask(check_demo.request(check_demo.DATE, at, None, "fast"), now=now, sky_of=lambda *a: None)
            stops = [p["id"] for p in first["course"]["stops"]]
            for gone in stops:
                r = ask.ask({**check_demo.request("", at, first, "fast"), "event": "closed", "target": gone}, now=now, sky_of=lambda *a: None)
                self.assertEqual(len(set(stops) - {gone} - {p["id"] for p in r["course"]["stops"]}), 0, (stops, gone))
                self.assertNotIn(gone, [p["id"] for p in r["course"]["stops"]])

    def test_course_request_is_understood_anywhere(self):
        for text in ("코스로 짜줘", "산책 코스", "동선 짜줘"):
            self.assertTrue(ask.rules.wants_course(text), text)
        for text in ("코스 요리", "코스트코", "코스프레 구경", "코스모스", "코스 말고 한 곳만", "골프 코스"):
            self.assertFalse(ask.rules.wants_course(text), text)
        for first in ("1시간 남았어", "2시간 남았어", "커피 마시자"):
            r = fast("코스로 짜줘", fast(first))
            self.assertFalse((r["note"] or "").startswith("무슨 뜻"), first)
        self.assertIn("한 곳이 알맞아요", fast("코스로 짜줘", fast("40분 남았어"))["note"])

    def test_empty_answer_says_what_to_change(self):
        r = fast("10분 남았어")
        self.assertEqual((r["picks"], r["message_code"]), ([], "NO_PICK"))
        self.assertIn("분이면 갈 수 있는 곳이 있어요", r["note"])
        self.assertEqual(fast("이거 말고 다른 거", r)["note"], r["note"])
        self.assertTrue(r["ways"])
        for way in r["ways"]:                       # 눌렀는데 또 비어 있으면 안 된다
            self.assertTrue(fast(way["say"], r)["picks"], way)
        self.assertEqual(fast("커피 1시간")["ways"], [])

    def test_several_of_the_same(self):
        self.assertEqual([ask.rules.several(t) for t in ("팝업 두 군데 보고 싶어", "전시 세 곳", "두 곳 중에 골라줘", "카페 두 곳")], [["see"] * 2, ["see"] * 3, None, None])
        import check_demo
        r = ask.ask(check_demo.request("팝업 두 군데 보고 싶어", check_demo.HONGDAE, None, "fast"), now=datetime(2027, 1, 5, 14, 0, tzinfo=ask.KST), sky_of=lambda *a: None)
        self.assertEqual([p["kind"] for p in r["course"]["stops"]], ["popup", "popup"])

    def test_adding_and_dropping_course_stops(self):
        b = {**ranking.conditions(), "kind": "coffee", "course": None}
        self.assertEqual(ask.rules.also("구경도 하고 싶어", b), ["coffee", "see"])
        self.assertEqual(ask.rules.also("밥까지", {**b, "course": ["coffee", "see"]}), ["coffee", "see", "meal"])
        for text in ("구경도 괜찮아", "밥도 먹었어", "커피도 마시자"):
            self.assertIsNone(ask.rules.also(text, b), text)
        self.assertEqual(ask.rules.also("중간에 커피", {**b, "course": ["see", "see"]}), ["see", "coffee", "see"])
        self.assertEqual(ask.rules.recourse("밥은 됐어", ["see", "meal"]), ["see"])
        self.assertEqual(ask.rules.recourse("카페는 안 갈래", ["see", "coffee", "see"]), ["see", "see"])

    def test_delays_move_the_limit(self):
        for text, want in (("기차가 30분 늦어진대", 90), ("친구가 20분 늦는대", 80), ("20분 당겨졌어", 40), ("10분 더 줄었어", 50), ("30분 연착", 90)):
            self.assertEqual(ask.rules.shifted(text, 60), want, text)

    def test_vegetarian_joins_a_meat_table(self):
        self.assertIn("비건", fast("한 명이 채식이래", fast("고깃집"))["intent"]["keywords"])

    def test_ai_cannot_misread_a_delay(self):
        before = fast("커피 40분")
        q = {**REQ, "text": "기차가 30분 늦어진대", "before": {**{k: v for k, v in before["intent"].items()}, "radius_m": before["radius"], "exclude_place_ids": []}}
        r = play(find(available_minutes=30), pick("near"), req=q)
        self.assertEqual((r["by"], r["intent"]["max_minutes"]), ("ai", 70))

    def test_seen_place_is_left_out(self):
        import check_demo
        go = lambda text, before=None: ask.ask(check_demo.request(text, (37.5446, 127.0559), before, "fast"), now=datetime(2027, 1, 5, 14, 0, tzinfo=ask.KST), sky_of=lambda *a: None)
        first = go("팝업 뭐 있어")
        self.assertIn("해리포터", " ".join(p["name"] for p in first["picks"]))
        r = go("해리포터는 봤어", first)
        self.assertTrue(r["picks"])
        self.assertNotIn("해리포터", " ".join(p["name"] for p in r["picks"]))

    def test_only_is_not_ten_thousand(self):
        for text, want in (("현금만 5천원", 5000), ("커피만 3천원", 3000), ("만 5천원", 15000), ("만오천원", 15000), ("2만 5천원", 25000), ("이만 원", 20000), ("한 만원", 10000), ("딱 만원", 10000), ("만원 이하", 10000)):
            self.assertEqual(ask.rules.budget(ask.rules.digits(text)), want, text)
        r = fast("월급날이라 비싼 거 먹자")
        self.assertEqual((r["intent"]["kind"], r["intent"]["budget_krw"]), ("meal", None))

    def test_no_course_of_closed_places(self):
        import check_demo
        for at in (check_demo.HONGDAE, check_demo.YONGSAN, (37.5446, 127.0559)):
            for hour in (7, 21, 23, 2):
                r = ask.ask(check_demo.request("데이트 코스 3시간", at, None, "fast"), now=datetime(2027, 1, 5, hour, 30, tzinfo=ask.KST), sky_of=lambda *a: None)
                self.assertFalse([p["name"] for p in (r["course"] or {"stops": []})["stops"] if p["likely_closed"]], (at, hour))
                self.assertEqual("골랐어요" in (r["note"] or ""), bool(r["picks"]) and not r["course"], (at, hour, r["note"]))
                self.assertTrue(r["picks"] or r["course"] or r["ways"], (at, hour))

    def test_talking_about_the_list(self):
        cafe = fast("커피")
        for text, want in (("1번은?", "카페"), ("거기 실내야?", "실내"), ("그거 맛있어?", "자료에 없어요"), ("사람 많아?", "자료에 없어요")):
            r = fast(text, cafe)
            self.assertTrue(r["hold"], text)
            self.assertIn(want, r["note"], text)
        self.assertFalse(fast("사람 너무 많아", cafe)["hold"])          # 묻는 말이 아니다
        self.assertTrue(fast("취소", cafe)["stop"])
        self.assertTrue(fast("출발", cafe)["go"])
        self.assertFalse(fast("책 볼 데", cafe)["hold"])
        self.assertEqual(fast("첫 번째가 좋겠다", cafe)["go"], cafe["picks"][0]["id"])
        self.assertIn(cafe["picks"][0]["id"], fast("거기 말고", cafe)["excluded"])
        self.assertIn(cafe["picks"][0]["id"], fast("다음은?", cafe)["excluded"])
        import check_demo
        go = lambda text, before=None: ask.ask(check_demo.request(text, check_demo.HONGDAE, before, "fast"), now=datetime(2027, 1, 5, 14, 0, tzinfo=ask.KST), sky_of=lambda *a: None)
        self.assertTrue(go("다 봤어 다음은", go("데이트 코스 3시간"))["next"])

    def test_either_or_and_spans(self):
        import food
        self.assertEqual([food.avoided(x)[0] for x in ("한식 아니면 일식", "해산물만 아니면 돼")], [[], ["해산물"]])
        words = fast("한식 아니면 일식")["intent"]["keywords"]
        self.assertTrue({"한식", "일식"} <= set(words), words)
        self.assertEqual(fast("햄버거 빨리 먹고 갈래 30분")["intent"]["keywords"], ["버거"])
        r = fast("저녁 6시부터 9시까지 구경")
        self.assertEqual(r["intent"]["max_minutes"], 180)
        self.assertIn("6시쯤 다시 찾으면", r["note"])

    def test_long_talks(self):
        """사람이 읽고 확인한 대화 묶음(talks.json). 규칙을 고친 뒤 앞서 되던 말이 틀어지지 않았는지 본다."""
        import check_demo
        spots = {"홍대": check_demo.HONGDAE, "용산": check_demo.YONGSAN, "성수": (37.5446, 127.0559)}
        now = datetime(2027, 1, 5, 14, 0, tzinfo=ask.KST)
        for talk in json.loads((Path(__file__).parent / "talks.json").read_text(encoding="utf-8")):
            before, focus = None, None
            for turn in talk["turns"]:
                request = check_demo.request(turn["text"], spots[talk["at"]], before, "fast")
                r = ask.ask({**request, "target": focus} if focus else request, now=now, sky_of=lambda *a: None)
                where = f"{talk['turns'][0]['text']} … {turn['text']}"
                self.assertEqual(bool(r["hold"]), "hold" in turn, where)
                if r["hold"]:
                    self.assertEqual({k for k in ("go", "next", "stop") if r.get(k)}, {k for k in ("go", "next", "stop") if k in turn}, where)
                    focus = r.get("about") or r.get("go") or focus
                    continue
                got = {k: r["intent"][k] or None for k in ("kind", "max_minutes", "budget_krw", "course", "avoid", "quiet")}
                self.assertEqual({**got, "menu": (r["intent"]["keywords"] or [None])[0]}, {k: turn.get(k) for k in (*got, "menu")}, where)
                before = r
                focus = focus if focus in [p["id"] for p in check_demo.places(r)] else None

    def test_only_the_last_stop_changes(self):
        import check_demo
        go = lambda text, before=None: ask.ask(check_demo.request(text, (37.5446, 127.0559), before, "fast"), now=datetime(2027, 1, 5, 14, 0, tzinfo=ask.KST), sky_of=lambda *a: None)
        first = go("데이트 3시간 팝업 카페 밥")
        r = go("마지막은 다른 데로", first)
        a, b = ([p["id"] for p in x["course"]["stops"]] for x in (first, r))
        self.assertEqual(a[:2], b[:2])
        self.assertNotEqual(a[2], b[2])

    def test_stay_in_hours(self):
        for text, stay in (("최소 1시간 반은 있을래", 90), ("적어도 두 시간 작업", 120), ("최소 30분은 있을래", 30)):
            c = fast(text)["intent"]
            self.assertEqual((c["minimum_stay"], c["max_minutes"]), (stay, None), text)
        self.assertEqual(fast("5분은 너무 멀어", fast("커피 2시간"))["intent"]["max_minutes"], 120)

    def test_time_map_survives_a_broken_model(self):
        import time_map
        now = datetime(2027, 1, 5, 14, 0, tzinfo=ask.KST)
        c = {**ranking.conditions(kind="coffee"), "max_minutes": 60}
        with mock.patch.object(time_map.ask, "ai_ready", lambda: True), mock.patch.object(time_map.ask, "ask", side_effect=KeyError("펑")), mock.patch("traceback.print_exc"):
            r = time_map.recommend({**REQ, "mode": "ai"}, SHOPS, c, 10, now, None, (REQ["lat"], REQ["lon"]), None)
        self.assertEqual(r["by"], "rules")
        self.assertTrue(r["ids"])

    def test_diets(self):
        import food
        for text, want in (("글루텐프리", ["밀가루"]), ("채소만 먹어", ["고기", "해산물"]), ("할랄", ["돼지고기"]), ("비건 말고 고기", [])):
            self.assertEqual([n for n in food.avoided(text)[0] if n in food.FOODS], want, text)

    def test_dear_places_are_fine(self):
        self.assertIsNone(fast("좀 비싼 데도 돼")["intent"]["budget_krw"])
        self.assertTrue(fast("너무 비싸")["intent"]["budget_krw"])

    def test_where_i_am_is_not_what_i_want(self):
        for text in ("라이즈호텔 근처인데 두 시간", "병원에서 나왔는데 배고파", "약국 앞이야 카페"):
            self.assertNotEqual(fast(text)["message_code"], "NOT_COVERED", text)
        for text in ("근처 약국", "호텔 찾아줘", "화장실 급해"):
            self.assertEqual(fast(text)["message_code"], "NOT_COVERED", text)
        r = fast("40분 뒤에 영화")
        self.assertEqual((r["intent"]["max_minutes"], r["intent"]["keywords"]), (40, []))
        self.assertEqual(fast("영화 보고 싶어")["intent"]["keywords"][0], "영화관")

    def test_another_neighbourhood(self):
        import areas
        for text, want in (("성수에서 2시간 놀래", "성수역"), ("홍대 카페", "홍대입구역"), ("신촌으로 가자", "신촌역"), ("친구가 강남에서 오는 중", None), ("서울대입구까지 가야 해", None), ("잠실 사는 친구랑 밥", None), ("성수기라 붐벼", None)):
            self.assertEqual(areas.named(text), want, text)
        r = fast("성수에서 2시간 놀래")
        self.assertEqual((r["elsewhere"]["name"], r["intent"]["max_minutes"]), ("성수역", 120))
        self.assertIsNone(fast("용산에서 2시간 놀래")["elsewhere"])            # 이미 거기다

    def test_shop_name_alone(self):
        shops = SHOPS + [{"id": "kfc", "name": "KFC 용산점", "kind": "restaurant", "category": "치킨", "lat": 37.5310, "lon": 126.9648, "address": ""}]
        r = fast("KFC", shops=shops)
        self.assertEqual(([p["id"] for p in r["picks"]], r["intent"]["keywords"], r["note"]), (["kfc"], ["KFC"], None))

    def test_a_little_english(self):
        r = fast("I'm hungry, no meat, 1 hour")
        self.assertEqual((r["intent"]["kind"], r["intent"]["avoid"], r["intent"]["max_minutes"]), ("meal", ["고기"], 60))
        self.assertEqual(ask.rules.english("KFC 가자"), "KFC 가자")

    def test_each_stop_has_its_own_menu(self):
        import check_demo
        go = lambda text, before=None: ask.ask(check_demo.request(text, check_demo.HONGDAE, before, "fast"), now=datetime(2027, 1, 5, 14, 0, tzinfo=ask.KST), sky_of=lambda *a: None)
        r = go("팝업 보고 파스타")
        self.assertEqual(r["course"]["stops"][0]["kind"], "popup")
        self.assertIn("파스타", r["course"]["stops"][1]["name"] + (r["course"]["stops"][1]["category"] or ""))
        r = go("구경은 됐어", r)
        self.assertEqual((r["intent"]["kind"], r["intent"]["keywords"]), ("meal", ["파스타"]))
        r = go("커피 마시고 우주인밥상")          # 없는 말이 섞여도 멈추지 않는다
        self.assertTrue(r["picks"] or r["course"])
        self.assertEqual(ask.course.split_words(["see", "meal"], ["미술관", "초밥"]), {"see": ["미술관"], "meal": ["초밥"]})

    def test_ai_forgets_the_menu(self):
        at = lambda i, name, kind, category, n: {"id": i, "name": name, "kind": kind, "category": category, "lat": 37.5299 + n / 1000, "lon": 126.9648, "address": ""}
        shops = SHOPS + [at("soup", "국밥명가", "restaurant", "국/탕/찌개류", 1), at("pasta", "파스타집", "restaurant", "파스타/스테이크", 3)]
        r = play(call("plan_course", first="coffee", second="meal"), call("finish", course_id="course1"), req={**REQ, "text": "커피 마시고 파스타 먹자"}, shops=shops)
        self.assertEqual((r["by"], [p["id"] for p in r["course"]["stops"]]), ("ai", ["near", "pasta"]))

    def test_remarks_keep_the_list(self):
        """화면에는 AI가 고른 목록이 있을 수 있다. 목록을 바꿀 말이 아니면 hold를 붙이고, 그 목록의 가게로 답한다."""
        import check_demo
        at, now = check_demo.HONGDAE, datetime(2027, 1, 5, 14, 0, tzinfo=ask.KST)
        first = ask.ask(check_demo.request("팝업", at, None, "fast"), now=now, sky_of=lambda *a: None)
        shown = [{"id": "ev-hd-sugar", "name": "슈가슈가룬 팝업"}, {"id": "ev-hd-sanx", "name": "산엑스 유니버스 팝업"}]
        ids = {p["id"] for p in ask.events.load()}
        shown = [{**p, "id": next(i for i in ids if i.endswith(p["id"][3:]))} for p in shown]
        go = lambda text, **more: ask.ask({**check_demo.request(text, at, first, "ai"), "shown": shown, **more}, model=lambda *a: self.fail("AI를 부르면 안 된다"), now=now, sky_of=lambda *a: None)
        r = go("두 번째 거 언제까지야?")
        self.assertEqual((r["hold"], r["about"]), (True, shown[1]["id"]))
        self.assertIn("1월 10일까지", r["note"])
        self.assertIn("산엑스", go("거기 어디야?", target=shown[1]["id"])["note"])
        self.assertEqual(go("거기로 할게", target=shown[1]["id"])["go"], shown[1]["id"])
        self.assertEqual(go("첫 번째로 할게")["go"], shown[0]["id"])
        self.assertIsNone(go("여기로 할게")["go"])                    # 어디인지 모르면 되묻는다
        self.assertTrue(go("고마워")["hold"])
        self.assertIn("돌아갈 시각을 아직 몰라요", go("몇 시까지 돌아가야 해?")["note"])
        self.assertIn(shown[1]["id"], ask.ask({**check_demo.request("거기 문 닫았대", at, first, "fast"), "shown": shown, "target": shown[1]["id"]}, now=now, sky_of=lambda *a: None)["excluded"])
        self.assertTrue(fast("ㅁㄴㅇㄹ", fast("커피"))["hold"])
        self.assertFalse(fast("더 가까운 데", fast("커피"))["hold"])

    def test_unexpected_error_does_not_stop_the_app(self):
        real = ask.rules.read
        def broken(text, *more):
            if "펑" in text: raise KeyError("없는 것")
            return real(text, *more)
        first = fast("커피")
        go = lambda **more: ask.ask({**REQ, "mode": "fast", **more}, search=lambda *a: SHOPS, sky_of=lambda *a: None)
        with mock.patch.object(ask.rules, "read", broken), mock.patch("traceback.print_exc"):
            self.assertEqual(go(text="펑")["status"], "ok")
            r = go(text="펑", before={**first["intent"], "radius_m": 1000, "exclude_place_ids": []}, shown=[{"id": "near", "name": "가까운 카페"}])
            self.assertTrue(r["hold"])
            self.assertIn("처리하지 못했어요", r["note"])
            with self.assertRaises(KeyError):           # 시험에서는 드러난다
                fast("펑")

    def test_polite_refusals(self):
        for text in ("고기는 안 드셔", "엄마가 고기를 못 드세요", "고기 안 좋아해"):
            self.assertIn("고기", fast(text)["intent"]["avoid"], text)

    def test_questions_about_what_is_shown(self):
        import check_demo
        go = lambda text, before=None: ask.ask(check_demo.request(text, check_demo.HONGDAE, before, "fast"), now=datetime(2027, 1, 5, 14, 0, tzinfo=ask.KST), sky_of=lambda *a: None)
        first = go("캐릭터 팝업")
        second = first["picks"][1]
        for text, want in (("두 번째 거 언제까지야", second["until"]), ("두 번째는 얼마나 걸려?", f"{second['walk_minutes']}분"), ("두 번째는 어디야", second["address"]), ("입장료 얼마야", "자료에 없어요")):
            r = go(text, first)
            self.assertIn(want, r["note"], text)
            self.assertEqual(([p["id"] for p in r["picks"]], r["intent"]), ([p["id"] for p in first["picks"]], first["intent"]), text)       # 목록과 조건은 그대로
        shown = [{"id": "a", "name": "가나다 카페"}]
        for text in ("예약 없이 가는 데", "5시까지 있을 수 있는 데", "스벅 몇 시까지 해", "어디 갈까 40분"):
            self.assertIsNone(ask.rules.question(text, shown), text)

    def test_harsh_weather_means_inside(self):
        for text in ("너무 추워", "더워 죽겠다", "미세먼지 심해"):
            self.assertIn("야외", fast(text)["intent"]["avoid"], text)
        self.assertNotIn("야외", fast("덮밥 먹을래")["intent"]["avoid"])

    def test_no_buffet_in_a_hurry(self):
        buffet = [{"id": "b", "name": "애슐리퀸즈 용산점", "kind": "restaurant", "category": "뷔페", "lat": 37.5301, "lon": 126.9648, "address": ""}]
        self.assertEqual(fast("밥 30분", shops=buffet)["picks"], [])
        self.assertTrue(fast("밥 1시간 반", shops=buffet)["picks"])

    def test_food_someone_cannot_eat(self):
        """못 먹는다고 한 음식을 파는 곳이 나오면 안 된다. 이어지는 말에서도 지킨다."""
        import check_demo, food
        now, at = datetime(2027, 1, 5, 12, 30, tzinfo=ask.KST), check_demo.HONGDAE
        go = lambda text, before=None: ask.ask(check_demo.request(text, at, before, "fast"), now=now, sky_of=lambda *a: None)
        for text, names in (("해산물 못 먹어 밥 먹을 곳", ["해산물"]), ("회 싫어 저녁 먹을 데", ["해산물"]), ("돼지고기 안 먹어 점심", ["돼지고기"]), ("새우 알레르기 있어 점심", ["해산물"]),
                            ("고기 말고 가벼운 거", ["고기"]), ("매운 거 못 먹어 점심", ["매운 음식"]), ("비건 식당", ["고기", "해산물"]),
                            ("치킨이나 피자 말고", ["닭고기", "피자"]), ("고기랑 회 빼고 점심", ["고기", "해산물"]), ("아무거나 해산물만 아니면 돼", ["해산물"]), ("임산부라 날것 못 먹어", ["해산물"])):
            r = go(text)
            self.assertEqual((r["intent"]["avoid"], r["intent"]["kind"]), (names, "meal"), text)
            self.assertTrue(r["picks"] or "비건" in text, text)
            for later in (r, go("더 가까운 데", r), go("여기 문 닫았어", r)):
                self.assertEqual(later["intent"]["avoid"], names, text)
                for p in later["picks"]:
                    self.assertIsNone(food.pattern(names).search(f"{p['name']} {p['category']}"), (text, p["name"]))
        self.assertIn("확인", go("새우 알레르기 있어 점심")["note"])
        self.assertIn("확인", go("돼지고기 안 먹어 점심")["note"])
        self.assertEqual(go("초밥 먹고 싶어졌어", go("해산물 말고 점심"))["intent"]["avoid"], [])
        for text in ("점심 못 먹었어", "라멘 못 먹어봤어 먹고 싶다", "회의가 별로 안 남았어", "고기 먹은 지 오래됐어"):
            self.assertEqual(food.avoided(text)[0], [], text)

    def test_places_someone_said_no_to(self):
        """싫다고 한 가게나 장소 종류가 나오면 안 된다."""
        import check_demo, food
        now, at = datetime(2027, 1, 5, 12, 30, tzinfo=ask.KST), check_demo.YONGSAN
        go = lambda text, before=None: ask.ask(check_demo.request(text, at, before, "fast"), now=now, sky_of=lambda *a: None)
        for text, names, kind in (("스타벅스 말고 카페", ["스타벅스"], "coffee"), ("프랜차이즈 말고 카페", ["체인점"], "coffee"), ("빵 안 먹어 카페", ["빵"], "coffee"), ("햄버거 말고 간단한 거", ["버거"], "meal"),
                                  ("팝업 말고 구경할 데", ["팝업"], "see"), ("전시 말고 구경할 거", ["전시"], "see"), ("공원 말고 산책할 데", ["공원"], "see"), ("뷔페 말고 점심", ["뷔페"], "meal")):
            r = go(text)
            self.assertEqual((r["intent"]["avoid"], r["intent"]["kind"]), (names, kind), text)
            self.assertTrue(r["picks"], text)
            for later in (r, go("다른 데 보여줘", r)):
                self.assertEqual([p["name"] for p in later["picks"] if food.blocker(names)(p)], [], text)
        self.assertEqual(go("스타벅스 갈래", go("스타벅스 말고 카페"))["intent"]["avoid"], [])
        for text, budget in (("둘이서 2만원 저녁", 10000), ("네 명이 인당 2만원 저녁", 20000), ("점심 만 원", 10000)):
            self.assertEqual(go(text)["intent"]["budget_krw"], budget, text)

    def test_long_talk_keeps_what_was_said(self):
        import check_demo
        now, at = datetime(2027, 1, 5, 12, 0, tzinfo=ask.KST), (37.4979, 127.0276)
        go = lambda text, before=None, at=at: ask.ask(check_demo.request(text, at, before, "fast"), now=now, sky_of=lambda *a: None)
        first = go("데이트 3시간 코스")
        eaten = go("밥은 먹었어", first)
        self.assertEqual((first["intent"]["course"], eaten["intent"]["course"]), (["see", "meal", "coffee"], ["see", "coffee"]))
        cafe = go("카페부터 가자", eaten)
        self.assertEqual(cafe["intent"]["course"], ["coffee", "see"])
        self.assertEqual(go("마지막은 전시로", cafe)["intent"]["course"], ["coffee", "see"])
        dry = go("더 가까운 데", go("비 온다", cafe))                    # 비가 온다는 말은 다음 말에서도 지킨다
        self.assertEqual([p["name"] for p in check_demo.places(dry) if p["kind"] in ("park", "market")], [])
        self.assertIn("야외", dry["intent"]["avoid"])
        self.assertNotIn("야외", go("비 그쳤어", dry)["intent"]["avoid"])
        clean = go("처음부터 다시", dry)
        self.assertEqual((clean["intent"]["avoid"], clean["intent"]["max_minutes"], clean["changes"]), ([], None, ["앞의 조건을 모두 지웠어요"]))
        self.assertEqual(go("밥 먹었어 이제 뭐해", go("점심 먹을 곳"))["intent"]["kind"], "see")
        popup = go("팝업 보여줘", at=check_demo.HONGDAE)
        seen = {p["id"] for p in popup["picks"]}
        self.assertEqual(seen & {p["id"] for p in go("이거 말고 다른 팝업", popup, check_demo.HONGDAE)["picks"]}, set())
        self.assertIn(popup["picks"][1]["name"], go("2번으로 할게", popup, check_demo.HONGDAE)["note"])
        self.assertIn("좋은 시간", go("고마워!", popup, check_demo.HONGDAE)["note"])

    def test_every_exclusion_can_be_lifted(self):
        """앱은 조건을 풀 때 "OO도 괜찮아"를 보낸다. 모든 이름에서 통해야 한다."""
        import food
        for name in food.LABELS:
            self.assertEqual(food.lifted(f"{name}도 괜찮아", [name])[0], [name], name)
        before = {"intent": {**fast("점심")["intent"], "kind": "meal", "avoid": ["스타벅스", "해산물"]}, "radius": 1000, "excluded": [], "picks": []}
        r = fast("스타벅스도 괜찮아", before)
        self.assertEqual((r["intent"]["avoid"], r["intent"]["kind"], r["intent"]["keywords"]), (["해산물"], "meal", []))

    def test_ai_may_only_say_what_we_know(self):
        """금지어로 막지 못하는 지어낸 말. 아는 낱말로만 된 문장이 아니면 코드가 쓴 설명으로 바꾼다."""
        import wording
        facts = ["리얼스터디카페용산역점", "독서실/스터디 카페"]
        for text in ("걸어서 5분 거리의 스터디카페라 작업하기 좋아요", "가까워서 바로 갈 수 있어요", "1시간 반 동안 머물며 공부하기 좋아요", "기차 시간까지 충분히 머물 수 있어요", "리얼스터디카페용산역점은 집중해서 작업하기에 알맞아요",
                     "비를 피해 실내에서 둘러보기 좋아요", "책을 읽으며 쉬기 좋은 카페입니다", "점심 먹기 좋은 가까운 식당이에요"):
            self.assertTrue(wording.only_known(text, facts), text)
        for text in ("평점 4.9로 최고예요", "24시간 영업하고 콘센트가 많아요", "김수현이 다녀간 집", "<b>좋아요</b>", "무료 주차 3시간", "가성비 좋은 식당", "미슐랭에 나온 곳", "뷰가 좋은 카페", "직원이 친절해요", "예약 없이 갈 수 있어요",
                     "24시 카페예요", "사람이 적은 곳", "할인 중이에요"):
            self.assertFalse(wording.only_known(text, facts), text)

    def test_stubborn_ai_does_not_replace_the_course(self):
        import check_demo
        steps = iter([call("search_places", kind="coffee", radius=1000)] + [None] * 9)
        seen = []

        def model(messages, left):
            if not seen:
                seen.append(1)
                return next(steps)
            found = [m for m in messages if m["role"] == "tool" and m["content"].get("places")]
            seen.append(1)
            return call("finish", picks=[{"id": found[0]["content"]["places"][0]["id"], "reason": f"좋아요{' ' * len(seen)}"}])

        r = ask.ask(check_demo.request(check_demo.DATE, check_demo.HONGDAE, None, "ai"), model=model, now=datetime(2027, 1, 5, 14, 0, tzinfo=ask.KST), sky_of=lambda *a: None)
        self.assertEqual(len((r["course"] or {"stops": []})["stops"]), 3, r["trace"])

    def test_sentences_without_spaces(self):
        import rules
        now = datetime(2026, 12, 28, 14, 30)
        for text, kind, left in (("점심은먹었으니구경할곳", "see", None), ("동생학원끝날때까지한시간때워야해", "any", 60), ("일이빨리끝나서두시간비었어", "any", 120), ("회식끝나고혼자커피ㅠㅠ", "coffee", None)):
            c, _ = rules.read(rules.respace(text), ranking.conditions(), (), now)
            self.assertEqual((c["kind"], c["max_minutes"]), (kind, left), text)
        for text in ("여자친구랑 데이트 왔는데 예약한 곳이 닫았어", "부족한 시간", "리얼스터디카페용산역점 말고"):
            self.assertEqual(rules.respace(text), text)

    def test_live_reading(self):
        for text, said in (("1시간 반 작업할 곳", "1시간 30분 · 작업"), ("스타벅스 말고 카페", "카페 · 스타벅스 빼기"), ("데이트 3시간 코스 애니 좋아해", "애니 취향"), ("비 와 구경할 데", "실내 위주"), ("안녕", "")):
            r = ask.understand(text)
            self.assertIn(said, r["summary"], text)
            self.assertEqual(r["understood"], bool(said), text)
        for wrong in ("", None, 3, "가" * 301):
            with self.assertRaises(ask.InvalidRequest):
                ask.understand(wrong)

    def test_retry_with_other_kind(self):
        r = play(find(kind="meal"), find(kind="coffee"), pick("near"))
        self.assertEqual([t["count"] for t in r["trace"]], [0, 1, 1])          # 스터디카페는 카페로 보지 않는다

    def test_time_never_grows_and_far_place_is_dropped(self):
        r = play(find(available_minutes=200), pick("far"), pick("near"), req={**REQ, "fixed_minutes": 30})
        self.assertEqual((r["intent"]["max_minutes"], [p["id"] for p in r["picks"]]), (30, ["near"]))
        r = play(find(), find(available_minutes=30, radius=500), pick("far"))
        self.assertNotIn("far", [p["id"] for p in r["picks"]])

    def test_made_up_place_is_rejected(self):
        r = play(find(), pick("없는 곳"))
        self.assertEqual((r["by"], r["message_code"], r["trace"][-1]["result"]), ("rules", "NO_PICK", "error"))

    def test_user_choice_is_kept(self):
        r = play(find(kind="coffee"), find(kind="work"), pick("near"), req={**REQ, "fixed_kind": "work"})
        self.assertEqual((r["trace"][0]["result"], r["intent"]["kind"]), ("ok", "work"))

    def test_failures_let_app_continue(self):
        def down(*a): raise TimeoutError
        def closed(*a): raise public_places.PlacesError("NO_KEY", "")
        with mock.patch("builtins.print"):
            r = ask.ask(REQ, model=down, search=lambda *a: SHOPS, now=AT, sky_of=lambda *a: None)
            self.assertEqual((r["status"], r["by"], r["message_code"], r["intent"]["max_minutes"]), ("ok", "rules", "AI_ERROR", 40))      # AI가 멈춰도 추천은 나온다
            self.assertEqual(ask.ask(REQ, search=closed, now=AT)["message_code"], "NO_KEY")
        with mock.patch.object(gemini, "setting", lambda *a: ""):
            r = ask.ask(REQ, search=lambda *a: SHOPS, now=AT, sky_of=lambda *a: None)
            self.assertEqual((r["message_code"], r["by"], r["ai_ready"], bool(r["picks"])), ("NO_AI_KEY", "rules", False, True))

    def test_gemini_format_and_one_retry(self):
        c = {"id": "1", "type": "function", "function": {"name": "finish", "arguments": "{\"picks\": []}"}, "extra_content": {"google": {"thought_signature": "s"}}}
        sent = []
        def post(body, timeout):
            sent.append(body)
            if len(sent) == 1:
                raise urllib.error.HTTPError("", 503, "busy", {}, io.BytesIO())
            return {"choices": [{"message": {"content": None, "tool_calls": [c, c]}}]}
        step = gemini.make_model("s", ask.SPECS, post)([{"role": "user", "content": "q"}], 10)
        self.assertEqual([b["model"] for b in sent], list(gemini.MODELS[:2]))        # 붐비면 다음 모델로
        self.assertEqual((len(sent), step["tool"], step["raw"]["tool_calls"]), (2, "finish", [c]))

    def test_ollama_two_turns(self):
        calls = [("search_places", {"kind": "work", "radius": 1000}), None, ("finish", {"picks": [{"id": "near", "reason": "가까워요"}]})]
        sent = []
        def post(body, timeout):
            sent.append(json.loads(json.dumps(body)))
            c = calls[len(sent) - 1]
            return {"message": {"role": "assistant", "content": "", **({"tool_calls": [{"function": {"name": c[0], "arguments": c[1]}}]} if c else {})}}
        r = ask.ask(REQ, model=local_ai.make_model(ask.SYSTEM, ask.SPECS, post), search=lambda *a: SHOPS, now=AT, sky_of=lambda *a: None)
        self.assertEqual((r["status"], [t["tool"] for t in r["trace"]]), ("ok", ["search_places", "finish"]))
        self.assertEqual([m["role"] for m in sent[2]["messages"]], ["system", "user", "assistant", "tool", "user"])

    def test_everyday_sentences(self):
        """상황 문장 110개. 뒤의 70개는 규칙을 만든 뒤에 처음 써 본 문장이다(처음에는 56개를 맞혔다)."""
        now = datetime(2026, 12, 29, 15, 0)
        for case in json.loads((Path(__file__).parent / "sentences.json").read_text(encoding="utf-8")):
            c, _ = ask.rules.understand(case["text"], ranking.conditions(**case["base"]), now)
            for name, want in case["want"].items():
                if name in ("has", "hasnt"):
                    self.assertEqual(any(want in k for k in c["keywords"]), name == "has", case["text"])
                else:
                    self.assertIn(c[name], want if isinstance(want, list) else [want], (case["text"], name))

    def test_situation_keeps_changing(self):
        shops = SHOPS + [{"id": "soup", "name": "국밥명가", "kind": "restaurant", "category": "국/탕/찌개류", "lat": 37.5310, "lon": 126.9648, "address": ""},
                         {"id": "park", "name": "앞공원", "kind": "park", "category": "공원", "lat": 37.5302, "lon": 126.9648, "address": ""}]
        a = fast("1시간 반 작업할 곳", shops=shops)
        self.assertEqual((a["changes"], {p["id"] for p in a["picks"]}, a["by"]), ([], {"near", "far"}, "rules"))
        first, second = a["picks"][0], a["picks"][1]
        b = fast(before=a, event="closed", shops=shops)
        self.assertEqual((b["picks"][0]["id"], b["excluded"]), (second["id"], [first["id"]]))
        self.assertEqual(b["changes"], [f"{first['name']} 제외", f"1순위 {first['name']} → {second['name']}"])
        c = fast(before=b, event="less_time", shops=shops)
        self.assertEqual((c["intent"]["max_minutes"], c["excluded"], c["changes"][0]), (70, b["excluded"], "남은 시간 1시간 30분 → 1시간 10분"))
        d = fast("배고파졌어 국밥", before=c, shops=shops)
        self.assertEqual((d["picks"][0]["id"], d["intent"]["max_minutes"], d["changes"][:2]), ("soup", 70, ["작업 → 식사", "‘국밥’ 찾기"]))
        e = fast(before=a, event="closed", target=second["id"], shops=shops)
        self.assertEqual(e["excluded"], [second["id"]])
        sunny, rainy = fast("구경할 곳", shops=shops), fast("구경할 곳", shops=shops)
        r = fast(before=rainy, event="rain", shops=shops)
        self.assertEqual((sunny["picks"][0]["id"], r["radius"], r["changes"][0]), ("park", 500, "비가 와서 야외는 뒤로"))

    def test_time_that_passed_is_told(self):
        a = fast("1시간 작업")
        a["intent"]["max_minutes"] = 45
        self.assertIn("15분 지나서 남은 시간 45분", fast(before=a, event="other", spent_minutes=15)["changes"])

    def test_ai_follow_up(self):
        a = fast("1시간 반 작업할 곳")
        told = []
        steps = iter([find(exclude_ids=["near", "없는 id"]), pick("far")])
        def model(messages, left):
            told.append(messages[0]["content"])
            return next(steps, None)
        r = ask.ask({**REQ, "text": "가까운 카페는 싫어졌어", "before": {**a["intent"], "radius_m": a["radius"], "exclude_place_ids": []},
                     "shown": [{"id": "near", "name": "가까운 카페"}]}, model=model, search=lambda *x: SHOPS, now=AT, sky_of=lambda *x: None)
        self.assertEqual((r["by"], r["intent"]["max_minutes"], r["excluded"], r["picks"][0]["id"]), ("ai", 90, ["near"], "far"))     # 말하지 않은 시간은 그대로다
        self.assertIn("max_minutes=90", told[0]); self.assertIn("near", told[0])

    def test_button_is_not_reinterpreted_by_ai(self):
        a = fast("1시간 작업")
        state = {"before": {**a["intent"], "radius_m": 1000, "exclude_place_ids": []}, "shown": [{"id": "near", "name": "가까운 카페"}]}
        r = play(find(available_minutes=200), pick("near"), pick("far"), req={**REQ, "text": "", "event": "closed", **state})
        self.assertEqual((r["intent"]["max_minutes"], r["excluded"], [t["result"] for t in r["trace"]], r["picks"][0]["id"]), (60, ["near"], ["ok", "error", "ok"], "far"))

    def test_app_sends_only_what_server_accepts(self):
        """AgentPicks.swift가 보내는 필드 이름과 서버가 받는 이름이 같은지. 앱은 값이 없는 조건을 아예 빼고 보낸다."""
        import re
        source = (Path(__file__).resolve().parents[2] / "AgentPicks.swift").read_text(encoding="utf-8")
        snake = lambda name: re.sub("([A-Z])", lambda m: "_" + m[1].lower(), name)
        block = source[source.index("private struct Body"):source.index("private static func send")]
        keys = {snake(k.strip()) for k in re.search(r"case (text, lat.*)", block)[1].split(",")}
        self.assertEqual(keys, ask.NEEDED | ask.OPTIONAL)
        before = {snake(k) for k in re.findall(r"let (\w+):", block[block.index("struct Before"):block.index("struct Shown")])}
        self.assertEqual(before, set(ranking.conditions()))
        events = {snake(e.strip()) for e in re.search(r"case (closed, other.*)", source)[1].split(",")} | set(re.findall(r'case lessTime = "(\w+)"', source))
        self.assertEqual(events, set(ask.EVENTS))
        reply = fast("40분 카페")
        wanted = lambda name: {snake(k) for k in re.findall(r"let (\w+): (?!.*\?)", source[source.index(f"struct {name}: Decodable"):].split("\n    }")[0])}
        self.assertLessEqual(wanted("Intent"), set(reply["intent"]))
        self.assertLessEqual(wanted("Pick"), {k for k, v in reply["picks"][0].items() if v is not None})
        small = {"kind": "work", "quiet": False, "excludes_cafe": False, "radius_m": 1000, "keywords": [], "exclude_place_ids": []}
        self.assertEqual(ask.ask({**REQ, "text": "", "mode": "fast", "event": "refresh", "before": small}, search=lambda *a: SHOPS, now=AT, sky_of=lambda *a: None)["status"], "ok")

    def test_wrong_reasons_are_rewritten(self):
        say = lambda i, reason: play(find(), call("finish", picks=[{"id": i, "reason": reason}]), req={**REQ, "text": "2시간 작업할 곳"})["picks"][0]
        near, far = say("near", "x"), say("far", "x")
        self.assertEqual(say("near", f"걸어서 {near['walk_minutes']}분이라 금방 가요")["reason"], f"걸어서 {near['walk_minutes']}분이라 금방 가요")
        self.assertNotIn("99분", say("near", "걸어서 99분이에요")["reason"])
        self.assertNotIn("5시간", say("near", "5시간 있을 수 있어요")["reason"])
        self.assertNotIn("가까", say("far", "아주 가까워서 좋아요")["reason"])
        self.assertGreater(far["walk_minutes"], 8)

    def test_from_where_i_am(self):
        """먼 가게 앞에서 닫힌 것을 알면, 거기서 다음 곳까지와 출발점까지 돌아가는 길로 계산한다."""
        beside = {"id": "beside", "name": "옆 스터디카페", "kind": "study", "lat": 37.5372, "lon": 126.9648, "address": ""}
        shops = SHOPS + [beside]
        a = fast("2시간 작업할 곳", shops=shops)
        far = SHOPS[1]
        b = fast(before=a, event="closed", target="far", here={"lat": far["lat"], "lon": far["lon"], "name": far["name"]}, shops=shops)
        top = b["picks"][0]
        self.assertEqual((top["id"], top["walk_minutes"], b["changes"][0]), ("beside", 1, "먼 스터디카페 앞에서부터 다시 찾기"))
        self.assertGreater(top["back_minutes"], 12)
        self.assertEqual(top["stay_minutes"], 120 - 1 - top["back_minutes"] - 7)
        with self.assertRaises(ask.InvalidRequest):
            fast("카페", here={"lat": 35.1, "lon": 129.0, "name": "부산"})

    def test_course(self):
        shops = SHOPS + [{"id": "soup", "name": "국밥명가", "kind": "restaurant", "category": "국/탕/찌개류", "lat": 37.5310, "lon": 126.9648, "address": ""},
                         {"id": "rice", "name": "백반명가", "kind": "restaurant", "category": "백반/한정식", "lat": 37.5312, "lon": 126.9648, "address": ""}]
        a = fast("두 시간 동안 밥 먹고 카페까지", shops=shops)
        stops = a["course"]["stops"]
        self.assertEqual((a["picks"], [p["kind"] for p in stops], a["intent"]["course"]), ([], ["restaurant", "cafe"], ["meal", "coffee"]))
        self.assertLessEqual(a["course"]["total_minutes"], 120)
        self.assertEqual(a["course"]["total_minutes"], sum(p["walk_minutes"] + p["stay_minutes"] for p in stops) + stops[1]["back_minutes"] + 7)
        b = ask.ask({**REQ, "text": "", "mode": "fast", "event": "closed", "before": {**a["intent"], "exclude_place_ids": []}, "shown": [{"id": p["id"], "name": p["name"]} for p in stops]},
                    search=lambda *x: shops, now=AT, sky_of=lambda *x: None)
        self.assertNotEqual(b["course"]["stops"][0]["id"], stops[0]["id"])        # 닫힌 곳만 바꿔 코스를 다시 짠다
        c = fast("30분 안에 밥 먹고 카페까지", shops=shops)
        self.assertEqual((c["course"], c["intent"]["course"], c["picks"][0]["kind"]), (None, None, "restaurant"))      # 두 곳은 시간이 모자란다

    DATE = "여자친구랑 데이트 왔는데 기존에 예약했던 장소가 문을 닫아서 3시간 정도 둘러볼 곳 좀 알려줘 취향은 애니캐릭터 좋아해 팝업 추천 좀"
    HONGDAE = {"lat": 37.5572, "lon": 126.9245}
    CAFE = {"id": "cafe", "name": "카페 하나", "kind": "cafe", "lat": 37.5570, "lon": 126.9250, "address": "서울특별시 마포구 양화로 188", "category": "카페"}

    def date(self, day, text=DATE, **more):
        shops = [self.CAFE, {**self.CAFE, "id": "rice", "name": "백반 하나", "kind": "restaurant", "category": "백반/한정식"}, *events.near(37.5572, 126.9245, day.date())]
        return fast(text, shops=shops, now=day, **self.HONGDAE, **more)

    def test_date_with_popups_and_taste(self):
        r = self.date(AT.replace(day=29))
        self.assertEqual((r["intent"]["course"], r["intent"]["tastes"], r["intent"]["max_minutes"]), (["see", "coffee", "see"], ["애니", "캐릭터"], 180))
        self.assertEqual(len(r["course"]["stops"]), 3)
        self.assertLessEqual(r["course"]["total_minutes"], 180)
        self.assertTrue(all(p["kind"] == "popup" for p in r["picks"]) and r["picks"] and all(p["source"].startswith("https://") for p in r["picks"]))
        self.assertEqual(self.date(AT.replace(day=29, hour=18))["intent"]["course"], ["see", "meal", "coffee"])     # 저녁때면 밥을 넣는다
        b = fast(before=r, event="closed", shops=[self.CAFE, *events.near(37.5572, 126.9245, AT.date())], now=AT.replace(day=29), target=r["course"]["stops"][0]["id"], **self.HONGDAE)
        self.assertNotIn(r["course"]["stops"][0]["id"], [p["id"] for p in b["course"]["stops"]])

    def test_says_so_when_not_in_our_data(self):
        for text in ("노래방 가고 싶어", "화장실 급해", "근처 약국"):
            r = fast(text)
            self.assertEqual((r["status"], r["picks"], bool(r["note"])), ("empty", [], True), text)
        for text in ("병원 앞인데 카페 갈래", "은행나무길 산책", "노래방 말고 카페"):
            self.assertNotIn("아직 자료에 없어요", fast(text)["note"] or "", text)
        self.assertIn("술집은 자료에 없어요", fast("술 마실 곳")["note"])
        beef = {"id": "beef", "name": "한우집", "kind": "restaurant", "category": "소고기 구이/찜", "lat": 37.5301, "lon": 126.9648, "address": ""}
        self.assertEqual(fast("비건 식당", shops=[beef])["picks"], [])

    def test_follow_ups_and_unknown_details(self):
        food = [{"id": f"f{i}", "name": f"식당{i}", "kind": "restaurant", "category": c, "lat": 37.5301 + i / 5000, "lon": 126.9648, "address": ""} for i, c in enumerate(("백반/한정식", "국수/칼국수", "소고기 구이/찜", "버거", "경양식"))]
        a = fast("점심 먹을 곳", shops=food)
        ids = [p["id"] for p in a["picks"]]
        self.assertNotIn(ids[1], [p["id"] for p in fast("두 번째는 빼고", before=a, shops=food)["picks"]])
        b = fast("너무 비싸", before=a, shops=food)
        self.assertNotIn(ids[0], [p["id"] for p in b["picks"]])
        self.assertIn("가격은 자료에 없어서", b["note"])
        self.assertIn("콘센트는 자료에 없어요", fast("콘센트 있는 카페")["note"])
        self.assertIn("그대로 뒀어요", fast("음 글쎄", before=a, shops=food)["note"])
        self.assertIn("실내 위주로", fast("실내로", before=a, shops=food)["changes"])

    def test_named_popup_comes_first(self):
        shops = events.near(37.5299, 126.9648)
        now = AT.replace(day=29)
        self.assertEqual([p["name"] for p in fast("슬램덩크 팝업 어디야", shops=shops, now=now)["picks"]], ["슬램덩크 디 오리진 팝업"])
        r = fast("헬로키티 팝업 있어?", shops=shops, now=now)
        self.assertIn("헬로키티", r["note"])
        self.assertTrue(r["picks"])

    def test_demo_date_asks_ai_for_three_stop_course(self):
        demo = "여자친구랑 데이트 왔는데 예약한 곳이 문을 닫아서 3시간 정도 둘러볼 곳 알려줘. 애니 캐릭터 좋아해. 팝업 추천 좀."
        for text in (demo, "둘러볼 팝업 추천해줘", "3시간 코스로 팝업 추천해줘",
                     "3시간 정도 둘러볼 곳 알려줘. 팝업 추천 좀.", "애니를 좋아해요. 팝업 추천해줘",
                     "캐릭터 좋아합니다. 팝업 있어?", "두 시간 남았어. 팝업 갈래", "여자친구랑 왔어요 팝업 보여줘"):
            self.assertIsNone(events.asked_name(text), text)
        self.assertEqual(events.asked_name("포켓몬 팝업"), "포켓몬")
        self.assertEqual(events.asked_name("산리오 팝업"), "산리오")
        self.assertEqual(events.asked_name("슬램덩크 팝업 가고 싶어"), "슬램덩크")
        self.assertEqual(events.asked_name("드래곤볼 팝업"), "드래곤볼")
        self.assertEqual(events.asked_name("뽀로로 팝업"), "뽀로로")
        now = datetime(2027, 1, 5, 14, 0, tzinfo=ask.KST)
        shops = [self.CAFE, *events.near(37.5572, 126.9245, now.date())]
        called, steps = [], iter([call("search_places", kind="see", radius=1000, keywords=["팝업"]),
                                  call("plan_course", first="see", second="coffee", third="see"), call("finish", course_id="course1")])
        def model(messages, left):
            called.append(1)
            return next(steps, None)
        r = ask.ask({**REQ, "text": demo, **self.HONGDAE}, model=model, search=lambda *a: shops, now=now, sky_of=lambda *a: None)
        self.assertTrue(called)
        self.assertEqual((r["by"], len(r["course"]["stops"])), ("ai", 3))

    def test_spoken_order_of_three(self):
        import rules
        self.assertEqual(rules.steps("전시 보고 밥 먹고 카페 4시간 코스"), ["see", "meal", "coffee"])
        self.assertEqual(rules.steps("밥은 먹었고 카페 갔다가 전시"), ["coffee", "see"])
        self.assertIsNone(rules.steps("1시간 작업할 곳"))

    def test_ai_keeps_the_menu_that_was_said(self):
        food = [{"id": "sushi", "name": "초밥집", "kind": "restaurant", "category": "일식 회/초밥", "lat": 37.5301, "lon": 126.9648, "address": ""},
                {"id": "pasta", "name": "파스타 하나", "kind": "restaurant", "category": "파스타/스테이크", "lat": 37.5320, "lon": 126.9648, "address": ""}]
        r = play(find(kind="meal", radius=200), pick("pasta"), req={**REQ, "text": "소개팅인데 식당이 만석이야 근처 파스타집"}, shops=food)
        self.assertEqual((r["by"], [p["id"] for p in r["picks"]]), ("ai", ["pasta"]))

    def test_morning_starts_with_coffee(self):
        r = self.date(AT.replace(day=29, hour=10, minute=20))
        self.assertEqual([p["kind"] for p in r["course"]["stops"]], ["cafe", "popup", "restaurant"])
        self.assertLessEqual(r["course"]["total_minutes"], 180)

    def test_ended_popups_disappear(self):
        names = lambda day: {p["name"] for p in events.near(37.5572, 126.9245, day)}
        d = AT.date().replace
        self.assertIn("나루토 SOMACO X-MARKET", names(d(day=31)))
        self.assertNotIn("나루토 SOMACO X-MARKET", names(d(year=2027, month=1, day=1)))
        self.assertNotIn("슈가슈가룬 팝업", names(d(day=28)))
        for p in events.load():
            self.assertTrue(p["source"].startswith("http") and p["category"] and set(p["tags"]) <= set(events.TASTES), p["name"])

    def test_ai_must_plan_when_course_is_wanted(self):
        shops, seen = [self.CAFE, *events.near(37.5572, 126.9245)], []
        steps = iter([call("search_places", kind="see", radius=1000, keywords=["팝업"]), call("finish", picks=[{"id": "event-hd-sanx", "reason": "좋아요"}]),
                      call("plan_course", first="see", second="coffee", third="see"), call("finish", course_id="course1")])
        def model(messages, left):
            seen.append(messages[0]["content"])
            return next(steps, None)
        r = ask.ask({**REQ, "text": self.DATE, **self.HONGDAE}, model=model, search=lambda *a: shops, now=AT.replace(day=29), sky_of=lambda *a: None)
        self.assertIn("see → coffee → see", seen[0])
        self.assertEqual((r["by"], [t["result"] for t in r["trace"]], len(r["course"]["stops"])), ("ai", ["ok", "error", "ok", "ok"], 3))
        self.assertIn("팝업", r["course"]["stops"][0]["category"])          # AI가 팝업이라는 말을 빠뜨려도 지킨다

    def test_ai_is_told_about_taste(self):
        book = {"id": "b", "name": "동네서점", "kind": "book", "category": "서점", "lat": 37.5571, "lon": 126.9246, "address": ""}
        steps = iter([call("search_places", kind="see", radius=200), call("finish", picks=[{"id": "b", "reason": "좋아요"}]), call("finish", picks=[{"id": "event-hd-haikyu", "reason": "좋아요"}, {"id": "b", "reason": "좋아요"}])])
        r = ask.ask({**REQ, "text": "나 애니 좋아하는데 1시간 남았어", **self.HONGDAE}, model=lambda m, t: next(steps, None),
                    search=lambda *a: [book, *events.near(37.5572, 126.9245)], now=AT.replace(day=29), sky_of=lambda *a: None)
        self.assertEqual(([t["result"] for t in r["trace"]], r["picks"][0]["id"]), (["ok", "error", "ok"], "event-hd-haikyu"))

    def test_night_and_later_days(self):
        everything = [self.CAFE, *events.near(37.5572, 126.9245)]
        for day in (AT.replace(day=29, hour=21), AT.replace(year=2027, month=3, day=1)):
            r = fast(self.DATE, shops=everything, now=day, **self.HONGDAE)
            for p in (r["course"] or {"stops": []})["stops"] + r["picks"]:
                self.assertTrue(p["kind"] != "popup" or (not p["until"] and day.hour < 20) or p["open"], p["name"])

    def test_no_popup_nearby_is_said(self):
        r = fast("팝업 추천해줘", lat=37.5704, lon=126.9920, shops=[{"id": "m", "name": "동네 미술관", "kind": "culture", "category": "미술관", "lat": 37.5706, "lon": 126.9921, "address": ""}], now=AT.replace(day=29))
        self.assertEqual([p["id"] for p in r["picks"]], ["m"])
        self.assertIn("확인된 팝업이 없어서", r["note"])

    def test_reserved_only_popup_is_not_recommended(self):
        shops = events.near(37.5257, 126.9290, AT.date().replace(day=29))
        r = fast("팝업 보고 싶어", shops=shops, lat=37.5257, lon=126.9290, now=AT.replace(day=29))
        self.assertIn("치이카와 클리닉 팝업", [p["name"] for p in shops])
        self.assertNotIn("치이카와 클리닉 팝업", [p["name"] for p in r["picks"]])

    def test_ai_theme_not_in_our_data_is_replaced(self):
        for said, ok in (("애니 굿즈샵이 밀집한 곳이라 좋아요", False), ("걸어가기 좋은 거리예요", True)):
            r = play(find(), call("finish", picks=[{"id": "near", "reason": said}]))
            self.assertEqual(r["picks"][0]["reason"] == said, ok, said)

    def test_muse_popups_need_address_period_and_source(self):
        row = {"name": "새 애니 팝업", "address": "서울 마포구 양화로 188 4층", "start": "2026-12-20", "end": "2027-01-05", "source": "https://example.com/a"}
        bad = [{**row, "address": "서울 어딘가"}, {**row, "end": "2026-12-01"}, {**row, "source": ""}, {**row, "end": None}, "x"]
        answer = lambda text: lambda prompt: {"output": [{"type": "web_search_call"}, {"type": "message", "content": [{"type": "output_text", "text": text}]}]}
        got = muse.popups("홍대", "애니", [self.CAFE], AT.date(), answer("찾은 결과: " + json.dumps([row], ensure_ascii=False)))
        self.assertEqual([(p["name"], p["lat"], p["tags"]) for p in got], [("새 애니 팝업", self.CAFE["lat"], ["애니"])])
        with mock.patch("builtins.print"):
            for text in (json.dumps(bad), "없어요", "[깨진"):
                self.assertEqual(muse.popups("홍대", "애니", [self.CAFE], AT.date(), answer(text)), [])

    def test_slow_model_is_raced(self):
        """첫 모델이 늦으면 다음 모델에도 묻고 먼저 온 답을 쓴다. 다음 물음부터는 그 모델을 먼저 쓴다."""
        asked = []
        def post(body, timeout):
            asked.append(body["model"])
            if body["model"] == "slow":
                time.sleep(0.6)
            return {"choices": [{"message": {"tool_calls": [{"id": "1", "function": {"name": body["model"], "arguments": "{}"}}]}}]}
        step, t0 = gemini.make_model("s", [], post, models=["slow", "quick"], hedge=0.1), time.monotonic()
        self.assertEqual(step([{"role": "user", "content": "q"}], 10)["tool"], "quick")
        self.assertLess(time.monotonic() - t0, 0.5)
        step([{"role": "user", "content": "q"}], 10)
        self.assertEqual(asked, ["slow", "quick", "quick"])

    def test_connection_is_reused_and_recovers(self):
        seen, status = [], [200, 200, 200, 429]
        class H(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"
            def do_POST(self):
                self.rfile.read(int(self.headers["Content-Length"]))
                seen.append(self.client_address[1])
                self.send_response(status[len(seen) - 1])
                self.send_header("Content-Length", "2")
                self.end_headers()
                self.wfile.write(b"{}")
                self.close_connection = len(seen) == 2      # 알리지 않고 끊는 서버
            def log_message(self, *a): pass
        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        url = f"https://127.0.0.1:{server.server_port}/x"
        with mock.patch("urllib.request.getproxies", return_value={}), mock.patch("http.client.HTTPSConnection", http.client.HTTPConnection):
            for _ in range(3):
                self.assertEqual(gemini._post({}, 3, url), {})
            with self.assertRaises(urllib.error.HTTPError) as e:
                gemini._post({}, 3, url)
        self.assertEqual((e.exception.code, len(seen), seen[0] == seen[1], seen[1] == seen[2]), (429, 4, True, False))
        server.shutdown()
        server.server_close()

    def test_same_question_is_answered_from_memory(self):
        req, calls = {**REQ, "text": "기억 시험 1시간 작업"}, []
        def fake(*a):
            calls.append(1)
            return {"by": "ai" if len(calls) < 3 else "rules"}
        with mock.patch.object(ask, "_ask", fake):
            ask.ask(req), ask.ask(dict(req))
            self.assertEqual(len(calls), 1)
            ask.ask({**req, "text": "다른 말"})
            self.assertEqual(len(calls), 2)
            ask.ask({**req, "text": "규칙이 답한 것"}), ask.ask({**req, "text": "규칙이 답한 것"})      # AI가 답하지 못한 것은 다시 묻는다
            self.assertEqual(len(calls), 4)

    def test_course_written_as_picks_is_accepted(self):
        for args in ({"picks": [{"id": "course1", "reason": ""}]}, {"course_id": "1"}):
            r = play(call("plan_course", first="see", second="coffee", third="see"), call("finish", **args), req={**REQ, "text": self.DATE, **self.HONGDAE},
                     shops=[self.CAFE, *events.near(37.5572, 126.9245)], now=AT.replace(day=29))
            self.assertEqual((r["by"], len((r["course"] or {"stops": []})["stops"])), ("ai", 3), args)

    def test_added_and_cut_time(self):
        import rules
        for text, want in (("30분 더 생겼어", 90), ("한 시간 더 있어도 돼", 120), ("20분 줄었어", 40), ("반으로 줄었어", 30), ("40분으로 줄었어", None), ("더 걸어도 돼", None)):
            self.assertEqual(rules.shifted(text, 60), want, text)

    def test_similar_menu_is_said(self):
        soba = {"id": "soba", "name": "소바식당", "kind": "restaurant", "category": "일식 면 요리", "lat": 37.5301, "lon": 126.9648, "address": ""}
        self.assertIn("‘라멘’", fast("라멘 먹을래", shops=[soba])["note"])
        self.assertIsNone(fast("라멘 먹을래", shops=[{**soba, "name": "멘야라멘"}])["note"])

    def test_no_sights_becomes_meal_and_coffee(self):
        shops = [self.CAFE, {**self.CAFE, "id": "rice", "name": "백반 하나", "kind": "restaurant", "category": "백반/한정식"}]
        r = fast("데이트 왔는데 3시간 정도 둘러볼 곳", shops=shops, now=AT.replace(day=29), **self.HONGDAE)
        self.assertEqual((r["intent"]["course"], len(r["course"]["stops"])), (["meal", "coffee"], 2))
        self.assertIn("구경할 곳으로 확인된 자료가 없어요", r["note"])
        self.assertIn("구경할 곳으로 확인된 자료가 없어요", fast("구경할 곳", shops=shops, now=AT.replace(day=29), **self.HONGDAE)["note"])

    def test_more_sentences(self):
        """돌려 말한 문장, 시간을 늘리고 줄이는 말, 헷갈리는 말. after_coffee_60은 "60분, 카페" 다음에 한 말이다."""
        import rules
        for case in json.loads((Path(__file__).parent / "sentences_more.json").read_text(encoding="utf-8")):
            before = {**ranking.conditions(), **({"kind": "coffee", "max_minutes": 60} if case["after_coffee_60"] else {})}
            c, _ = rules.read(case["text"], before, (), AT.replace(tzinfo=None))
            self.assertIn(c["kind"], case["kind"], case["text"])
            self.assertEqual(c["max_minutes"], case["max_minutes"], case["text"])

    def test_ai_plans_course(self):
        shops = SHOPS + [{"id": "soup", "name": "국밥명가", "kind": "restaurant", "category": "국/탕/찌개류", "lat": 37.5310, "lon": 126.9648, "address": ""}]
        r = play(call("plan_course", first="meal", second="coffee", available_minutes=120), call("finish", course_id="없음"), call("finish", course_id="course1"),
                 req={**REQ, "text": "두 시간 동안 밥 먹고 커피"}, shops=shops)
        self.assertEqual((r["by"], [p["id"] for p in r["course"]["stops"]], [t["result"] for t in r["trace"]]), ("ai", ["soup", "near"], ["ok", "error", "ok"]))

    def test_time_ai_forgot(self):
        r = play(find(), pick("near"), req={**REQ, "text": "40분 작업할 곳"})
        self.assertEqual(r["intent"]["max_minutes"], 40)

    def test_bad_follow_ups(self):
        for bad in ({"event": "boom"}, {"before": {"radius_m": 3}}, {"before": []}, {"shown": [1]}, {"mode": "x"}, {"text": ""}, {"spent_minutes": -1}, {"target": []}, {"more": 1}):
            with self.assertRaises(ask.InvalidRequest, msg=str(bad)):
                ask.ask({**REQ, **bad})

    def test_weather_tool_and_labels(self):
        r = play(call("check_weather"), find(), pick("far", "near"), req={**REQ, "text": "작업할 곳"})
        self.assertEqual(([t["tool"] for t in r["trace"]], [p["label"] for p in r["picks"]]), (["check_weather", "search_places", "finish"], ["추천", "가장 가까워요"]))

    def test_http(self):
        server = ThreadingHTTPServer(("127.0.0.1", 0), app.Handler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        def send(body):
            r = urllib.request.Request(f"http://127.0.0.1:{server.server_port}/v1/ask", body, {"Content-Type": "application/json"})
            try:
                with urllib.request.urlopen(r) as x: return x.status, json.load(x)
            except urllib.error.HTTPError as e: return e.code, json.load(e)
        try:
            with mock.patch.object(gemini, "setting", lambda *a: ""), mock.patch.object(ask.public_places, "search", lambda *a, **k: SHOPS), \
                    mock.patch.object(ranking, "sky_of", lambda *a: None), mock.patch("builtins.print"):
                self.assertEqual(send(json.dumps(REQ).encode())[1]["message_code"], "NO_AI_KEY")
                self.assertEqual(send(b"{}")[0], 422); self.assertEqual(send(b"x")[0], 422)
        finally:
            server.shutdown(); server.server_close()


if __name__ == "__main__":
    unittest.main()
