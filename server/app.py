"""LOCALMATE 서버. 따로 설치할 것 없이 실행된다.

python3 app.py            시뮬레이터용 (이 Mac에서만 접속)
python3 app.py --lan      같은 와이파이의 아이폰에서도 접속
python3 app.py --check    가게 검색이 전국에서 되는지 확인
"""
from __future__ import annotations

import argparse
import gzip
import json
import socket
import sys
import threading
import time
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

import ask
import events
import gemini
import hours
import public_places
import quality
import ranking
import time_map


def for_app(p, now, sky):
    """앱이 순위를 매길 때 쓰는 값까지 붙인다. 규칙을 앱에 또 적지 않으려고 서버가 계산한다."""
    seen = hours.state(p.get("hours"), now)
    is_open = seen["open"] if seen else None
    cut, doubt = quality.penalty({**p, "open": is_open}, now, sky)
    hidden = ("hours", "on_osm", "start", "end", "closed_on", "area", "tags", "booking", "source")
    return {**{k: v for k, v in p.items() if k not in hidden}, "kind": "culture" if p["kind"] == "popup" else p["kind"], "open": is_open,
            "hours_today": seen["today"] if seen else None, "closes_in": seen["until"] if seen else None,
            "cut": cut, "likely_closed": doubt, "need_min": quality.need(p), "chain": quality.chain(p["name"]),
            "usual_cost": quality.USUAL_COST.get(p.get("category"))}


class Server(ThreadingHTTPServer):
    def handle_error(self, request, client_address):
        # 앱이 새 질문을 하면서 앞의 연결을 끊는 것은 고장이 아니다.
        if not isinstance(sys.exc_info()[1], ConnectionError):
            super().handle_error(request, client_address)


class EveryAddress(Server):
    """IPv4와 IPv6를 함께 받는다. 아이폰 핫스팟은 IPv6로만 이어지기도 한다."""
    address_family = socket.AF_INET6

    def server_bind(self):
        self.socket.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)
        super().server_bind()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"       # 연결을 이어 써서 다음 요청이 빨라진다
    timeout = 20

    def do_GET(self):
        url = urlsplit(self.path)
        if url.path == "/health":
            return self.reply(200, {"ok": True, "has_key": bool(public_places.load_key()), "ai_ready": ask.ai_ready()})
        if url.path != "/v1/places":
            return self.reply(404, {"message_code": "NOT_FOUND"})
        try:
            q = {k: v[0] for k, v in parse_qs(url.query).items()}
            lat, lon, radius, kind = float(q["lat"]), float(q["lon"]), int(q.get("radius", 1000)), q.get("kind", "any")
            if not (33 <= lat <= 39 and 124 <= lon <= 132 and 1 <= radius <= 1000 and kind in public_places.KINDS):
                raise ValueError
        except (KeyError, ValueError):
            return self.reply(422, {"message_code": "INVALID_REQUEST"})
        now, sky, status, code = datetime.now(ranking.KST), ranking.sky_of(lat, lon), 200, None
        try:
            places = public_places.search(lat, lon, radius, kind)
            if kind in ("see", "any"):
                places += [{**p, "fits": quality.fits(p)} for p in events.near(lat, lon, now.date(), radius)]
        except public_places.PlacesError as e:      # 지도 자료로 아는 곳이라도 먼저 준다
            print(f"[{e.code}] {e}", flush=True)
            status, code, places = 503, e.code, public_places.osm_only(lat, lon, radius, kind)
        else:
            if kind != "see" and public_places.is_partial(lat, lon):       # 앱이 이것을 전부로 알고 저장하지 않게 한다
                status, code = 503, "STILL_LOADING"
            print(f"[OK] {kind} {radius}m 안 {len(places)}곳", flush=True)
        self.reply(status, {"message_code": code, "weather": sky,
                            "places": [for_app(p, now, sky) for p in public_places.trim(places, lat, lon)]})

    def do_POST(self):
        path = urlsplit(self.path).path
        if path not in ("/v1/ask", "/v1/understand", "/v1/time-map"):
            self.close_connection = True
            return self.reply(404, {"message_code": "NOT_FOUND"})
        started = time.monotonic()
        try:
            size = int(self.headers.get("Content-Length") or 0)
            if not 0 < size <= 20_000:
                self.close_connection = True        # 읽지 않은 내용이 다음 요청에 섞이지 않게 끊는다
                raise ValueError
            sent = json.loads(self.rfile.read(size))
            if path == "/v1/understand":
                if not isinstance(sent, dict):
                    raise ValueError
                return self.reply(200, ask.understand(sent.get("text")))
            if path == "/v1/time-map":
                try:
                    return self.reply(200, time_map.preview(sent, datetime.now(ranking.KST)))
                except public_places.PlacesError as error:
                    return self.reply(503, {"message_code": error.code})
            result = ask.ask(sent)
        except ValueError:      # JSON 오류와 ask.InvalidRequest
            return self.reply(422, {"message_code": "INVALID_REQUEST"})
        steps = " → ".join(f"{t['tool']}({t['count']})" for t in result["trace"])
        print(f"[ASK] {'AI' if result['by'] == 'ai' else '규칙'} {'코스' if result['course'] else str(len(result['picks'])) + '곳'} {time.monotonic() - started:.1f}초 "
              f"{result['message_code'] or ''} {steps}", flush=True)
        self.reply(200, result)

    def reply(self, status, body):
        data = json.dumps(body, ensure_ascii=False, separators=(",", ":")).encode()
        packed = len(data) > 2000 and "gzip" in self.headers.get("Accept-Encoding", "")
        if packed:
            data = gzip.compress(data, 5)
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        if packed:
            self.send_header("Content-Encoding", "gzip")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        try:
            self.wfile.write(data)
        except (BrokenPipeError, ConnectionResetError):     # 앱이 기다리지 않고 닫은 것
            self.close_connection = True

    def log_message(self, *args):
        """기본 기록에는 사용자의 정확한 위치가 남으므로 쓰지 않는다."""


