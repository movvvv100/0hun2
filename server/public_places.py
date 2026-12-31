"""주변 장소 모으기.

1. 전국 파일: data/shops.sqlite가 있으면 그것을 쓴다(build_shops.py). 인터넷이 필요 없다.
2. 없으면 소상공인시장진흥공단 상가(상권)정보 API(공공데이터포털 15012005)에 묻고 결과를 저장해 둔다.
3. 공원·전시·도서관·시장과 영업시간은 data/osm_korea.csv(OpenStreetMap)에서 더한다.

API에는 정확한 위치 대신 약 500m 격자의 가운데를 보낸다. 저장 파일 이름에도 격자만 남는다.
"""
from __future__ import annotations

import bisect
import csv
import gzip
import json
import math
import os
import re
import sqlite3
import ssl
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from concurrent.futures import FIRST_COMPLETED, ThreadPoolExecutor, wait as wait_any
from concurrent.futures import TimeoutError as Waiting
from pathlib import Path

import quality

HERE = Path(__file__).parent
URL = "https://apis.data.go.kr/B553077/api/open/sdsc2/storeListInRadius"
ENV_FILE = HERE / ".env"
KEY_NAME = "DATA_GO_KR_KEY"
SHOPS_DB = HERE / "data" / "shops.sqlite"
OSM_FILE = HERE / "data" / "osm_korea.csv"
CELL_DIR = HERE / "data" / "cells"       # 쓰면서 저장한 동네. 깃에 올리지 않는다
WARM_DIR = HERE / "data" / "warm"        # warm.py로 미리 받은 주요 역 주변
PAGE_SIZE = 300             # 크게 부르면 공공데이터 서버가 느릴 때 통째로 실패한다
MAX_PAGES = 24
GRID = 0.005                # 격자 한 칸(도). 약 500m
CELL_RADIUS = 1400          # 격자 가운데에서 이만큼 찾아 두면 칸 안 어디서든 1km를 덮는다
FRESH_DAYS = 30             # 원본이 석 달에 한 번 바뀐다
WAIT_SECONDS = 4            # 앱이 기다리는 시간. 넘으면 뒤에서 계속 받고, 앱은 다시 물어본다

QUERIES = (("indsLclsCd", "I2"), ("indsMclsCd", "R102"), ("indsSclsCd", "G21301"))      # 음식점·카페, 도서관·독서실·박물관, 서점
KINDS = {
    "work": {"study", "library", "cafe"},
    "meal": {"restaurant", "bakery"},
    "coffee": {"cafe", "bakery"},
    "see": {"popup", "culture", "park", "market", "book", "library"},
    "any": {"study", "library", "cafe", "bakery", "restaurant", "popup", "culture", "park", "market", "book"},
}
_pool = ThreadPoolExecutor(max_workers=6)       # 격자 하나를 맡는 일꾼
_pages = ThreadPoolExecutor(max_workers=8)      # 쪽 하나를 받는 일꾼
_near_pool, _near_pages = ThreadPoolExecutor(max_workers=2), ThreadPoolExecutor(max_workers=4)     # 처음 가는 동네에서 가까운 곳부터 받는 일꾼
NEAR_RADIUS, NEAR_AFTER_S, GRACE_S = 550, 0.8, 1.0     # 전체가 0.8초 안에 안 오면 가까운 곳도 묻고, 그것이 먼저 오면 전체는 1초만 더 기다린다
_cells: dict = {}
_merged: dict = {}               # 칸마다 지도 자료까지 합친 목록. 원본이 바뀌면 다시 만든다
_loading: dict = {}
_lock = threading.Lock()


class PlacesError(Exception):
    """code는 앱에 전달하고, 설명은 서버 터미널에만 보여준다. 어느 쪽에도 키를 담지 않는다."""

    def __init__(self, code, hint):
        super().__init__(hint)
        self.code = code


def load_setting(name):
    key = os.environ.get(name, "")
    if not key and ENV_FILE.is_file():
        for line in ENV_FILE.read_text(encoding="utf-8").splitlines():
            found, _, value = line.partition("=")
            if found.strip() == name:
                key = value.strip()
    return key


