"""공식 지점·입점 시설의 정규 시간표만 읽는다. 등록된 매장과 페이지의 표식을 모두 대조한다."""
from __future__ import annotations

import csv
import datetime as dt
import http.client
import re
import time
import unicodedata
import urllib.request
from collections import Counter, defaultdict
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import urlsplit

import hours
import quality

REGISTRY = Path(__file__).parent / "data" / "brand_sources.csv"
CLOCK = r"\d{1,2}:[0-5]\d"
SPAN = rf"{CLOCK}[~-]{CLOCK}"
NETWORK_ERRORS = (OSError, LookupError, ValueError, http.client.HTTPException)


class VisibleText(HTMLParser):
    def __init__(self):
        super().__init__()
        self.hidden = 0
        self.parts = []

    def handle_starttag(self, tag, attrs):
        if tag in ("script", "style", "noscript", "template"):
            self.hidden += 1

    def handle_endtag(self, tag):
        if tag in ("script", "style", "noscript", "template"):
            self.hidden = max(0, self.hidden - 1)

    def handle_data(self, data):
        if not self.hidden:
            self.parts.append(data)


def visible(page):
    reader = VisibleText()
    reader.feed(page)
    reader.close()
    return re.sub(r"\s+", "", unicodedata.normalize("NFKC", "".join(reader.parts)))


def one(pattern, text):
    matches = list(re.finditer(pattern, text))
    if len(matches) != 1:
        raise ValueError("지점·운영 안내 누락 또는 중복")
    return matches[0].groups()


def arcade(text, marker):
    raw, off = one(r"상가명" + re.escape(marker) + r"영업시간(.+?)휴무안내(.*?)업종", text)
    if re.fullmatch(SPAN, raw):
        rule = "매일" + raw
    else:
        weekday, weekend = one(rf"^평일({SPAN})주말({SPAN})$", raw)
        rule = f"평일{weekday}|주말{weekend}"
    if off == "매주일요일,명절당일(구정,추석)":
        rule = rule.replace("주말", "토").replace("매일", "월-토") + "|일휴무"
    elif off == "첫째,셋째월요일":
        return rule, "", hours.MONTHLY_OFF
    elif off not in ("연중무휴", "명절당일(구정,추석)"):
        raise ValueError("휴무일 확인 필요")
    return rule, "", ""


def paul(text, marker):
    notice, raw = one(re.escape(marker) + r"매장안내사항(.*?)매장주소.+?전화번호[\d-]+영업시간(.+?)매장서비스", text)
    if notice not in ("", "설날추석당일은휴점합니다.", "매장위치-지하철수서역3번출구내통로(현대벤처빌지하)"):
        raise ValueError("별도 매장 안내 확인 필요")
    parts = re.findall(rf"[월화수목금토일공휴,~\-]+:{SPAN}", raw)
    if not parts or "".join(parts) != raw:
        raise ValueError("예외 영업시간 또는 주문 마감 확인 필요")
    return "|".join(parts), "", ""


def ipark(text, marker):
    base, extended, info = one(re.escape(marker) + rf"영업시간정상영업({SPAN})연장영업(.*?)연락처.*?매장소개(.*)", text)
    if extended not in (":~:", base, base + "금,토,법정공휴일"):
        raise ValueError("연장 영업일 확인 필요")
    rule, order = "매일" + base, ""
    if "오픈시간" in info:
        week, weekend = one(rf"오픈시간:평일({CLOCK}),주말({CLOCK})", info)
        start, end = re.split("[~-]", base)
        if start != week:
            raise ValueError("평일 개점 시각 불일치")
        rule = f"평일{base}|주말{weekend}~{end}"
    if "라스트오더" in info:
        order, = one(rf"라스트오더:({CLOCK})(?![\d:])", info)
    rest = re.sub(rf"오픈시간:평일{CLOCK},주말{CLOCK}|라스트오더:{CLOCK}", "", info)
    if re.search(r"휴무|휴점|마감|오더|영업시간|오픈시간|lastorder|\d+:\d+", rest, re.I):
        raise ValueError("매장 소개의 예외 안내 확인 필요")
    return rule, order, ""


def starcity(text, marker):
    early, late = one(rf"스타벅스STARBUCKS영업시간({SPAN})월,화,수,목,일({SPAN})금,토전화번호", text)
    return f"일-목{early}|금,토{late}", "", ""


