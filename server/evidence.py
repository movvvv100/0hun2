"""근거 입력표(CSV) -> SQLite -> planner.Place"""
from __future__ import annotations

import csv
import io
import re
import sqlite3
from datetime import date, datetime
from pathlib import Path

from planner import Place

ANCHOR_ID = "yongsan_pilot"
DAYS = ["월", "화", "수", "목", "금", "토", "일"]
COLUMNS = [
    "장소ID", "이름", "분류", "카카오맵URL", "직선거리_m",
    "비용_원", "비용_기준", "체류_분", "가는시간_분", "오는시간_분", "도보_측정방법",
    *DAYS, "임시휴무일", "차분함_시간대",
    "출처", "확인자", "확인일", "유효기한", "메모",
]
# 비어 있으면 추천에서 빠지는 칸
REQUIRED_FOR_PLAN = ["직선거리_m", "비용_원", "체류_분", "가는시간_분", "오는시간_분", "출처", "확인일", "유효기한"]


class ImportFailed(Exception):
    def __init__(self, errors):
        super().__init__("\n".join(errors))
        self.errors = errors


class EvidenceUnavailable(Exception):
    pass


def parse_int(text, minimum=0):
    if not text:
        return None
    if not re.fullmatch(r"\d{1,3}(,\d{3})+|\d+", text):
        raise ValueError(f"'{text}'은(는) 숫자만 적어 주세요")
    value = int(text.replace(",", ""))
    if value < minimum:
        raise ValueError(f"'{text}'은(는) {minimum} 이상이어야 해요")
    return value


def parse_date(text):
    if not text:
        return None
    m = re.fullmatch(r"(\d{4})[-./]\s?(\d{1,2})[-./]\s?(\d{1,2})\.?", text)
    try:
        return date(*map(int, m.groups())).isoformat()
    except (AttributeError, ValueError):
        raise ValueError(f"'{text}'은(는) 2026-12-26 형식으로 적어 주세요") from None


def parse_ranges(text):
    """'11:00-15:00, 17:00-21:00' -> [(660, 900), (1020, 1260)]. 자정을 넘기면 24:00까지로 자른다."""
    ranges = []
    for part in text.split(","):
        m = re.fullmatch(r"\s*(\d{1,2}):(\d{2})\s*[-~]\s*(\d{1,2}):(\d{2})\s*", part)
        if not m:
            raise ValueError(f"'{text}'은(는) 10:00-22:00 형식으로 적어 주세요")
        h1, m1, h2, m2 = map(int, m.groups())
        a, b = h1 * 60 + m1, h2 * 60 + m2
        if m1 > 59 or m2 > 59 or a >= 1440 or b > 1440:
            raise ValueError(f"'{text}'에 없는 시각이 있어요")
        if a == b:
            raise ValueError(f"'{text}'은(는) 시작과 끝이 같아요. 24시간이면 00:00-24:00으로 적어 주세요")
        ranges.append((a, b if b > a else 1440))
    return ranges


