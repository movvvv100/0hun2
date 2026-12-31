"""Read-only audit of committed data. No API calls or private caches."""
from __future__ import annotations
import argparse
import csv
import datetime as dt
import gzip
import json
import math
from collections import Counter
from pathlib import Path
from urllib.parse import urlparse
import hours
import quality

ROOT = Path(__file__).parent / "data"

def records(path):
    with path.open(encoding="utf-8-sig", newline="") as f:
        yield from csv.DictReader(line for line in f if not line.startswith("#"))

def audit(root=ROOT, today=None):
    today = today or dt.datetime.now(dt.timezone(dt.timedelta(hours=9))).date()
    issues, places, counts = [], {}, Counter()
    def issue(code, key):
        issues.append({"code": code, "key": str(key)})
    def coords(row):
        try:
            a,b=float(row["lat"]),float(row["lon"])
            return math.isfinite(a) and math.isfinite(b) and 32 <= a <= 39 and 124 <= b <= 132
        except (ValueError, TypeError, KeyError):
            return False
    for path in sorted((root/"warm").glob("*.json.gz")):
        try:
            with gzip.open(path,"rt",encoding="utf-8") as f:
                data=json.load(f)
            for raw in data["rows"]:
                if len(raw)!=len(data["fields"]):
                    issue("warm_row_length",path.name); continue
                row=dict(zip(data["fields"],raw)); pid=row.get("id")
                if not pid or not row.get("name") or not coords(row):
                    issue("invalid_shop",pid or path.name); continue
                if pid in places and any(places[pid].get(k)!=row.get(k) for k in ("name","address","lat","lon","kind")):
                    issue("conflicting_shop_id",pid)
                places[pid]=row
        except (OSError, ValueError, KeyError, TypeError):
            issue("invalid_cache",path.name)
    stores=list(records(root/"store_hours.csv"))
    ids=set()
    for row in stores:
        pid=row["id"]
        if pid in ids: issue("duplicate_schedule",pid)
        ids.add(pid)
        if not hours.parse(row["hours"]): issue("invalid_hours",pid)
        try:
            age=(today-dt.date.fromisoformat(row["checked"])).days
            if 0<=age<90: counts["current_schedule"]+=1
            else: issue("stale_or_future_schedule",pid)
        except ValueError: issue("invalid_checked",pid)
        if urlparse(row["source"]).scheme!="https" or not urlparse(row["source"]).netloc:
            issue("invalid_source",pid)
        shop=places.get(pid)
        if shop:
            if shop["address"]!=row["address"] or quality.same_name(quality.tidy_name(quality.tidy_name(shop["name"])))!=quality.same_name(row["name"]):
                issue("unmatched_schedule",pid)
            else: counts["matched_schedule"]+=1
        else: counts["schedule_outside_warm"]+=1
    osm=list(records(root/"osm_korea.csv"))
    for row in osm:
        if not coords(row): issue("invalid_osm_coordinate",row["id"])
        if row["hours"] and not hours.parse(row["hours"]): issue("unsupported_osm_hours",row["id"])
    events=list(records(root/"events.csv")); event_ids=set()
    for row in events:
        key=row["id"]
        if key in event_ids: issue("duplicate_event_id",key)
        event_ids.add(key)
        if not coords(row): issue("invalid_event_coordinate",key)
        if urlparse(row["source"]).scheme not in ("http","https") or not urlparse(row["source"]).netloc: issue("invalid_event_source",key)
        try:
            start=dt.date.fromisoformat(row["start"]) if row["start"] else None
            end=dt.date.fromisoformat(row["end"]) if row["end"] else None
            closed={dt.date.fromisoformat(x) for x in row["closed_on"].split()}
            if start and end and start>end: issue("reversed_event_dates",key)
            elif (not start or start<=today) and (not end or today<=end) and today not in closed: counts["active_events"]+=1
        except ValueError: issue("invalid_event_date",key)
    return {"as_of":today.isoformat(),"warm_places":len(places),"kinds":dict(Counter(p["kind"] for p in places.values())),
            "osm_places":len(osm),"store_hours":len(stores),"events":len(events),"counts":dict(counts),
            "issues":dict(Counter(r["code"] for r in issues)),"details":issues}

if __name__=="__main__":
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--date",type=dt.date.fromisoformat)
    p.add_argument("--strict",action="store_true",help="Fail if any issue exists")
    args=p.parse_args()
    report=audit(today=args.date)
    print(json.dumps(report,ensure_ascii=False,indent=2))
    raise SystemExit(int(args.strict and bool(report["issues"])))