def hospital(text, marker):
    if marker == "연세암병원지하1층아케이드":
        span, = one(r"카페\(스타벅스\)[^:]{0,40}위치:" + marker + rf"영업시간:({SPAN})\(연중무휴\)Tel:", text)
        return "매일" + span, "", ""
    if marker == "치과대학병원2층로비공간":
        normal, wed, sat = one(r"카페\(매머드커피\)[^:]{0,40}영업시간:"
                               rf"({SPAN})({SPAN})\(수요일\)({SPAN})\(토요일\)\(일요일및공휴일휴무\)위치:" + marker, text)
        return f"월,화,목,금{normal}|수{wed}|토{sat}|일휴무", "", ""
    raise ValueError("등록되지 않은 병원 내 지점")


def hotel(text, marker):
    span, order = one(r"호텔에서직접운영하는[^:]{0,30}투썸플레이스[^:]{0,90}위치1층l좌석수44석l영업시간"
                      rf"({SPAN})\(LastOrder({CLOCK})\)l문의051-678-1100", text)
    return "매일" + span, order, ""


def onion(text, marker):
    ampm = rf"({CLOCK}(?:am|pm))"
    raw = one(re.escape(marker) + rf"STOREHOURSMonday-Friday:{ampm}-{ampm}Weekends&Holidays:{ampm}-{ampm}"
              rf"\(LastOrder:{ampm}\)STORETELEPHONE", text)
    def convert(value):
        hour = int(value.split(":")[0])
        if not 1 <= hour <= 12:
            raise ValueError("12시간 표기 확인 필요")
        return f"{hour % 12 + (12 if value.endswith('pm') else 0):02}" + value[-5:-2]
    a, b, c, d, order = map(convert, raw)
    return f"평일{a}-{b}|주말{c}-{d}", order, ""


PARSERS = {
    "sisul.or.kr": arcade, "www.sisul.or.kr": arcade,
    "www.baristapaulbassett.co.kr": paul, "gw.iparkmall.co.kr": ipark,
    "www.starctmall.com": starcity, "sev.severance.healthcare": hospital,
    "www.crownharborhotel.com": hotel, "www.onionkr.com": onion,
}


def download_page(url):
    req = urllib.request.Request(url, headers={"User-Agent": "LOCALMATE-store-hours/1.0"})
    with urllib.request.urlopen(req, timeout=10) as response:
        if urlsplit(response.geturl()).netloc != urlsplit(url).netloc or not response.geturl().startswith("https://"):
            raise ValueError("출처 주소 변경")
        data = response.read(2_000_001)
        charset = response.headers.get_content_charset() or "utf-8-sig"
    if len(data) > 2_000_000:
        raise ValueError("페이지 크기 초과")
    try:
        return data.decode(charset)
    except UnicodeDecodeError:
        return data.decode("cp949")


def registry():
    with REGISTRY.open(encoding="utf-8", newline="") as f:
        entries = list(csv.DictReader(f))
    ids, keys = set(), set()
    for r in entries:
        url = urlsplit(r["source"])
        key = r["source"], r["marker"]
        if (url.scheme != "https" or url.netloc not in PARSERS or not all(r.values())
                or r["id"] in ids or key in keys):
            raise ValueError("등록 지점·출처 중복 또는 형식 오류")
        ids.add(r["id"])
        keys.add(key)
    return entries


def validate_order(new, order):
    if not order:
        return ""
    if not re.fullmatch(CLOCK, order):
        raise ValueError("주문 마감 형식 확인 필요")
    h, m = map(int, order.split(":"))
    if any(spans and not spans[0][0] < 60 * h + m <= spans[0][1] for spans in hours.parse(new).values()):
        raise ValueError("주문 마감 시각 범위 확인 필요")
    return f"{h:02}:{m:02}"


def collect(entries, places, existing, today, schedule):
    identities = defaultdict(set)
    wanted = {r["id"] for r in entries}
    for pid, name, address, *_ in places:
        if pid in wanted:
            identities[pid].add((quality.tidy_name(quality.tidy_name(name)), address))
    rows = {r["id"]: r for r in existing}
    pages, report, last_fetch = {}, [], {}
    for r in entries:
        pid, url, name, address = (r[k] for k in ("id", "source", "name", "address"))
        host = urlsplit(url).netloc
        old = rows.get(pid)
        entry = dict(id=pid, store=name, source=url, status="보류")
        report.append(entry)
        try:
            if identities[pid] != {(name, address)}:
                raise ValueError("상가 자료의 지점·주소 불일치 또는 누락")
            if old and (old["source"] != url or old["name"] != name or old["address"] != address or old["checked"] > today):
                raise ValueError("기존 지점·출처·확인일 확인 필요")
            if url not in pages:
                domain = host.removeprefix("www.")
                if domain in last_fetch:
                    time.sleep(max(0, last_fetch[domain] + 0.5 - time.monotonic()))
                last_fetch[domain] = time.monotonic()
                try:
                    pages[url] = visible(download_page(url))
                except NETWORK_ERRORS:
                    pages[url] = None
            text = pages[url]
            if not text:
                raise ValueError("공식 페이지 조회 실패")
            if r["marker"] not in text:
                raise ValueError("지점 표식 불일치")
            raw, order, extra = PARSERS[host](text, r["marker"])
            new = schedule(raw) + extra
            order = validate_order(new, order)
            if not order and old and old["last_order"]:
                raise ValueError("기존 주문 마감 정보 누락")
            status = "신규" if not old else "재확인" if (old["hours"], old["last_order"]) == (new, order) else "변경"
            entry.update(hours=new, last_order=order, status=status, previous=old and old["hours"],
                         previous_last_order=old and old["last_order"])
            rows[pid] = dict(id=pid, name=name, address=address, source=url, checked=today, hours=new, last_order=order)
        except ValueError as exc:
            entry["reason"] = str(exc)
    return list(rows.values()), report


