"""인증키를 이 Mac의 server/.env 에 저장한다. 입력한 값은 화면에 보이지 않는다.

python3 set_key.py            공공데이터포털 키 (가게 검색)
python3 set_key.py --gemini   Gemini 키 (AI 에이전트)
python3 set_key.py --kakao    카카오 REST API 키 (폐업 확인, 선택)
"""
import getpass
import os
import sys

import public_places as p

name, title, check = (
    ("GEMINI_API_KEY", "Gemini", "--check-ai") if "--gemini" in sys.argv
    else ("KAKAO_REST_KEY", "카카오 REST API", "--check-ai") if "--kakao" in sys.argv
    else (p.KEY_NAME, "공공데이터포털", "--check"))
key = getpass.getpass(f"{title} 키를 붙여 넣고 Enter (화면에 안 보이는 게 정상): ").strip()
if len(key) < 20 or any(c.isspace() for c in key):
    raise SystemExit("키가 너무 짧거나 빈칸이 들어 있어요. 다시 복사해 주세요. 저장하지 않았어요.")
lines = []
if p.ENV_FILE.is_file():
    lines = [x for x in p.ENV_FILE.read_text(encoding="utf-8").splitlines() if not x.startswith(name + "=")]
fd = os.open(p.ENV_FILE, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w", encoding="utf-8") as f:
    f.write("\n".join([*lines, f"{name}={key}"]) + "\n")
os.chmod(p.ENV_FILE, 0o600)
print(f"저장했어요. 이제 python3 app.py {check} 로 확인하세요.")
