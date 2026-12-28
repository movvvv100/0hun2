"""LOCALMATE 서버. 따로 설치할 것 없이 실행된다.

python3 app.py            시뮬레이터용 (이 Mac에서만 접속)
python3 app.py --lan      같은 와이파이의 아이폰에서도 접속
python3 app.py --check    가게 검색 키가 되는지 확인
python3 app.py --check-ai Gemini 에이전트가 되는지 확인

클라우드에서는 환경변수 PORT가 있으면 그 포트로 밖에서도 접속되게 켠다.
"""
from __future__ import annotations

import argparse
import datetime
import gzip
import json
import os
import socket
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

import agent
import hours
import kakao
import limits
import public_places
import quality
import rules
import spots
import weather

MAX_BODY = 20_000
WEB_DIR = Path(__file__).parent / "web"
WEB_FILES = {"/": ("index.html", "text/html; charset=utf-8"), "/app.js": ("app.js", "text/javascript; charset=utf-8"),
             "/style.css": ("style.css", "text/css; charset=utf-8"), "/icon.png": ("icon.png", "image/png"),"/manifest.webmanifest": ("manifest.webmanifest", "application/manifest+json")}
IS_CLOUD = "PORT" in os.environ
# (한 사람 1분, 전체 1분, 전체 하루). 공공데이터 개발 키의 하루 10,000건 안에 들도록 넉넉히 줄여 잡았다.
PLACES_LIMIT = limits.Limit(30, 120, 1500)
AI_LIMIT = limits.Limit(6, 10, int(os.environ.get("AI_CALLS_PER_DAY", "200")))


def read_agent_request(data):
    """앱이 보낸 요청을 검사한다. 이상하면 ValueError"""
    text, lat, lon = data["text"], data["lat"], data["lon"]
    locked, shown, raw = data.get("locked", False), data.get("shown", []), data.get("conditions") or {}
    if not isinstance(text, str) or not 1 <= len(text.strip()) <= 500 or not isinstance(locked, bool):
        raise ValueError
    if isinstance(lat, bool) or isinstance(lon, bool) or not (33 <= lat <= 39 and 124 <= lon <= 132):
        raise ValueError
    if not isinstance(raw, dict) or not isinstance(shown, list) or len(shown) > 30:
        raise ValueError
    shown = [{"id": p["id"], "name": p["name"][:80]} for p in shown if isinstance(p["id"], str) and isinstance(p["name"], str)]
    conditions = agent.clean(raw, agent.default_conditions())
    excluded = raw.get("exclude_place_ids", [])
    if not isinstance(excluded, list) or len(excluded) > 100:
        raise ValueError
    conditions["exclude_place_ids"] = [x for x in excluded if isinstance(x, str)]
    return text.strip(), float(lat), float(lon), conditions, locked, shown


def sky_of(lat, lon):
    return weather.now(lat, lon, agent.fetch_weather)


def with_hours(p, now, sky=None):
    seen = hours.state(p.get("hours"), now)
    return {**{k: v for k, v in p.items() if k not in ("hours", "on_osm")}, "open": seen["open"] if seen else None, "hours_today": seen["today"] if seen else None,
            "closes_in": seen["until"] if seen else None,
            **fitness(p, seen, now, sky)}


