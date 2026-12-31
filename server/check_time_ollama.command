#!/bin/sh
# Finder에서 열어도 같은 저장 자료를 사용한다. 서버를 시작하거나 모델을 설치하지 않는다.
cd "$(dirname "$0")" || exit 1
python3 -u check_time_integrity.py --coverage --ollama
result=$?
if [ -t 0 ]; then
    printf '\n확인 후 Enter 키를 눌러 종료하세요. '
    read -r answer
fi
exit "$result"
