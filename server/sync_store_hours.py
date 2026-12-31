"""공식 매장 안내와 저장된 상가 자료를 대조한다. 기본 실행은 미리보기다."""
from __future__ import annotations

import argparse
import csv
import datetime as dt
import gzip
import http.client
import html
import itertools
import json
import os
import re
import sqlite3
import sys
import tempfile
import urllib.request
from collections import Counter, defaultdict
from pathlib import Path

import brand_hours
import hours
import public_places
import quality

CATALOG = "https://www.coffeebeankorea.com/store/petstore_data2.asp"
DETAIL = "https://www.coffeebeankorea.com/store/store_mobile_popup.asp?StoreNo="
TABLE = Path(__file__).parent / "data" / "store_hours.csv"
FIELDS = ["id", "name", "address", "hours", "last_order", "checked", "source"]
KST = dt.timezone(dt.timedelta(hours=9))
LIMIT = 4_000_000
DAYS = "월화수목금토일"


def download():
    request = urllib.request.Request(CATALOG, headers={"User-Agent": "LOCALMATE-store-hours/1.0"})
    with urllib.request.urlopen(request, timeout=20) as response:
        data = response.read(LIMIT + 1)
        charset = response.headers.get_content_charset() or "utf-8-sig"
    if len(data) > LIMIT:
        raise ValueError("공식 목록 크기 초과")
    return data.decode(charset)


def parse_catalog(text):
    """공개 목록의 작은따옴표 필드만 읽는다. 스크립트 실행이나 매장별 추가 요청이 없다."""
    text = text.strip().rstrip(";").strip()
    if not text.startswith("[") or not text.endswith("]"):
        raise ValueError("공식 목록 형식 오류")
    records = {}
    parts = re.split(r"\{\s*StoreNo\s*:", text)
    if parts[0].strip() != "[" or len(parts) - 1 != text.count("StoreNo"):
        raise ValueError("공식 매장 목록 형식 변경")
    for part in parts[1:]:
        fields = dict(re.findall(r"(Store\w+)\s*:\s*'([^']*)'\s*(?=[,}])", "StoreNo:" + part))
        number = fields["StoreNo"]
        if not re.fullmatch("[0-9]+", number) or number in records:
            raise ValueError("공식 매장 번호 누락 또는 중복")
        records[number] = {key: html.unescape(fields["Store" + key]).strip()
                           for key in ("Name", "Address", "Opendate", "LAT", "LNG", "ShortDesc")}
    if not records:
        raise ValueError("공식 매장 목록이 비어 있습니다")
    return records


def weekdays(label):
    label = label.replace("요일", "").replace("평일", "월-금").replace("주말", "토-일").replace("매일", "월-일")
    for group in re.split(r"[,/&.·]|및", label):
        if group in ("공휴일", "공"):
            continue  # 공휴일은 평일/주말로 추정하지 않는다.
        if not re.fullmatch(r"[월화수목금토일](-[월화수목금토일])?", group):
            raise ValueError("요일 구분 확인 필요")
        first, last = DAYS.index(group[0]), DAYS.index(group[-1])
        for offset in range((last - first) % 7 + 1):
            yield (first + offset) % 7


def schedule(text):
    """매일의 시간대가 하나이고 7일 모두 명시된 일반 시간표만 사용한다."""
    week = {}
    for raw in re.split(r"[|ㅣIl]", text):
        rule = re.sub(r"\s+", "", raw).replace("~", "-")
        if not rule:
            continue
        match = re.fullmatch(r"([^0-9:]+):?(?:(\d{1,2}):([0-5]\d)-(\d{1,2}):([0-5]\d)|휴점|휴무)", rule)
        if not match:
            raise ValueError("예외 안내 또는 영업시간 형식 확인 필요")
        span = None
        if match[2]:
            h1, m1, h2, m2 = map(int, match.groups()[1:])
            if not 60 * h1 + m1 < 60 * h2 + m2 <= 1440:
                raise ValueError("시각 범위 확인 필요")
            span = f"{h1:02}:{m1:02}-{h2:02}:{m2:02}"
        for day in weekdays(match[1]):
            if day in week:
                raise ValueError("요일 중복")
            week[day] = span
    if len(week) != 7 or not any(week.values()):
        raise ValueError("요일 누락 또는 휴점")
    parts = []
    for span, group in itertools.groupby(range(7), key=week.get):
        days = list(group)
        if span:
            start, end = hours.DAYS[days[0]], hours.DAYS[days[-1]]
            parts.append((start if start == end else f"{start}-{end}") + " " + span)
    return "; ".join(parts)