# 상호 표기가 다른 같은 체인은 한 번만 집계한다. 비슷한 독립 상호는 검토 대상으로만 쓴다.
ALIASES = {"메가MGC커피": "메가커피", "할리스커피": "할리스", "이디야": "이디야커피",
           "텐퍼센트스페셜티커피": "텐퍼센트커피", "매머드익스프레스": "매머드커피",
           "어니언컴퍼니": "어니언", "파스쿠치": "파스쿠찌"}
BRANDS = sorted(set(quality.SEATED + quality.TAKEOUT + ("공차", "던킨", "설빙", "고카페", "식물학"))
                | set(ALIASES), key=len, reverse=True)


def inventory(places, rows, report):
    """브랜드별 공식 시간표의 연결 범위. 기존 OSM 시간표와는 별도 집계한다."""
    linked = {r["id"]: r for r in rows}
    verified = {r["id"] for r in report if r["status"] != "보류"}
    seen, pending, stats = set(), [], defaultdict(Counter)
    for pid, name, address, *_ in places:
        if pid in seen:
            continue
        seen.add(pid)
        name = quality.tidy_name(quality.tidy_name(name))
        key = next((b for b in BRANDS if name.startswith(b)), None)
        if not key:
            continue
        brand = ALIASES.get(key, key)
        row = linked.get(pid)
        counts = stats[brand]
        counts["total"] += 1
        if row and (name, address) == (row["name"], row["address"]):
            counts["linked"] += 1
            counts["verified"] += int(pid in verified)
        else:
            pending.append(dict(brand=brand, id=pid, name=name, address=address))
    summary = {b: dict(total=c["total"], linked=c["linked"], verified=c["verified"],
                       missing=c["total"] - c["linked"]) for b, c in sorted(stats.items())}
    return summary, sorted(pending, key=lambda r: (r["brand"], r["name"], r["id"]))


def reviewed(records, places, existing, today, schedule):
    """담당자가 직접 확인한 신규 지점만 받는다. 입력 URL로 요청하거나 확인일을 갱신하지 않는다."""
    known = {r["id"] for r in existing}
    identities = defaultdict(set)
    for pid, name, address, *_ in places:
        identities[pid].add((quality.tidy_name(quality.tidy_name(name)), address))
    rows, report = list(existing), []
    ids = Counter(r["id"] for r in records)
    for row in records:
        pid, name, addr, source = (row[k] for k in ("id", "name", "address", "source"))
        entry = dict(id=pid, store=name, source=source, status="보류")
        report.append(entry)
        try:
            if None in row or None in row.values() or not pid or not name or not addr:
                raise ValueError("지점 정보 누락")
            if pid in known or ids[pid] != 1 or identities[pid] != {(name, addr)}:
                raise ValueError("기존 지점·중복 또는 상가 정보 불일치")
            url = urlsplit(source)
            if (not source.startswith("https://") or not url.hostname or "." not in url.hostname
                    or url.username is not None or re.search(r"\s", source)):
                raise ValueError("공식 출처 링크 확인 필요")
            checked = dt.date.fromisoformat(row["checked"])
            if checked.isoformat() != row["checked"] or not 0 <= (dt.date.fromisoformat(today) - checked).days < 90:
                raise ValueError("확인일 범위 오류")
            new = schedule(row["hours"])
            order = validate_order(new, row["last_order"])
            rows.append(dict(row, hours=new, last_order=order))
            entry.update(status="신규", hours=new, last_order=order, checked=row["checked"])
        except ValueError as exc:
            entry["reason"] = str(exc)
    return rows, report
