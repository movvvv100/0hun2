import datetime as dt
import sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))

import unittest
from unittest.mock import patch
import data_audit, public_places, hours
class AuditTests(unittest.TestCase):
    def test_saved_data(self):
        report=data_audit.audit(today=dt.date(2027,1,1))
        self.assertGreater(report["warm_places"],50000)
        self.assertEqual(report["store_hours"],report["counts"]["matched_schedule"])
        self.assertNotIn("duplicate_schedule",report["issues"])
    def test_invalid_coordinate(self):
        for lat in ("nan","inf",0,99):
            self.assertIsNone(public_places.shop("1","테스트","","I21201","카페",lat,127,""))
    def test_official_beats_osm(self):
        row=next(iter(hours.store_schedules().values()))
        place={**row,"hours":"24/7"}
        self.assertEqual(hours.with_schedule(place)["hours"],row["hours"])
    def test_ambiguous_osm(self):
        p={"id":"a","name":"카페 지점A","kind":"cafe","lat":37.5,"lon":127}
        r={"id":"b","name":"카페 지점","kind":"hours","lat":37.5,"lon":127,"hours":"24/7"}
        with patch.object(public_places,"_load_osm",return_value=([37.5],[r])):
            self.assertIsNone(public_places._with_osm([p],37.5,127,100)[0]["hours"])