def shops(national, all_cafes=False):
    if national:
        uri = public_places.SHOPS_DB.resolve().as_uri() + "?mode=ro"
        db = sqlite3.connect(uri, uri=True)
        try:
            query = "SELECT id, name, address, lat, lon FROM shops WHERE kind='cafe'"
            yield from db.execute(query if all_cafes else query + " AND name LIKE '%커피빈%'")
        finally:
            db.close()
    else:
        for path in sorted(public_places.WARM_DIR.glob("*.json.gz")):
            with gzip.open(path, "rt", encoding="utf-8") as file:
                cell = json.load(file)
            indices = [cell["fields"].index(k) for k in ("id", "name", "address", "lat", "lon", "kind")]
            for row in cell["rows"]:
                pid, name, address, lat, lon, kind = (row[i] for i in indices)
                if kind == "cafe" and (all_cafes or "커피빈" in name):
                    yield pid, name, address, lat, lon


def branch(name):
    compact = "".join(name.split()).upper()
    return compact.removeprefix("커피빈").removeprefix("커피서울").removeprefix("코리아").removesuffix("코리아").removesuffix("점")


def street(address):
    # 도로명과 건물 번호까지 맞춘다. 층/호수는 생략하되 55와 550, 55-1은 구별한다.
    short = re.sub(r"^(서울특별시|서울시|부산광역시|부산시|인천광역시|인천시|대전광역시|대전시|대구광역시|대구시|광주광역시|울산광역시)\s*", lambda m: m[1][:2], address)
    return re.sub(r"\s+", "", short)


def same_place(shop, store):
    pid, name, address, lat, lon = shop
    if not address or not re.search(r"(?:로|길|대로)\s*\d+(?:-\d+)?$", address):
        return False
    # 1층 앞의 공백을 지우면 건물번호가 10에서 101로 변하므로 원문에서 경계를 검사한다.
    base = street(address)
    official = store["Address"]
    boundaries = [m.start() for m in re.finditer(r"(?=\s(?!\s*-\d)|[,(]|$)", official)]
    return (any(street(official[:i]) == base for i in boundaries) and
            public_places.meters(lat, lon, float(store["LAT"]), float(store["LNG"])) <= 120)


def existing_index(existing):
    rows = {row["id"]: row for row in existing}
    if len(rows) != len(existing) or not all(rows):
        raise ValueError("기존 매장 ID 중복")
    for row in existing:
        if None in row or None in row.values() or not hours.parse(row["hours"]):
            raise ValueError("기존 시간표 형식 확인 필요")
        dt.date.fromisoformat(row["checked"])
    sources = {r["source"]: r["id"] for r in existing}
    if len({r["source"] for r in existing if r["source"].startswith(DETAIL)}) != sum(
            r["source"].startswith(DETAIL) for r in existing):
        raise ValueError("기존 커피빈 출처 중복")
    return rows, sources


def reconcile(catalog, places, existing, today):
    by_name = defaultdict(set)
    for pid, name, address, lat, lon in places:
        # public_places._merge와 curate에서 상호를 두 번 정리한다.
        name = quality.tidy_name(quality.tidy_name(name))
        if name.startswith("커피빈") and branch(name):
            by_name[branch(name)].add((pid, name, address, lat, lon))
    rows, sources = existing_index(existing)
    report, candidates = [], []
    for number, store in catalog.items():
        source = DETAIL + number
        matches = by_name.get(branch(store["Name"]), ())
        if not matches and source not in sources:
            continue
        entry = {"store": store["Name"], "source": source, "status": "보류"}
        report.append(entry)
        try:
            matched = [p for p in matches if same_place(p, store)]
            if len(matched) != 1:
                raise ValueError("주소·좌표 불일치 또는 중복")
            pid, name, address, _, _ = matched[0]
            old = rows.get(pid)
            if sources.get(source, pid) != pid or old and (
                old["source"] != source or old["last_order"] or old["name"] != name or
                old["address"] != address or old["checked"] > today):
                raise ValueError("기존 지점·출처·주문 마감·확인일 대조 필요")
            if re.search(r"영업|휴무|휴점|주문|오더|브레이크|휴업|폐점|임직원", store["ShortDesc"]):
                raise ValueError("별도 운영 안내 확인 필요")
            if "스마트워크센터" in store["Address"]:
                raise ValueError("일반인 출입 여부 확인 필요")
            new = schedule(store["Opendate"])
            entry.update(id=pid, previous=old["hours"] if old else None, hours=new)
            candidates.append((entry, dict(id=pid, name=name, address=address, hours=new,
                                           last_order="", checked=today, source=source)))
        except ValueError as exc:
            entry["reason"] = str(exc)
    counts = Counter(row["id"] for _, row in candidates)
    for entry, row in candidates:
        if counts[row["id"]] != 1:
            entry["reason"] = "한 상가에 공식 지점 여러 개"
            continue
        before = entry["previous"]
        entry["status"] = "신규" if not before else "재확인" if hours.parse(before) == hours.parse(row["hours"]) else "변경"
        if entry["status"] == "재확인":
            row["hours"] = before
        rows[row["id"]] = row
    for source, pid in sources.items():
        if source.startswith(DETAIL) and source[len(DETAIL):] not in catalog:
            report.append(dict(store=rows[pid]["name"], source=source, status="보류", reason="목록에서 찾지 못함"))
    return list(rows.values()), report


