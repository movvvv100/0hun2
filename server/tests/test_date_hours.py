import datetime as dt
import unittest
import hours
import ranking
from check_time_integrity import AT
class HolidayHours(unittest.TestCase):
    def setUp(self):
        self.p={"id":"MA0106202201A0605670","address":"서울특별시 종로구 종로 47","name":"폴바셋 종각역점","lat":37.5,"lon":127.0,"kind":"cafe","category":"카페"}
    def test_new_year_open_and_order_cutoff(self):
        at=AT.replace(day=1,hour=19,minute=25)
        x=hours.at_place(self.p,at,2)
        self.assertEqual((x["open"],x["order_in"],x["until"]),(True,3,33))
        self.assertFalse(hours.at_place(self.p,at,35)["open"])
        self.assertEqual(hours.at_place(self.p,at,5)["order_in"],0)
        self.assertEqual(x["hours_checked"],"2027-01-01")
    def test_identity_and_date_are_exact(self):
        at=AT.replace(day=1)
        for field in ("id","address","name"):
            self.assertIsNone(hours.at_place({**self.p,field:"다른 지점"},at,1))
        self.assertIsNone(hours.at_place(self.p,AT,1))
    def test_ranking_provenance(self):
        r=ranking.rank([self.p],37.5,127.0,ranking.conditions(kind="coffee",max_minutes=30),AT.replace(day=1),None)
        self.assertTrue(r[0]["open"])
        self.assertTrue(r[0]["hours_source"].startswith("https://"))
