"""Gemini API 키를 이 Mac의 server/.env 에 저장한다. 입력한 값은 화면에 보이지 않는다."""
import getpass
import os

import gemini
import public_places as p

key = getpass.getpass("Gemini API 키를 붙여 넣고 Enter (화면에 안 보이는 게 정상): ").strip()
if len(key) < 20 or any(c.isspace() for c in key):
    raise SystemExit("키가 너무 짧거나 빈칸이 들어 있어요. 저장하지 않았어요.")
lines = p.ENV_FILE.read_text(encoding="utf-8").splitlines() if p.ENV_FILE.is_file() else []
lines = [x for x in lines if not x.startswith(gemini.KEY_NAME + "=")]
fd = os.open(p.ENV_FILE, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w", encoding="utf-8") as f:
    f.write("\n".join([*lines, f"{gemini.KEY_NAME}={key}"]) + "\n")
print("저장했어요. python3 try_ask.py 로 확인하세요.")