def fitness(p, seen, now, sky):
    """앱이 순위를 매길 때 쓰는 값. 규칙을 앱에 또 적지 않고 서버가 계산해 준다."""
    cut, doubt = quality.penalty({**p, "open": seen["open"] if seen else None}, now, sky)
    return {"cut": cut, "likely_closed": doubt, "need_min": quality.need(p), "chain": quality.chain(p["name"]),
            "usual_cost": quality.USUAL_COST.get(p.get("category"))}


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"       # 연결을 이어 써서 다음 요청이 빨라진다
    timeout = 20        # 느린 접속이 서버를 붙잡지 못하게 한다

    def client(self):
        """클라우드에서는 앞단이 알려 준 주소로 사람을 구분한다. 속일 수 있으므로 전체 한도도 함께 둔다."""
        forwarded = self.headers.get("X-Forwarded-For", "").split(",")[0].strip() if IS_CLOUD else ""
        return forwarded or self.client_address[0]

    def do_GET(self):
        url = urlsplit(self.path)
        if url.path == "/health":
            return self.reply(200, {"ok": True, "has_key": bool(public_places.load_key()),
                                    "has_ai_key": bool(public_places.load_setting(agent.KEY_NAME)), "has_map_key": kakao.ready()})
        if url.path in WEB_FILES:
            return self.web(url.path)
        if url.path == "/v1/spots":
            words = parse_qs(url.query).get("q", [""])[0][:40]
            return self.reply(200, {"spots": spots.find(words)})
        if url.path == "/v1/course":
            return self.course(url.query)
        if url.path != "/v1/places":
            return self.reply(404, {"message_code": "NOT_FOUND"})
        try:
            q = {k: v[0] for k, v in parse_qs(url.query).items()}
            lat, lon, radius, kind = float(q["lat"]), float(q["lon"]), int(q.get("radius", 1000)), q.get("kind", "any")
            if not (33 <= lat <= 39 and 124 <= lon <= 132 and 1 <= radius <= 1000 and kind in public_places.KINDS):
                raise ValueError
        except (KeyError, ValueError):
            return self.reply(422, {"message_code": "INVALID_REQUEST"})
        if not PLACES_LIMIT.allow(self.client()):
            return self.reply(429, {"message_code": "TOO_MANY_REQUESTS"})
        try:
            places = public_places.search(lat, lon, radius, kind)
        except public_places.PlacesError as e:
            print(f"[{e.code}] {e}", flush=True)
            now = datetime.datetime.now(agent.KST)
            return self.reply(503, {"message_code": e.code, "places": [with_hours(p, now, sky_of(lat, lon)) for p in public_places.osm_only(lat, lon, radius, kind)]})
        print(f"[OK] {kind} {radius}m 안 {len(places)}곳", flush=True)
        now = datetime.datetime.now(agent.KST)
        sky = sky_of(lat, lon)
        self.reply(200, {"places": [with_hours(p, now, sky) for p in public_places.trim(places, lat, lon)], "weather": sky})

    def course(self, query):
        """AI 없이 1차 -> 2차 코스를 계산한다."""
        try:
            q = {k: v[0] for k, v in parse_qs(query).items()}
            lat, lon, kinds = float(q["lat"]), float(q["lon"]), (q.get("first", "meal"), q.get("second", "coffee"))
            if not (33 <= lat <= 39 and 124 <= lon <= 132 and set(kinds) <= set(public_places.KINDS)):
                raise ValueError
            skipped = [x for x in q.get("exclude", "").split(",") if x][:100]
            raw = {"keywords": q["menu"].split(",")} if "menu" in q else {}
            for name in ("max_minutes", "pace", "buffer_min"):
                if name in q:
                    raw[name] = int(q[name])
            conditions = agent.clean(raw, agent.default_conditions())
        except (KeyError, ValueError):
            return self.reply(422, {"message_code": "INVALID_REQUEST"})
        if not PLACES_LIMIT.allow(self.client()):
            return self.reply(429, {"message_code": "TOO_MANY_REQUESTS"})
        conditions["exclude_place_ids"] = skipped
        try:
            made = agent.make_courses(agent.patient_search, lat, lon, conditions, kinds, [], datetime.datetime.now(agent.KST), sky=sky_of(lat, lon))
        except public_places.PlacesError as e:
            print(f"[{e.code}] {e}", flush=True)
            return self.reply(503, {"message_code": e.code})
        self.reply(200, {"courses": made})

    def do_POST(self):
        path = urlsplit(self.path).path
        if path not in ("/v1/agent", "/v1/find"):
            self.close_connection = True
            return self.reply(404, {"message_code": "NOT_FOUND"})
        try:
            size = int(self.headers.get("Content-Length", 0))
            if not 0 < size <= MAX_BODY:
                self.close_connection = True        # 읽지 않은 내용이 다음 요청으로 섞이지 않게 끊는다
                raise ValueError
            request = read_agent_request(json.loads(self.rfile.read(size)))
        except (KeyError, ValueError, TypeError, AttributeError):
            return self.reply(422, {"message_code": "INVALID_REQUEST"})
        if path == "/v1/find":
            return self.find(*request)
        can_ask = AI_LIMIT.allow(self.client())
        if not can_ask and not PLACES_LIMIT.allow(self.client()):
            return self.reply(429, {"message_code": "TOO_MANY_REQUESTS"})
        try:
            result = self.ask(request, can_ask)
        except public_places.PlacesError as e:
            print(f"[{e.code}] {e}", flush=True)
            return self.reply(503, {"message_code": e.code})
        steps = " -> ".join(f"{t['tool']}({t['purpose']}) {t['count']}곳 {t['ms']}ms" for t in result["tool_trace"])
        print(f"[AI] {steps} -> {len(result['picks'])}곳 추천 · {result['model'] or '규칙'}", flush=True)
        self.reply(200, result)

    def ask(self, request, can_ask):
        """AI가 안 되면 멈추지 않고 규칙으로 답한다. 앱에는 fallback으로 그 이유를 알린다."""
        try:
            if not can_ask:
                raise agent.AgentError("AI_QUOTA", "AI를 부를 수 있는 횟수를 넘었어요.")
            return agent.run(*request)
        except agent.AgentError as e:
            print(f"[{e.code}] {e} 규칙으로 답해요.", flush=True)
            return agent.by_rules(*request, weather=sky_of, why_not=e.code)

    def find(self, text, lat, lon, conditions, locked, shown):
        """AI 없이 정해진 규칙으로 문장을 읽고 순위를 매긴다. 웹 화면이 쓴다."""
        if not PLACES_LIMIT.allow(self.client()):
            return self.reply(429, {"message_code": "TOO_MANY_REQUESTS"})
        now = datetime.datetime.now(agent.KST)
        understood = True
        if not locked:
            conditions, understood = rules.read(text, conditions, shown, now)
        code = None
        try:
            places = public_places.search(lat, lon, 1000, conditions["kind"])
        except public_places.PlacesError as e:
            print(f"[{e.code}] {e}", flush=True)
            code, places = e.code, public_places.osm_only(lat, lon, 1000, conditions["kind"])
        ranked, total = agent.rank(places, lat, lon, conditions, 5000, now, sky := sky_of(lat, lon))
        # 200m, 500m, 1km 구간에서 골고루 골라, 넓게 모을수록 새 장소가 더해지게 한다.
        chosen = {p["id"] for low, high in ((-1, 200), (200, 500), (500, 1000)) for p in [x for x in ranked if low < x["distance_m"] <= high][:12]}
        top = [p for p in ranked if p["id"] in chosen]
        keep = ("id", "name", "kind", "category", "lat", "lon", "address", "distance_m", "walk_min", "stay_min", "open", "hours_today", "likely_closed")
        self.reply(200, {"weather": sky, "conditions": conditions, "understood": understood, "total": total, "message_code": code, "places": [{k: p[k] for k in keep} for p in top]})

    def web(self, path):
        name, kind = WEB_FILES[path]
        data = (WEB_DIR / name).read_bytes()
        self.send_response(200)
        self.send_header("Content-Type", kind)
        data = self.pack(data) if name.endswith((".html", ".js", ".css")) else data
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-cache")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Content-Security-Policy", "default-src 'self'; style-src 'self' 'unsafe-inline'; script-src 'self'; img-src 'self' data:; frame-ancestors 'none'")
        self.end_headers()
        self.wfile.write(data)

    def pack(self, data):
        """휴대폰 데이터를 아끼도록 눌러 보낸다. 머리말을 쓰는 중에 불러야 한다."""
        if len(data) < 1200 or "gzip" not in self.headers.get("Accept-Encoding", ""):
            return data
        self.send_header("Content-Encoding", "gzip")
        self.send_header("Vary", "Accept-Encoding")
        return gzip.compress(data, 5)

    def reply(self, status, body):
        data = json.dumps(body, ensure_ascii=False, separators=(",", ":")).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        data = self.pack(data)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *args):
        """기본 기록에는 사용자의 정확한 위치가 남으므로 쓰지 않는다."""