def load_key():
    key = load_setting(KEY_NAME)
    # 포털은 같은 키를 Encoding/Decoding 두 형태로 준다. 어느 쪽을 넣어도 되게 원래 값으로 맞춘다.
    return urllib.parse.unquote(key) if "%" in key else key


def meters(lat1, lon1, lat2, lon2):
    return math.hypot((lat2 - lat1) * 111_000, (lon2 - lon1) * 111_000 * math.cos(math.radians(lat1)))


# ---------------------------------------------------------------- 업종

def kind_of(code, label):
    if code.startswith("I212"):
        return "cafe"
    if code in ("I21001", "I21002", "I21008"):
        return "bakery"
    if code == "I20701" or code.startswith("I211"):     # 구내식당, 주점
        return None
    if code.startswith("I2"):
        return "restaurant"
    if code == "R10202":
        return "study"
    if code == "G21301":
        return "book"
    if code.startswith("R102"):
        if "도서관" in label:
            return "library"
        if re.search("박물관|미술관|사적|기념관|전시", label):
            return "culture"
    return None


def shop(pid, name, branch, code, label, lat, lon, address):
    """가게 한 곳을 앱이 쓰는 모양으로. 쓰지 않는 업종이거나 값이 이상하면 None"""
    kind = kind_of(code or "", label or "")
    try:
        lat, lon, name = float(lat), float(lon), " ".join(re.sub(r"\(주\)|㈜|주식회사|\(유\)|유한회사", " ", name).split())
    except (TypeError, ValueError, AttributeError):
        return None
    if not math.isfinite(lat) or not math.isfinite(lon) or not (32 <= lat <= 39 and 124 <= lon <= 132):
        return None
    if not kind or not name or not pid or re.search("업소명|상호명?\\s*없음|상호\\s*미정|^무명$", name):
        return None
    branch = (branch or "").strip()
    if branch and branch not in name:
        name += " " + branch
    return {"id": pid, "name": name, "kind": kind, "category": label or "", "lat": lat, "lon": lon, "address": address or ""}


# ---------------------------------------------------------------- API

def _open(url):
    with urllib.request.urlopen(url, timeout=45) as r:
        return r.read()


def _explain(text):
    if re.search("NOT_REGISTERED|KEY_IS_NULL|Unauthorized|INVALID_KEY", text, re.I):
        return PlacesError("KEY_REJECTED", "인증키가 아직 등록되지 않았거나 잘못됐어요. 방금 받은 키는 반영까지 시간이 걸릴 수 있어요.")
    if re.search("LIMITED_NUMBER|EXCEEDS", text, re.I):
        return PlacesError("QUOTA_EXCEEDED", "오늘 부를 수 있는 횟수를 다 썼어요.")
    if re.search("ACCESS_DENIED|PERMISSION_DENIED|Forbidden", text, re.I):
        return PlacesError("KEY_REJECTED", "이 API의 활용신청이 승인됐는지 마이페이지에서 확인해 주세요.")
    return PlacesError("PROVIDER_ERROR", "공공데이터 서버가 알 수 없는 응답을 보냈어요.")


def _page(key, lat, lon, query, page, opener, radius=None):
    params = {"serviceKey": key, "type": "json", "radius": radius or CELL_RADIUS, "cx": f"{lon:.6f}", "cy": f"{lat:.6f}",
              "numOfRows": PAGE_SIZE, "pageNo": page, query[0]: query[1]}
    try:
        body = opener(f"{URL}?{urllib.parse.urlencode(params)}").decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        raise _explain(f"{e.reason} {e.read().decode('utf-8', 'replace')}") from None
    except (urllib.error.URLError, OSError) as e:
        if isinstance(getattr(e, "reason", None), ssl.SSLCertVerificationError):
            raise PlacesError("PROVIDER_ERROR", "Python 인증서가 설치되지 않았어요. 응용 프로그램의 Python 폴더에서 Install Certificates.command를 실행해 주세요.") from None
        raise PlacesError("PROVIDER_ERROR", "공공데이터 서버에 연결하지 못했어요.") from None
    try:
        data = json.loads(body)
        code = str(data["header"]["resultCode"])
    except (ValueError, KeyError, TypeError):
        raise _explain(body) from None
    if code == "03":        # 자료 없음
        return [], 0
    if code != "00":
        raise _explain(str(data["header"].get("resultMsg")))
    result = data.get("body") or {}
    return result.get("items") or [], int(result.get("totalCount") or 0)