def write_table(path, rows):
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", newline="", dir=path.parent, delete=False) as f:
        temp = Path(f.name)
        try:
            writer = csv.DictWriter(f, FIELDS, lineterminator="\n")
            writer.writeheader()
            writer.writerows(rows)
            f.close()
            temp.chmod(0o644)
            os.replace(temp, path)
        finally:
            temp.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--reviewed", type=Path, help="직접 확인한 신규 카페 지점 CSV 대조 (오프라인)")
    mode.add_argument("--all-brands", action="store_true", help="커피빈과 등록된 브랜드 지점 안내를 함께 대조")
    parser.add_argument("--national", action="store_true", help="기본 저장 자료 대신 전국 상가 SQLite 사용")
    parser.add_argument("--apply", action="store_true", help="검증을 통과한 행을 기존 시간표에 반영")
    parser.add_argument("--output", type=Path, help="검토용 JSON과 제안 CSV를 저장할 폴더")
    args = parser.parse_args()
    today = dt.datetime.now(KST).date().isoformat()
    try:
        if args.output and args.output.resolve() == TABLE.parent.resolve():
            raise ValueError("검토 폴더는 원본 데이터 폴더와 분리하세요")
        original = TABLE.read_bytes()
        with TABLE.open(encoding="utf-8", newline="") as f:
            reader = csv.DictReader(f)
            if reader.fieldnames != FIELDS:
                raise ValueError("시간표 열 확인 필요")
            existing = list(reader)
        if args.reviewed:
            if args.output and args.reviewed.resolve() in {(args.output / f).resolve() for f in (TABLE.name, "review.json")}:
                raise ValueError("입력과 출력 파일을 분리하세요")
            existing_index(existing)
            places = list(shops(args.national, True))
            with args.reviewed.open(encoding="utf-8-sig", newline="") as f:
                reader = csv.DictReader(f)
                if reader.fieldnames != FIELDS:
                    raise ValueError("검토 입력 열 확인 필요")
                records = [r for r in reader if any(r.get(k) for k in ("hours", "last_order", "checked", "source"))]
            rows, report = brand_hours.reviewed(records, places, existing, today, schedule)
            source, total = "직접 확인", len(records)
        else:
            try:
                catalog = parse_catalog(download())
            except brand_hours.NETWORK_ERRORS:
                if not args.all_brands:
                    raise
                catalog = {}
            places = shops(args.national, args.all_brands)
            if args.all_brands:
                places = list(places)
            rows, report = reconcile(catalog, (p for p in places if "커피빈" in p[1]), existing, today)
            if not catalog:
                report = [dict(store="커피빈", source=CATALOG, status="보류", reason="공식 목록 조회 또는 해석 실패")]
            if args.all_brands:
                rows, extra = brand_hours.collect(brand_hours.registry(), places, rows, today, schedule)
                report.extend(extra)
            source, total = CATALOG, len(catalog)
        if args.all_brands or args.reviewed:
            summary, pending = brand_hours.inventory(places, rows, report)
            print(f"카페 {len(summary)}개 브랜드 대조 · 공식 시간표 미연결 {len(pending)}곳")
        counts = Counter(r["status"] for r in report)
        print(today, f"대조 결과 {len(report)}건", *[f"{k} {counts[k]}곳" for k in ("신규", "변경", "재확인", "보류")])
        for item in report:
            if item["status"] != "재확인":
                print(item["status"], item["store"], item.get("reason") or item["hours"])
        if not any(r["status"] != "보류" for r in report):
            raise ValueError("검증을 통과한 매장이 없습니다")
        if args.output:
            args.output.mkdir(parents=True, exist_ok=True)
            write_table(args.output / TABLE.name, rows)
            data = dict(date=today, source=source, total=total, counts=dict(counts), results=report)
            if args.all_brands or args.reviewed:
                data.update(brands=summary, pending=pending)
                if args.all_brands:
                    data.update(source="등록 지점 및 커피빈", total=len(report), catalog=CATALOG, catalog_total=len(catalog))
                    write_table(args.output / "pending.csv",
                                ({k: r[k] for k in ("id", "name", "address")} for r in pending))
            (args.output / "review.json").write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        if args.apply:
            if original != TABLE.read_bytes():
                raise ValueError("수집 도중 시간표가 바뀌었습니다. 다시 실행하세요")
            write_table(TABLE, rows)
            print("반영 완료. 실행 중인 서버는 재시작 후 적용됩니다.")
        return 0
    except (OSError, ValueError, LookupError, http.client.HTTPException, sqlite3.Error, csv.Error) as exc:
        print(f"수집 중단 · {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