def lan_address():
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        try:
            s.connect(("192.0.2.1", 9))     # 실제로 보내지 않고 내 주소만 알아낸다
            return s.getsockname()[0]
        except OSError:
            return "이 Mac의 IP"


def check():
    print("전국에서 되는지 세 곳을 확인해요.")
    for name, lat, lon in (("서울 성수역", 37.5446, 127.0559), ("부산 서면역", 35.1578, 129.0592), ("안성시청", 37.0080, 127.2797)):
        try:
            places = public_places.search(lat, lon, 1000, "work", wait=120)
        except public_places.PlacesError as e:
            raise SystemExit(f"  {name}: 실패 [{e.code}] {e}")
        print(f"  {name}: 카페·스터디카페 등 {len(places)}곳 (예: {', '.join(p['name'] for p in places[:3])})")
    print("잘 돼요. 이제 python3 app.py 로 서버를 켜세요.")


def check_ai():
    def ask(text, *more):
        r = agent.run(text, 37.5446, 127.0559, *more)
        print("  이해한 조건:", {k: v for k, v in r["conditions"].items() if v})
        print("  쓴 도구:", " -> ".join(f"{t['tool']} {t['count']}곳" for t in r["tool_trace"]), "·", r["model"])
        for p in r["picks"]:
            print(f"  추천: {p['name']} ({', '.join(p['reasons'])})")
        return r
    text = "기차 전까지 1~2시간 정도 조용히 작업할 공간이 필요해"
    print(f"성수역에서 물어볼게요: {text}")
    try:
        r = ask(text)
        if not r["picks"]:
            return print("  추천이 없어요.")
        text = f"{r['picks'][0]['name']} 닫혔고 40분밖에 안 남았어"
        print(f"\n이어서: {text}")
        ask(text, r["conditions"], False, [{"id": p["id"], "name": p["name"]} for p in r["picks"]])
    except (agent.AgentError, public_places.PlacesError) as e:
        raise SystemExit(f"  실패 [{e.code}] {e}")


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--lan", action="store_true")
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--check-ai", action="store_true")
    ap.add_argument("--port", type=int, default=int(os.environ.get("PORT", "8000")))
    a = ap.parse_args()
    if a.check:
        check()
    elif a.check_ai:
        check_ai()
    else:
        if not public_places.load_key():
            print("주의: 인증키가 없어요. python3 set_key.py 를 먼저 실행하세요.")
        server = ThreadingHTTPServer(("0.0.0.0" if a.lan or IS_CLOUD else "127.0.0.1", a.port), Handler)
        print(f"서버를 켰어요: http://{lan_address() if a.lan else '127.0.0.1'}:{a.port}  (끄려면 Control+C)", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            print("\n서버를 껐어요.", flush=True)
            os._exit(0)         # 뒤에서 받던 일을 기다리지 않는다
