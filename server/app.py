"""LOCALMATE 서버. 따로 설치할 것 없이 실행된다.

python3 app.py            시뮬레이터용 (이 Mac에서만 접속)
python3 app.py --lan      같은 와이파이의 아이폰에서도 접속
python3 app.py --check    인증키가 되는지 한 번만 확인
"""
from __future__ import annotations

import argparse
import json
import socket
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

import ask
import public_places


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        url = urlsplit(self.path)
        if url.path == "/health":
            return self.reply(200, {"ok": True, "has_key": bool(public_places.load_key())})
        if url.path != "/v1/places":
            return self.reply(404, {"message_code": "NOT_FOUND"})
        try:
            q = {k: v[0] for k, v in parse_qs(url.query).items()}
            lat, lon, radius, kind = float(q["lat"]), float(q["lon"]), int(q.get("radius", 1000)), q.get("kind", "any")
            if not (33 <= lat <= 39 and 124 <= lon <= 132 and 1 <= radius <= 1000 and kind in public_places.QUERIES):
                raise ValueError
        except (KeyError, ValueError):
            return self.reply(422, {"message_code": "INVALID_REQUEST"})
        try:
            places, truncated = public_places.search(lat, lon, radius, kind)
        except public_places.PlacesError as e:
            print(f"[{e.code}] {e}", flush=True)
            return self.reply(503, {"message_code": e.code})
        print(f"[OK] {kind} {radius}m 안 {len(places)}곳", flush=True)
        self.reply(200, {"places": places, "truncated": truncated})

    def do_POST(self):
        if urlsplit(self.path).path != "/v1/ask":
            return self.reply(404, {"message_code": "NOT_FOUND"})
        try:
            size = int(self.headers.get("Content-Length") or 0)
            if not 0 < size <= 10_000:
                raise ValueError
            result = ask.ask(json.loads(self.rfile.read(size)))
        except ValueError:      # JSON 오류와 ask.InvalidRequest
            return self.reply(422, {"message_code": "INVALID_REQUEST"})
        print(f"[ASK] {result['status']} {result['message_code'] or ''} 도구 {len(result['trace'])}번", flush=True)
        self.reply(200, result)

    def reply(self, status, body):
        data = json.dumps(body, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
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
            places, truncated = public_places.search(lat, lon, 1000, "work")
        except public_places.PlacesError as e:
            raise SystemExit(f"  {name}: 실패 [{e.code}] {e}")
        print(f"  {name}: 카페·스터디카페 등 {len(places)}곳{' 이상' if truncated else ''} (예: {', '.join(p['name'] for p in places[:3])})")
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
        server = ThreadingHTTPServer(("0.0.0.0" if a.lan else "127.0.0.1", a.port), Handler)
        print(f"서버를 켰어요: http://{lan_address() if a.lan else '127.0.0.1'}:{a.port}  (끄려면 Control+C)", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            print("\n서버를 껐어요.")
