"""카카오맵에 가게가 아직 있는지 확인한다. 키(KAKAO_REST_KEY)가 없으면 쓰지 않는다.

응답은 이름을 비교한 뒤 바로 버린다. 저장하거나 기록하지 않는다. 사용자의 위치가 아니라 가게의 위치만 보낸다.
"""
from __future__ import annotations

import json
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor

import public_places

KEY_NAME = "KAKAO_REST_KEY"
URL = "https://dapi.kakao.com/v2/local/search/keyword.json"


def ready():
    return bool(public_places.load_setting(KEY_NAME))


def _call(place):
    query = urllib.parse.urlencode({"query": place["name"], "x": place["lon"], "y": place["lat"], "radius": 100, "sort": "distance"})
    request = urllib.request.Request(f"{URL}?{query}", headers={"Authorization": "KakaoAK " + public_places.load_setting(KEY_NAME)})
    with urllib.request.urlopen(request, timeout=3) as r:
        return json.load(r)["documents"]


def plain(name):
    return "".join(ch for ch in name.lower() if ch.isalnum())


def check_one(place, call=_call):
    """status: found / not_found / unavailable(응답 없음)"""
    try:
        mine = plain(place["name"])
        for found in call(place):
            theirs = plain(found["place_name"])
            if mine and theirs and (mine in theirs or theirs in mine):
                url = str(found["place_url"])
                if url.startswith("http://"):
                    url = "https://" + url[len("http://"):]
                return {"status": "found", "url": url}
        return {"status": "not_found", "url": None}
    except (OSError, ValueError, KeyError, TypeError):
        return {"status": "unavailable", "url": None}


def check(places):
    if not places:
        return {}
    with ThreadPoolExecutor(max_workers=5) as pool:
        return dict(zip([p["id"] for p in places], pool.map(check_one, places)))
