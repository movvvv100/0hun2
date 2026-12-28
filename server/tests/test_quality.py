import datetime
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import agent
import public_places as pp
import quality as q
import weather

LAT, LON = 37.5, 127.0
NOON = datetime.datetime(2026, 12, 29, 12, 10, tzinfo=agent.KST)       # 화요일
NIGHT = NOON.replace(hour=22)


def place(name, kind="cafe", category="카페", d=100, hours=None, **more):
    p = {"id": name, "name": name, "kind": kind, "category": category, "hours": hours, "lat": LAT + d / 111_000, "lon": LON, "address": "", **more}
    return {**p, "fits": q.fits(p)}


def names(places, now=NOON, sky=None, **conditions):
    return [p["name"] for p in agent.rank(places, LAT, LON, {**agent.default_conditions(), **conditions}, now=now, sky=sky)[0]]


class QualityTest(unittest.TestCase):
    def test_names(self):
        for old, new in (("씨제이 씨지브이)㈜", "CGV"), ("삼진에프디롯데리아용산역사ST주", "롯데리아용산역사"), ("메가엠지씨커피서면 3호점", "메가MGC커피 서면3호점"),
                         ("에스앤에스코퍼레이션토끼정 용산아이파크몰점", "토끼정 용산아이파크몰점"), ("본죽&비빔밥용산 센트럴점", "본죽&비빔밥 용산센트럴점"),
                         ("강남에프앤비", "강남에프앤비"), ("전주식당", "전주식당"), ("공주", "공주"), ("스타벅스 성수", "스타벅스 성수"), ("씨앤코컴퍼니한양대FTC점", "씨앤코컴퍼니한양대FTC점")):
            self.assertEqual(q.tidy_name(old), new)

    def test_lodging_and_canteen(self):
        self.assertFalse(any(place("우리고시원", "study")["fits"].values()))
        self.assertEqual(place("작심스터디카페", "study")["fits"]["work"], 1)
        self.assertEqual(place("스위트만쥬")["fits"]["work"], 0)
        self.assertLess(place("풀무원푸드앤컬처BNK캐피탈", "restaurant", "백반/한정식")["fits"]["meal"], 0.3)

    def test_night(self):
        both = [place("작은미술관", "culture", "갤러리", 50), place("시네마", "culture", "영화관", 400)]
        self.assertEqual(names(both, kind="see"), ["작은미술관", "시네마"])
        self.assertEqual(names(both, NIGHT, kind="see"), ["시네마", "작은미술관"])
        known = place("밤미술관", "culture", "갤러리", 50, hours="10:00-23:30")
        self.assertFalse(agent.rank([known], LAT, LON, {**agent.default_conditions(), "kind": "see"}, now=NIGHT)[0][0]["likely_closed"])      # 실제 영업시간이 먼저다

    def test_rain_and_short_time(self):
        both = [place("공원", "park", "공원", 50), place("박물관", "culture", "박물관", 300)]
        self.assertEqual(names(both, kind="see")[0], "공원")
        self.assertEqual(names(both, kind="see", sky={"temperature_c": 8, "sky": "비"})[0], "박물관")
        food = [place("갈비집", "restaurant", "소고기 구이/찜", 50), place("분식", "restaurant", "김밥/만두/분식", 200)]
        self.assertEqual(names(food, kind="meal", max_minutes=30)[0], "분식")
        self.assertEqual(names([place("시네마", "culture", "영화관")], kind="see", max_minutes=60), [])

    def test_course_at_night(self):
        """1차를 먹고 도착할 때 닫을 카페보다 늦게까지 하는 곳을 고르고, 없으면 그렇다고 알린다."""
        rows = [place("치킨집", "restaurant", "치킨", 50), place("동네카페", d=60), place("밤카페", d=400, hours="10:00-02:00")]
        at = NIGHT.replace(hour=21, minute=0)

        def course(places):
            return agent.make_courses(lambda *a: places, LAT, LON, {**agent.default_conditions(), "kind": "meal"}, ("meal", "coffee"), [], at)[0]["stops"][1]
        self.assertEqual((course(rows)["name"], course(rows)["likely_closed"]), ("밤카페", False))
        self.assertTrue(course(rows[:2])["likely_closed"])

    def test_budget(self):
        food = [place("한우집", "restaurant", "소고기 구이/찜", 50), place("백반집", "restaurant", "백반/한정식", 300)]
        self.assertEqual(names(food, kind="meal")[0], "한우집")
        self.assertEqual(names(food, kind="meal", budget_krw=10000)[0], "백반집")

    def test_app_gets_the_same_ranking(self):
        """앱(PlaceFinder.swift)이 하는 계산을 서버가 보낸 값으로 따라 해 본다."""
        import math
        import app
        rows = [place("스타벅스 성수", d=300), place("우리만쥬", d=20), place("작심스터디카페", "study", "독서실/스터디 카페", 500), place("작은미술관", "culture", "갤러리", 50),
                place("시네마", "culture", "영화관", 400), place("한우집", "restaurant", "소고기 구이/찜", 50), place("백반집", "restaurant", "백반/한정식", 300)]
        for kind in ("work", "coffee", "see", "meal"):
            for now in (NOON, NIGHT):
                for limit in (None, 40, 120):
                    c = {**agent.default_conditions(), "kind": kind, "max_minutes": limit, "budget_krw": 12000}
                    mine = []
                    for p in rows:
                        sent, d = app.with_hours(p, now), round((p["lat"] - LAT) * 111_000)
                        fit, stay = sent["fits"][kind], None if limit is None else limit - 2 * agent.course.walk_minutes(d) - 7
                        if not fit or stay is not None and (stay < 10 or sent["need_min"] >= 60 and stay < sent["need_min"]):
                            continue
                        fit = max(0.05, fit - sent["cut"]) - (0.4 if stay is not None and stay < sent["need_min"] else 0) - (0.35 if (sent["usual_cost"] or 0) > 12000 else 0)
                        mine.append((-(0.6 * fit + 0.4 * math.exp(-d / 600)), p["id"]))
                    self.assertEqual([i for _, i in sorted(mine)], names(rows, now, **{k: v for k, v in c.items()}), (kind, now.hour, limit))

    def test_twins_and_chains(self):
        rows = [place("모노글로트", "restaurant", "경양식"), {**place("모노글로트", "restaurant", "경양식"), "id": "2"}]
        self.assertEqual(len(pp.curate(rows)), 1)
        self.assertEqual(len(pp.curate([rows[0], {**rows[1], "lat": LAT + 0.005}])), 2)
        shops = [place(f"스타벅스 {i}호점", d=i * 20) for i in range(1, 5)] + [place("동네커피", d=500)]
        self.assertEqual(names(shops, kind="coffee")[2], "동네커피")

    def test_widens_only_distance(self):
        far = [place("먼카페", d=900)]
        r = agent.by_rules("가까운 카페 30분", LAT, LON, search=lambda *a: far, now=NOON)
        self.assertEqual((r["conditions"]["radius_m"], r["conditions"]["max_minutes"], r["picks"]), (1000, 30, []))      # 왕복하면 시간이 없다
        r = agent.by_rules("가까운 카페", LAT, LON, search=lambda *a: far, now=NOON)
        self.assertEqual([p["name"] for p in r["picks"]], ["먼카페"])

    def test_weather_does_not_block(self):
        asked = []

        def fetch(lat, lon):
            asked.append((lat, lon))
            raise OSError
        weather._known.clear()
        self.assertIsNone(weather.now(37.51, 127.02, fetch))
        self.assertIsNone(weather.now(37.52, 127.01, fetch))
        self.assertEqual(asked, [(37.5, 127.0)])        # 실패해도 바로 또 묻지 않고, 위치는 약 10km 단위로만 보낸다
        weather._known.clear()
        self.assertEqual(weather.now(37.5, 127.0, lambda *a: {"sky": "비", "temperature_c": 3})["sky"], "비")
        weather._known.clear()


if __name__ == "__main__":
    unittest.main()