def _page_twice(*args):
    """공공데이터 서버는 가끔 한 번씩 실패한다. 키나 한도 문제가 아니면 한 번 더 묻는다."""
    try:
        return _page(*args)
    except PlacesError as e:
        if e.code != "PROVIDER_ERROR":
            raise
        time.sleep(0.3)
        return _page(*args)


def _fetch_cell(lat, lon, opener, pages=None, radius=None):
    pages = pages or _pages
    key = load_key()
    if not key:
        raise PlacesError("NO_KEY", "인증키가 없어요. python3 set_key.py 를 먼저 실행해 주세요.")
    first = [pages.submit(_page_twice, key, lat, lon, q, 1, opener, radius) for q in QUERIES]
    rest, items = [], []
    for query, job in zip(QUERIES, first):
        got, total = job.result()
        items += got
        last = min(MAX_PAGES, math.ceil(total / PAGE_SIZE))
        rest += [pages.submit(_page_twice, key, lat, lon, query, page, opener, radius) for page in range(2, last + 1)]
    for job in rest:
        items += job.result()[0]
    places = {}
    for i in items:
        p = shop(i.get("bizesId"), i.get("bizesNm"), i.get("brchNm"), i.get("indsSclsCd"), i.get("indsSclsNm"), i.get("lat"), i.get("lon"),
                 i.get("rdnmAdr") or i.get("lnoAdr"))
        if p:
            places.setdefault(p["id"], p)
    return list(places.values())


# ---------------------------------------------------------------- 격자 저장

def cell_of(lat, lon):
    return round(lat / GRID), round(lon / GRID)


def _cell_file(cell, folder=None):
    return (folder or CELL_DIR) / f"{cell[0]}_{cell[1]}.json.gz"


def _read_cell(cell):
    """(받은 시각, 장소들) 또는 None"""
    for folder in (CELL_DIR, WARM_DIR):
        try:
            with gzip.open(_cell_file(cell, folder), "rt", encoding="utf-8") as f:
                saved = json.load(f)
            rows = [dict(zip(saved["fields"], row)) for row in saved["rows"]]
            return saved["at"], [p for p in rows if "업소명" not in p["name"]]
        except (OSError, ValueError, KeyError, EOFError):
            continue
    return None


def is_partial(lat, lon):
    """가까운 가게만 먼저 준 상태인지. 전체는 뒤에서 받고 있다."""
    return not has_national_file() and cell_of(lat, lon) not in _cells


def is_saved(lat, lon):
    """받아 둔 자료가 있는 동네인지. 있으면 인터넷 없이 답한다."""
    return any(_cell_file(cell_of(lat, lon), folder).is_file() for folder in (CELL_DIR, WARM_DIR))


def _save_cell(cell, at, places):
    fields = ("id", "name", "kind", "category", "lat", "lon", "address")
    try:
        CELL_DIR.mkdir(parents=True, exist_ok=True)
        part = _cell_file(cell).with_suffix(f".{threading.get_ident()}.part")
        with gzip.open(part, "wt", encoding="utf-8") as f:
            json.dump({"at": at, "fields": fields, "rows": [[p[k] for k in fields] for p in places]}, f, ensure_ascii=False, separators=(",", ":"))
        os.replace(part, _cell_file(cell))
    except OSError:
        pass        # 저장하지 못해도 메모리에는 있다


def _refresh(cell, opener, now):
    try:
        places = _fetch_cell(cell[0] * GRID, cell[1] * GRID, opener)
        if len(_cells) > 60:
            _cells.clear()
        _cells[cell] = (now(), places)
        if places:
            _save_cell(cell, now(), places)
        return places
    finally:
        with _lock:
            _loading.pop(cell, None)


