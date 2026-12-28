"""전국 상가 파일을 앱이 바로 쓰는 data/shops.sqlite로 만든다. 만들고 나면 가게 검색에 인증키와 공공데이터 서버가 필요 없다.

1. https://www.data.go.kr/data/15083033/fileData.do 에서 파일(ZIP)을 받는다. 이용허락범위 제한 없음.
2. python3 build_shops.py ~/Downloads/받은파일.zip
"""
import csv
import io
import sqlite3
import sys
import zipfile
from pathlib import Path

import public_places as pp

COLUMNS = ("상가업소번호", "상호명", "지점명", "상권업종소분류코드", "상권업종소분류명", "위도", "경도", "도로명주소")


def tables(path):
    """ZIP 안의 CSV(또는 CSV 하나)를 한 표씩 연다. 한글 인코딩은 두 가지를 모두 받는다."""
    def reader(open_file):
        for encoding in ("utf-8-sig", "cp949"):
            try:
                with open_file() as f:
                    f.read(200_000).decode(encoding, "strict")
            except UnicodeDecodeError as e:
                if e.start < 199_990:       # 글자가 중간에 잘린 것은 인코딩 문제가 아니다
                    continue
            return csv.DictReader(io.TextIOWrapper(open_file(), encoding=encoding, errors="replace", newline=""))
        raise SystemExit("CSV의 글자를 읽지 못했어요.")
    if not zipfile.is_zipfile(path):
        yield path.name, reader(lambda: path.open("rb"))
        return
    with zipfile.ZipFile(path) as z:
        for name in z.namelist():
            if name.lower().endswith(".csv"):
                yield name, reader(lambda name=name: z.open(name))


def main():
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    source = Path(sys.argv[1]).expanduser()
    if not source.is_file():
        raise SystemExit("파일을 찾지 못했어요.")
    part = pp.SHOPS_DB.with_suffix(".part")
    part.unlink(missing_ok=True)
    db = sqlite3.connect(part)
    db.execute("CREATE TABLE shops (id TEXT PRIMARY KEY, name TEXT, kind TEXT, category TEXT, lat REAL, lon REAL, address TEXT) WITHOUT ROWID")
    regions, seen = set(), 0
    for name, rows in tables(source):
        missing = [c for c in COLUMNS if c not in (rows.fieldnames or [])]
        if missing:
            print(f"  건너뜀(칸이 다름): {name}")
            continue
        batch = []
        for r in rows:
            seen += 1
            p = pp.shop(*(r[c] for c in COLUMNS))
            if p:
                regions.add(r.get("시도코드") or r[COLUMNS[0]][:2])
                batch.append(tuple(p[k] for k in ("id", "name", "kind", "category", "lat", "lon", "address")))
        db.executemany("INSERT OR IGNORE INTO shops VALUES (?,?,?,?,?,?,?)", batch)
        print(f"  {name}: {len(batch)}곳", flush=True)
    count = db.execute("SELECT count(*) FROM shops").fetchone()[0]
    db.execute("CREATE INDEX place ON shops (lat, lon)")
    db.commit()
    db.execute("VACUUM")
    db.close()
    if len(regions) < 15:       # 일부 지역 파일을 전국 파일로 착각하면 다른 동네에서 0곳이 나온다
        part.unlink()
        raise SystemExit(f"시·도가 {len(regions)}개뿐이라 저장하지 않았어요. 전국 파일(ZIP)을 통째로 넣어 주세요.")
    part.replace(pp.SHOPS_DB)
    print(f"{seen}곳 가운데 {count}곳을 저장했어요 ({pp.SHOPS_DB.stat().st_size / 1e6:.0f}MB). 이제 서버를 다시 켜세요.")


if __name__ == "__main__":
    main()
