import datetime as dt
import unittest
import events
class EventRefreshTest(unittest.TestCase):
    def test_hogwarts_window(self):
        event=next(p for p in events.load() if p["id"]=="event-ss-hogwarts")
        self.assertTrue(events.is_on(event,dt.date(2027,1,1)))
        self.assertFalse(events.is_on(event,dt.date(2027,6,21)))
        self.assertFalse(events.is_on(event,dt.date(2026,12,16)))
        self.assertIsNone(event["hours"])
        self.assertIn("입장권",event["booking"])
