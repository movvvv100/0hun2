"""OpenStreetMap에서 전국의 구경할 곳과 영업시간(data/osm_korea.csv), 출발점으로 쓸 역·동네 이름(data/spots.csv)을 한 번 내려받는다.

python3 build_osm.py            내려받아서 만들기 (몇 달에 한 번이면 충분하다. 앱이 쓸 때마다 부르지 않는다)
python3 build_osm.py raw.json spots.json   이미 받은 파일로 만들기

데이터: © OpenStreetMap contributors, ODbL 1.0 (https://www.openstreetmap.org/copyright)
"""
import csv
import json
import math
import re
import sys
import urllib.parse
import urllib.request
from pathlib import Path

import hours

OUT = Path(__file__).parent / "data" / "osm_korea.csv"
QUERY = """[out:json][timeout:170][maxsize:1000000000];area["ISO3166-1"="KR"]["admin_level"="2"]->.k;(
nwr(area.k)["tourism"~"^(museum|gallery|attraction|viewpoint)$"]["name"];
nwr(area.k)["leisure"~"^(park|garden)$"]["name"];
nwr(area.k)["amenity"~"^(library|theatre|cinema|arts_centre|marketplace)$"]["name"];
nwr(area.k)["amenity"~"^(cafe|restaurant|fast_food|ice_cream)$"]["name"]["opening_hours"];
nwr(area.k)["shop"~"^(bakery|coffee|pastry|confectionery)$"]["name"]["opening_hours"];
);out center tags;"""
SPOT_QUERY = """[out:json][timeout:120];area["ISO3166-1"="KR"]["admin_level"="2"]->.k;(
node(area.k)["railway"="station"]["name"];
node(area.k)["place"~"^(city|town|suburb|quarter|neighbourhood)$"]["name"];
nwr(area.k)["aeroway"="aerodrome"]["name"]["iata"];
nwr(area.k)["amenity"~"^(university|bus_station)$"]["name"];
);out center tags;"""
KINDS = {"museum": "culture", "gallery": "culture", "attraction": "culture", "viewpoint": "park", "park": "park", "garden": "park",
         "library": "library", "theatre": "culture", "cinema": "culture", "arts_centre": "culture", "marketplace": "market"}
LABELS = {"museum": "박물관", "gallery": "갤러리", "attraction": "명소", "viewpoint": "전망", "park": "공원", "garden": "정원", "library": "도서관",
          "theatre": "공연장", "cinema": "영화관", "arts_centre": "문화공간", "marketplace": "시장"}
# 여행자가 들를 곳이 아닌 것
SKIP = re.compile("놀이터|테니스|족구|게이트볼|배드민턴|풋살|축구장|야구장|운동장|체육시설|운동기구|쉼터|어린이|유아|유치원|초등학교|중학교|고등학교|촬영|아파트|주차")


def rows(elements):
    for e in elements:
        t = e["tags"]
        tag = next((t[k] for k in ("tourism", "amenity", "leisure") if t.get(k) in KINDS), None)
        name = " ".join((t.get("name:ko") or t["name"]).split())
        text = t.get("opening_hours", "").strip()
        text = text if hours.parse(text) else ""
        at = e if "lat" in e else e.get("center")
        if not at or not name or not re.search("[가-힣A-Za-z]", name):
            continue
        if tag:
            if tag in ("attraction", "viewpoint") and not re.search("[가-힣]", name):
                continue        # 외국어로만 적힌 명소는 설명문인 경우가 많다
            if SKIP.search(name) or t.get("access") in ("private", "no"):
                continue
            yield f"{e['type'][0]}{e['id']}", name, KINDS[tag], LABELS[tag], f"{at['lat']:.5f}", f"{at['lon']:.5f}", text
        elif text:      # 가게는 영업시간을 붙이는 데만 쓴다
            yield f"{e['type'][0]}{e['id']}", name, "hours", "", f"{at['lat']:.5f}", f"{at['lon']:.5f}", text


BIG = {"서울": 0.4, "부산": 0.5, "대구": 0.5, "인천": 0.6, "대전": 0.6, "광주": 0.6, "울산": 0.6}      # 넓은 도시는 시청이 멀어도 그 도시로 본다


def spots(elements):
    """(이름, 지역, 위도, 경도). 지역은 가장 가까운 시의 이름으로, 같은 이름의 동네를 구분하는 데 쓴다."""
    found = []
    for e in elements:
        t, at = e["tags"], e if "lat" in e else e.get("center")
        name = " ".join((t.get("name:ko") or t["name"]).split())
        if not at or not re.search("[가-힣]", name):
            continue
        if t.get("railway") == "station":
            name = re.sub(r"\s*\(.*\)$", "", name)
            name += "" if name.endswith("역") else "역"
        rank = 0 if t.get("railway") else 1 if t.get("place") == "city" or "aeroway" in t else 2 if "place" in t else 3
        found.append((rank, name, at["lat"], at["lon"], t.get("place") == "city"))
    cities = [(n, a, o) for _, n, a, o, is_city in found if is_city]
    out = []
    for rank, name, lat, lon, _ in sorted(found):
        if any(name == o[1] and abs(lat - o[3]) + abs(lon - o[4]) < 0.012 for o in out[-40:]):
            continue        # 노선마다 따로 적힌 같은 역
        near = min(cities, key=lambda c: math.hypot(c[1] - lat, (c[2] - lon) * 0.8) * BIG.get(c[0][:2], 1), default=("",))[0]
        out.append((rank, name, near, round(lat, 5), round(lon, 5)))
    return out


def download(query):
    request = urllib.request.Request("https://overpass-api.de/api/interpreter", urllib.parse.urlencode({"data": query}).encode(),
                                     {"User-Agent": "LOCALMATE-student-project/1.0"})
    with urllib.request.urlopen(request, timeout=240) as r:
        return json.load(r)


def main():
    if len(sys.argv) > 2:
        raw, places = (json.loads(Path(p).read_text(encoding="utf-8")) for p in sys.argv[1:3])
    else:
        raw, places = download(QUERY), download(SPOT_QUERY)
    named = spots(places["elements"])
    if len(named) > 3000:
        with OUT.with_name("spots.csv").open("w", encoding="utf-8", newline="") as f:
            f.write(f"# (c) OpenStreetMap contributors, ODbL 1.0, {places['osm3s']['timestamp_osm_base']}\n")
            w = csv.writer(f, lineterminator="\n")
            w.writerow(("rank", "name", "region", "lat", "lon"))
            w.writerows(named)
        print(f"출발점 이름 {len(named)}개를 저장했어요.")
    found = sorted(set(rows(raw["elements"])), key=lambda x: (float(x[4]), x[0]))
    if len(found) < 5000:
        raise SystemExit(f"{len(found)}곳뿐이라 저장하지 않았어요. 잠시 뒤 다시 해 주세요.")
    with OUT.open("w", encoding="utf-8", newline="") as f:
        f.write(f"# (c) OpenStreetMap contributors, ODbL 1.0, {raw['osm3s']['timestamp_osm_base']}\n")
        w = csv.writer(f, lineterminator="\n")
        w.writerow(("id", "name", "kind", "category", "lat", "lon", "hours"))
        w.writerows(found)
    print(f"{len(found)}곳을 저장했어요. 영업시간이 있는 곳 {sum(bool(x[6]) for x in found)}곳")


if __name__ == "__main__":
    main()
