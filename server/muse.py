"""Meta의 Muse 연결(선택). server/.env에 META_API_KEY가 있을 때만 켜진다. 없으면 이 파일은 아무 일도 하지 않는다.

1. find_new_popups: AI Agent의 도구. Muse의 웹 검색으로 우리 목록에 없는 팝업을 찾는다.
2. AI_PROVIDER=meta이거나 Gemini 키가 없으면 Agent의 두뇌도 Muse가 맡는다.

주의: 키가 없어서 실제 서버로는 아직 확인하지 못했다. 공식 문서의 주소와 형식대로 만들고 가짜 응답으로 시험했다.
"""
from __future__ import annotations

import datetime
import json
import re

import events
import gemini
import public_places

BASE, KEY_NAME, MODEL = "https://api.meta.ai/v1", "META_API_KEY", "muse-spark-1.3"
SEARCH_S = 14       # 웹 검색을 기다리는 시간(초)
SPEC = {"name": "find_new_popups", "description": "팝업이나 캐릭터 행사를 원하는데 search_places에 맞는 팝업이 없거나 적을 때 웹에서 새로 찾는다. 느리므로 한 번만 부른다.",
        "parameters": {"type": "object", "required": ["area"], "properties": {
            "area": {"type": "string", "description": "동네 이름. 예: 홍대"}, "theme": {"type": "string", "description": "취향. 예: 애니"}}}}


def ready():
    return bool(gemini.setting(KEY_NAME))


def make_model(system, specs):
    post = lambda body, timeout: gemini._post(body, timeout, f"{BASE}/chat/completions", KEY_NAME)
    return gemini.make_model(system, specs, post, models=[gemini.setting("META_MODEL", MODEL)], one_try=12)


def _search(prompt):
    return gemini._post({"model": gemini.setting("META_MODEL", MODEL), "tools": [{"type": "web_search"}], "input": prompt}, SEARCH_S, f"{BASE}/responses", KEY_NAME)


def road(address):
    """'서울특별시 마포구 양화로 188 3층' -> '양화로188'. 도로 이름과 건물 번호만 남긴다."""
    m = re.search(r"([가-힣0-9]+(?:로|길))\s*(\d+(?:-\d+)?)(?!\d)", address or "")
    return m[1] + m[2] if m else None


def popups(area, theme, places, today, search=_search):
    """[장소]. 이름, 도로명 주소, 끝나는 날, 출처가 다 있고 주변 가게와 주소가 같은 것만 돌려준다."""
    prompt = (f"오늘은 {today}. 서울 {str(area)[:20]}에서 오늘 열려 있는 {str(theme)[:20]} 팝업스토어를 웹에서 찾아라. 공식 공지나 기사로 기간이 확인되는 것만 최대 5개. "
              '설명 없이 JSON 배열만: [{"name":"","address":"도로명 주소","start":"YYYY-MM-DD","end":"YYYY-MM-DD","source":"https://..."}]')
    try:
        data = search(prompt)
        text = "".join(part.get("text", "") for item in data["output"] if item.get("type") == "message" for part in item.get("content", []))
        rows = json.loads(text[text.index("["):text.rindex("]") + 1])
    except (OSError, ValueError, KeyError, TypeError, AttributeError) as e:
        print(f"[MUSE] {type(e).__name__}", flush=True)
        return []
    spots = {road(p.get("address")): p for p in places if road(p.get("address"))}
    out = []
    for r in rows[:5] if isinstance(rows, list) else []:
        try:
            spot, end = spots.get(road(r["address"])), datetime.date.fromisoformat(r["end"])
            start = datetime.date.fromisoformat(r["start"]) if r.get("start") else None
            if not spot or not str(r["source"]).startswith("https://") or not r["name"].strip():
                continue
        except (KeyError, TypeError, ValueError, AttributeError):
            continue
        p = {"id": f"web-{public_places.plain(r['name'])[:40]}", "name": r["name"].strip()[:60], "kind": "popup", "category": "팝업", "lat": spot["lat"], "lon": spot["lon"],
             "address": r["address"][:80], "hours": None, "start": start, "end": end, "closed_on": [], "area": area, "booking": None, "tags": events.tastes_in(r["name"]), "source": r["source"][:300]}
        if events.is_on(p, today):
            out.append(p)
    return out
