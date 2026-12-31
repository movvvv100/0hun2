#!/bin/sh
# 공식 목록을 다시 읽어 검토용 파일만 생성한다. 서비스용 원본은 변경하지 않는다.
cd "$(dirname "$0")/.." || exit 1
python3 server/sync_store_hours.py --all-brands --output build/store-hours
result=$?
if [ "$result" -eq 0 ]; then
    printf '\n검토용 파일은 %s/build/store-hours 폴더에 있습니다. 원본은 유지했습니다.\n' "$PWD"
else
    printf '\n이번 수집은 완료되지 않았습니다. 기존 검토 파일은 이전 결과입니다.\n'
fi
if [ -t 0 ]; then
    printf '확인 후 Enter 키를 눌러 종료하세요. '
    read -r answer
fi
exit "$result"