def import_csv(csv_path, db_path, kind):
    """CSV 전체를 검사한 뒤 한 번에 교체한다. 형식 오류가 하나라도 있으면 DB를 바꾸지 않는다.

    돌려주는 값: (장소 수, 빠진 칸 안내 목록)
    """
    if kind not in ("sample", "real"):
        raise ValueError("kind는 sample 또는 real")
    raw = Path(csv_path).read_bytes()
    try:
        text = raw.decode("utf-8-sig")
    except UnicodeDecodeError:
        text = raw.decode("cp949")      # 한글 엑셀의 기본 CSV 저장 방식
    reader = csv.DictReader(io.StringIO(text, newline=""))
    absent = [c for c in COLUMNS if c not in (reader.fieldnames or [])]
    if absent:
        raise ImportFailed([f"제목 줄에 없는 칸: {', '.join(absent)}"])

    parsed, errors, gaps, seen = [], [], [], set()
    for line, raw_row in enumerate(reader, start=2):
        row = {c: (raw_row.get(c) or "").strip() for c in COLUMNS}
        if not any(row.values()):
            continue
        where = f"{line}행 {row['이름'] or '(이름 없음)'}"

        def read(column, parser, *args):
            try:
                return parser(row[column], *args)
            except ValueError as e:
                errors.append(f"{where} · {column}: {e}")
                return None

        for column in ("장소ID", "이름", "분류"):
            if not row[column]:
                errors.append(f"{where} · {column}: 꼭 필요한 칸이에요")
        if row["장소ID"] and row["장소ID"] in seen:
            errors.append(f"{where} · 장소ID: '{row['장소ID']}'이(가) 중복돼요")
        seen.add(row["장소ID"])

        hours, unknown_days = [], []
        for weekday, day in enumerate(DAYS):
            if not row[day]:
                unknown_days.append(day)
            elif row[day] == "휴무":
                hours.append((weekday, None, None))
            else:
                hours += [(weekday, a, b) for a, b in read(day, parse_ranges) or []]
        calm = read("차분함_시간대", parse_ranges) if row["차분함_시간대"] else None
        if calm and len(calm) > 1:
            errors.append(f"{where} · 차분함_시간대: 한 구간만 적어 주세요")
        closed = []
        for item in filter(None, (x.strip() for x in row["임시휴무일"].split(","))):
            try:
                closed.append(parse_date(item))
            except ValueError as e:
                errors.append(f"{where} · 임시휴무일: {e}")
        checked, until = read("확인일", parse_date), read("유효기한", parse_date)
        if checked and until and until < checked:
            errors.append(f"{where} · 유효기한: 확인일보다 빨라요")

        parsed.append({
            "place": (row["장소ID"], row["이름"], row["분류"], row["카카오맵URL"] or None, read("직선거리_m", parse_int)),
            "evidence": (
                row["장소ID"], ANCHOR_ID, read("비용_원", parse_int), row["비용_기준"],
                read("체류_분", parse_int, 1), read("가는시간_분", parse_int), read("오는시간_분", parse_int),
                row["도보_측정방법"], calm[0][0] if calm else None, calm[0][1] if calm else None,
                row["출처"], row["확인자"], checked, until, row["메모"],
            ),
            "hours": [(row["장소ID"], *h) for h in hours],
            "closed": [(row["장소ID"], d) for d in closed],
        })
        missing = [c for c in REQUIRED_FOR_PLAN if not row[c]]
        if unknown_days:
            missing.append("영업시간(" + "·".join(unknown_days) + ")")
        if missing:
            gaps.append(f"{where}: {', '.join(missing)}")

    if errors:
        raise ImportFailed(errors)

    con = sqlite3.connect(db_path)
    try:
        con.executescript(Path(__file__).with_name("schema.sql").read_text(encoding="utf-8"))
        with con:
            for table in ("closed_dates", "hours", "evidence", "places", "meta"):
                con.execute(f"DELETE FROM {table}")
            con.execute("INSERT INTO meta VALUES ('kind', ?)", (kind,))
            for p in parsed:
                con.execute("INSERT INTO places VALUES (?,?,?,?,?)", p["place"])
                con.execute(f"INSERT INTO evidence VALUES ({','.join('?' * 15)})", p["evidence"])
                con.executemany("INSERT INTO hours VALUES (?,?,?,?)", p["hours"])
                con.executemany("INSERT INTO closed_dates VALUES (?,?)", p["closed"])
    finally:
        con.close()
    return len(parsed), gaps


def _rows(db_path, sql):
    if not Path(db_path).is_file():
        raise EvidenceUnavailable("근거 DB가 없어요")
    try:
        con = sqlite3.connect(db_path)
        con.row_factory = sqlite3.Row
        try:
            return con.execute(sql).fetchall()
        finally:
            con.close()
    except sqlite3.Error as e:
        raise EvidenceUnavailable(str(e)) from e


def data_kind(db_path):
    rows = _rows(db_path, "SELECT value FROM meta WHERE key = 'kind'")
    return rows[0]["value"] if rows else "real"


def search_table(db_path):
    """카카오 검색을 연결하기 전까지 쓰는 검색 대역. [{place_id, radial_m}]"""
    return [dict(r) for r in _rows(db_path, "SELECT place_id, radial_m FROM places ORDER BY place_id")]


def lookup(db_path, hits, when: datetime):
    """검색된 ID에만 근거를 붙인다. 돌려주는 값: [(Place, 화면용 상세)]"""
    today, now_min = when.date().isoformat(), when.hour * 60 + when.minute
    details = {r["place_id"]: dict(r) for r in _rows(
        db_path, "SELECT p.label, p.category, p.source_url, e.* FROM places p JOIN evidence e USING (place_id)")}
    hours: dict[str, list] = {}
    for r in _rows(db_path, "SELECT * FROM hours ORDER BY opens_min"):
        if r["weekday"] == when.weekday():
            hours.setdefault(r["place_id"], []).append((r["opens_min"], r["closes_min"]))
    closed = {r["place_id"] for r in _rows(db_path, "SELECT * FROM closed_dates") if r["closed_on"] == today}

    result, seen = [], set()
    for hit in hits:
        pid = hit["place_id"]
        if pid in seen or pid not in details:
            continue
        seen.add(pid)
        d = details[pid]
        arrival = now_min + (d["outbound_min"] or 0)
        windows = hours.get(pid)
        if pid in closed or (windows and windows[0][0] is None):
            window = (0, 0)
        elif windows:                   # 브레이크타임이 있으면 도착 시각이 속한 구간을 쓴다
            window = next((w for w in windows if w[0] <= arrival < w[1]), windows[0])
        else:
            window = None
        proven = (d["source_ref"] and d["checked_at"] and d["valid_until"]
                  and d["checked_at"] <= today <= d["valid_until"])
        calm = d["calm_from"] is not None and d["calm_from"] <= arrival < d["calm_to"]
        result.append((
            Place(pid, hit["radial_m"], d["dwell_min"], d["cost_krw"], d["outbound_min"], d["return_min"],
                  window, calm, f"{pid}@{d['checked_at']}" if proven else ""),
            d,
        ))
    return result