def _near_first(job, at, opener, seconds):
    """처음 가는 동네는 전체(반경 1.4km)를 받는 데 오래 걸린다. 가까운 곳만 따로 받아, 먼저 온 쪽으로 답한다."""
    end = time.monotonic() + seconds
    if job in wait_any([job], timeout=min(NEAR_AFTER_S, seconds)).done:
        return job.result()
    spot = [round(x / (GRID / 2)) * (GRID / 2) for x in at]       # 정확한 위치는 보내지 않는다. 약 250m 단위로 뭉갠다
    near = _near_pool.submit(_fetch_cell, *spot, opener, _near_pages, NEAR_RADIUS)
    done, _ = wait_any([job, near], timeout=max(0, end - time.monotonic()), return_when=FIRST_COMPLETED)
    if job not in done:
        got = near.exception() is None and near.result() if near in done else []
        try:
            return job.result(timeout=max(0, min(GRACE_S, end - time.monotonic()) if got else end - time.monotonic()))
        except Waiting:
            if got:
                return got
            raise
    return job.result()


def _cell(cell, opener, now, wait, at=None):
    if cell not in _cells:
        saved = _read_cell(cell)
        if saved:
            _cells[cell] = saved
    known = _cells.get(cell)
    if known and now() - known[0] < FRESH_DAYS * 86400:
        return known[1]
    with _lock:
        job = _loading.get(cell)
        if job is None:
            job = _loading[cell] = _pool.submit(_refresh, cell, opener, now)
    if known:       # 오래됐어도 바로 답하고, 새 자료는 뒤에서 받는다
        return known[1]
    try:
        return _near_first(job, at, opener, wait) if at else job.result(timeout=wait)
    except Waiting:
        raise PlacesError("STILL_LOADING", "공공데이터 서버가 느려서 뒤에서 계속 받고 있어요.") from None


# ---------------------------------------------------------------- 전국 파일

def has_national_file():
    return SHOPS_DB.is_file()


def _from_file(lat, lon, radius):
    high, wide = radius / 111_000, radius / (111_000 * math.cos(math.radians(lat)))
    db = sqlite3.connect(f"file:{urllib.parse.quote(str(SHOPS_DB))}?mode=ro", uri=True)
    try:
        rows = db.execute("SELECT id, name, kind, category, lat, lon, address FROM shops WHERE lat BETWEEN ? AND ? AND lon BETWEEN ? AND ?",
                          (lat - high, lat + high, lon - wide, lon + wide)).fetchall()
    finally:
        db.close()
    return [dict(zip(("id", "name", "kind", "category", "lat", "lon", "address"), r)) for r in rows]


# ---------------------------------------------------------------- OpenStreetMap

_osm = None


def _load_osm():
    global _osm
    if _osm is None:
        rows = []
        if OSM_FILE.is_file():
            with OSM_FILE.open(encoding="utf-8", newline="") as f:
                f.readline()        # 출처 줄
                rows = [{**r, "lat": float(r["lat"]), "lon": float(r["lon"])} for r in csv.DictReader(f)]
        _osm = ([r["lat"] for r in rows], rows)
    return _osm


def plain(name):
    return "".join(ch for ch in name.lower() if ch.isalnum())


def _with_osm(places, lat, lon, radius):
    """구경할 곳을 더하고, 이름과 위치가 맞는 가게에 영업시간을 붙인다."""
    keys, rows = _load_osm()
    margin = (radius + 100) / 111_000
    near = [r for r in rows[bisect.bisect_left(keys, lat - margin):bisect.bisect_right(keys, lat + margin)]
            if meters(lat, lon, r["lat"], r["lon"]) <= radius + 100]
    names = [(plain(r["name"]), r) for r in near]
    out, used = [], set()
    for p in places:
        mine, matched = plain(p["name"]), False
        exact_hours = set()
        for theirs, r in names:
            if abs(p["lat"] - r["lat"]) > 0.0009 or abs(p["lon"] - r["lon"]) > 0.0012:      # 이름을 견주기 전에 먼 곳부터 거른다
                continue
            same = mine == theirs or (min(len(mine), len(theirs)) >= 3 and (mine in theirs or theirs in mine))
            if same and meters(p["lat"], p["lon"], r["lat"], r["lon"]) <= 80:
                used.add(r["id"])
                matched = True
                if mine == theirs and r["hours"]:
                    exact_hours.add(r["hours"])
        out.append({**p, "hours": next(iter(exact_hours)) if len(exact_hours) == 1 else None, "on_osm": matched})
    for r in near:
        if r["kind"] != "hours" and r["id"] not in used:
            out.append({"id": f"osm-{r['id']}", "name": r["name"], "kind": r["kind"], "category": r["category"], "lat": r["lat"], "lon": r["lon"],
                        "address": "", "hours": r["hours"] or None})
    return out


