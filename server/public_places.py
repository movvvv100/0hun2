"""전국 가게 검색: 소상공인시장진흥공단 상가(상권)정보 API (공공데이터포털 15012005).

가게 이름·종류·위치만 있다. 영업시간·가격·조용한 정도는 들어 있지 않다.
"""
from __future__ import annotations

import json
import os
import re
import ssl
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

URL = "https://apis.data.go.kr/B553077/api/open/sdsc2/storeListInRadius"
ENV_FILE = Path(__file__).with_name(".env")
KEY_NAME = "DATA_GO_KR_KEY"
PAGE_SIZE = 1000
MAX_PAGES = 5
CACHE_SECONDS = 600

# 목적마다 필요한 업종만 부른다. (파라미터 이름, 업종 코드)
QUERIES = {
    "work": [("indsMclsCd", "I212"), ("indsMclsCd", "R102")],
    "coffee": [("indsMclsCd", "I212"), ("indsMclsCd", "I210")],
    "meal": [("indsLclsCd", "I2")],
    "see": [("indsMclsCd", "R102")],
    "any": [("indsLclsCd", "I2"), ("indsMclsCd", "R102")],
}
_cache: dict = {}


class PlacesError(Exception):
    """code는 앱에 전달하고, 설명은 이 Mac의 터미널에만 보여준다. 어느 쪽에도 키를 담지 않는다."""

    def __init__(self, code, hint):
        super().__init__(hint)
        self.code = code


def load_key():
    key = os.environ.get(KEY_NAME, "")
    if not key and ENV_FILE.is_file():
        for line in ENV_FILE.read_text(encoding="utf-8").splitlines():
            name, _, value = line.partition("=")
            if name.strip() == KEY_NAME:
                key = value.strip()
    # 포털은 같은 키를 Encoding/Decoding 두 형태로 준다. 어느 쪽을 넣어도 되게 원래 값으로 맞춘다.
    return urllib.parse.unquote(key) if "%" in key else key


def kind_of(item):
    code, name = item.get("indsSclsCd") or "", item.get("indsSclsNm") or ""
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
    if code.startswith("R102"):
        if "도서관" in name:
            return "library"
        if re.search("박물관|미술관|사적|기념관|전시", name):
            return "culture"
    return None


def _open(url):
    with urllib.request.urlopen(url, timeout=8) as r:
        return r.read()


def _explain(text):
    if re.search("NOT_REGISTERED|KEY_IS_NULL|Unauthorized|INVALID_KEY", text, re.I):
        return PlacesError("KEY_REJECTED", "인증키가 아직 등록되지 않았거나 잘못됐어요. 방금 받은 키는 반영까지 시간이 걸릴 수 있어요.")
    if re.search("LIMITED_NUMBER|EXCEEDS", text, re.I):
        return PlacesError("QUOTA_EXCEEDED", "오늘 부를 수 있는 횟수를 다 썼어요.")
    if re.search("ACCESS_DENIED|PERMISSION_DENIED|Forbidden", text, re.I):
        return PlacesError("KEY_REJECTED", "이 API의 활용신청이 승인됐는지 마이페이지에서 확인해 주세요.")
    return PlacesError("PROVIDER_ERROR", "공공데이터 서버가 알 수 없는 응답을 보냈어요.")


def _page(key, lat, lon, radius, query, page, opener):
    params = {"serviceKey": key, "type": "json", "radius": radius, "cx": f"{lon:.6f}", "cy": f"{lat:.6f}",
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


def search(lat, lon, radius, kind, opener=_open, now=time.monotonic):
    """[{id, name, kind, lat, lon, address}]와 잘렸는지 여부"""
    key = load_key()
    if not key:
        raise PlacesError("NO_KEY", "인증키가 없어요. python3 set_key.py 를 먼저 실행해 주세요.")
    slot = (round(lat, 4), round(lon, 4), radius, kind)
    if slot in _cache and now() - _cache[slot][0] < CACHE_SECONDS:
        return _cache[slot][1]
    places, truncated = {}, False
    for query in QUERIES[kind]:
        for page in range(1, MAX_PAGES + 1):
            items, total = _page(key, lat, lon, radius, query, page, opener)
            for item in items:
                place_kind = kind_of(item)
                try:
                    at = float(item["lat"]), float(item["lon"])
                    pid, name = item["bizesId"], " ".join(item["bizesNm"].split())
                except (KeyError, TypeError, ValueError, AttributeError):
                    continue
                if not place_kind or not name:
                    continue
                branch = (item.get("brchNm") or "").strip()
                if branch and branch not in name:
                    name += " " + branch
                address = item.get("rdnmAdr") or item.get("lnoAdr") or ""
                places.setdefault(pid, {"id": pid, "name": name, "kind": place_kind, "lat": at[0], "lon": at[1], "address": address})
            if not items or page * PAGE_SIZE >= total:
                break
        else:
            truncated = True
    if len(_cache) > 200:
        _cache.clear()
    _cache[slot] = (now(), (list(places.values()), truncated))
    return _cache[slot][1]