def get_ready():
    """켜자마자 자주 쓰는 동네의 자료를 메모리에 올려 둔다. 첫 질문이 0.3초쯤 빨라진다."""
    for lat, lon in ((37.5572, 126.9245), (37.5446, 127.0559), (37.5299, 126.9648), (37.5133, 127.1002)):
        if public_places.is_saved(lat, lon):
            public_places.search(lat, lon, 1000, "any")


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
            places = public_places.search(lat, lon, 1000, "work", wait=60)
        except public_places.PlacesError as e:
            raise SystemExit(f"  {name}: 실패 [{e.code}] {e}")
        print(f"  {name}: 카페·스터디카페 등 {len(places)}곳 (예: {', '.join(p['name'] for p in places[:3])})")
    print("잘 돼요. 이제 python3 app.py 로 서버를 켜세요.")


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--lan", action="store_true")
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--port", type=int, default=8000)
    a = ap.parse_args()
    if a.check:
        check()
    else:
        if not public_places.load_key():
            print("주의: 인증키가 없어요. python3 set_key.py 를 먼저 실행하세요.")
        ai = "Ollama" if gemini.setting("AI_PROVIDER") == "ollama" else "Gemini" if ask.ai_ready() else "없음 (정해진 규칙으로 골라요)"
        try:
            server = EveryAddress(("::", a.port), Handler) if a.lan else Server(("127.0.0.1", a.port), Handler)
        except OSError:         # IPv6가 꺼진 컴퓨터
            server = Server(("0.0.0.0", a.port), Handler)
        print(f"서버를 켰어요: http://{lan_address() if a.lan else '127.0.0.1'}:{a.port}  AI: {ai}  (끄려면 Control+C)", flush=True)
        threading.Thread(target=get_ready, daemon=True).start()
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            print("\n서버를 껐어요.", flush=True)