# ---------------------------------------------------------------- 찾기

def osm_only(lat, lon, radius, kind):
    """공공데이터 서버가 늦거나 멈췄을 때 바로 줄 수 있는 곳: 공원, 전시, 시장, 도서관"""
    return [p for p in curate(_with_osm([], lat, lon, radius)) if p["kind"] in KINDS[kind] and meters(lat, lon, p["lat"], p["lon"]) <= radius]


def search(lat, lon, radius, kind, opener=_open, now=time.time, wait=WAIT_SECONDS):
    """[{id, name, kind, category, lat, lon, address, hours}]. hours는 OpenStreetMap에 적힌 그대로이고, 모르면 None"""
    cell = cell_of(lat, lon)
    try:
        if has_national_file():
            places = _merged[cell][1] if cell in _merged else _from_file(cell[0] * GRID, cell[1] * GRID, CELL_RADIUS)
        else:
            places = _cell(cell, opener, now, min(wait, 3) if kind == "see" else wait, (lat, lon))
    except PlacesError:
        if kind != "see":       # 구경할 곳은 대부분 지도 자료에 있다
            raise
        return osm_only(lat, lon, radius, kind)
    return [p for p in _merge(cell, places) if p["kind"] in KINDS[kind] and meters(lat, lon, p["lat"], p["lon"]) <= radius]


def _merge(cell, places):
    """칸 하나를 지도 자료와 합친다. 가게가 많은 곳은 0.2초쯤 걸려서 한 번만 한다."""
    known = _merged.get(cell)
    if known and known[1] is places or known and known[0] is places:
        return known[1]
    whole = _with_osm([{**p, "name": quality.tidy_name(p["name"])} for p in places], cell[0] * GRID, cell[1] * GRID, CELL_RADIUS)
    whole = curate(whole)
    if len(_merged) > 60:
        _merged.clear()
    _merged[cell] = (places, whole)
    return whole


def curate(places):
    """목적마다 맞는 정도를 붙이고, 어디에도 안 맞는 곳(고시원 등)과 겹쳐 등록된 곳을 뺀다."""
    names, out = {}, []
    # 영업시간을 아는 쪽을 남기려고 먼저 본다.
    for p in sorted(places, key=lambda p: not p.get("hours")):
        p = {**p, "name": quality.tidy_name(p["name"])}
        if p["kind"] == "restaurant":
            p["category"] = quality.true_category(p["name"], p.get("category"))
        p["fits"] = quality.fits(p)
        if not any(p["fits"].values()):
            continue
        twins = names.setdefault((quality.same_name(p["name"]), p["kind"]), [])
        if any(meters(p["lat"], p["lon"], t["lat"], t["lon"]) <= 80 for t in twins):
            continue
        twins.append(p)
        out.append(p)
    return out


def trim(places, lat, lon, per_kind=80, per_category=6):
    """휴대폰으로 보낼 만큼만: 종류마다 가까운 곳부터. 드문 업종(국밥, 곱창 등)은 멀어도 몇 곳씩 남긴다."""
    kinds, seen = {}, {}
    for p in sorted(places, key=lambda p: meters(lat, lon, p["lat"], p["lon"])):
        group = kinds.setdefault(p["kind"], [])
        category = (p["kind"], p.get("category"))
        seen[category] = seen.get(category, 0) + 1
        if len(group) < per_kind or (p.get("category") and seen[category] <= per_category):
            group.append(p)
    return [p for group in kinds.values() for p in group]
