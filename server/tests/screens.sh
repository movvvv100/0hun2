#!/bin/bash
# 시뮬레이터에서 앱을 띄우고 정해진 순서로 화면을 찍는다. GitHub Actions에서 쓴다. 저장소 맨 위 폴더에서 실행한다.
set -u
mkdir -p shots
(cd server && python3 -u tests/serve_at.py > ../shots/server.log 2>&1) &
ID=$(xcrun simctl list devices available | grep -E "iPhone 1[5-9]|iPhone 2" | head -1 | grep -oE "[0-9A-F-]{36}")
xcrun simctl list devices available | grep -E "$ID"
xcrun simctl boot "$ID"; xcrun simctl bootstatus "$ID" -b | tail -1
xcrun simctl status_bar "$ID" override --time 14:30 --batteryLevel 100 --batteryState charged
APP=$(find build -name "LOCALMATE.app" -maxdepth 3 | head -1)
xcrun simctl install "$ID" "$APP"
xcrun simctl privacy "$ID" grant location com.localmate.app
xcrun simctl location "$ID" set 37.5299,126.9648
xcrun simctl launch "$ID" com.localmate.app -demo 1 -AppleLanguages "(ko)" -AppleLocale ko_KR
START=$(date +%s)
for i in $(seq 1 66); do
  xcrun simctl io "$ID" screenshot --type=jpeg "shots/$(printf %02d "$i")_$(( $(date +%s) - START ))s.jpg" >/dev/null 2>&1
  sleep 2.5
done
xcrun simctl spawn "$ID" log show --last 3m --predicate 'process == "LOCALMATE" AND messageType >= 16' --style compact 2>/dev/null | tail -60 > shots/app.log
xcrun simctl spawn "$ID" launchctl list | grep -i localmate || echo "앱이 꺼졌음" | tee shots/CRASHED.txt
# 홈 화면의 아이콘과, 화면이 가장 작은 아이폰에서 같은 순서의 앞부분
xcrun simctl terminate "$ID" com.localmate.app; sleep 2
xcrun simctl io "$ID" screenshot --type=jpeg shots/90_home.jpg >/dev/null 2>&1
# 별도 실행으로 기존 시연 순서와 독립적으로 시간 지도도 남긴다.
xcrun simctl location "$ID" set 37.5572,126.9245
xcrun simctl launch "$ID" com.localmate.app -demo 1 -timeMapDemo 1 -AppleLanguages "(ko)" -AppleLocale ko_KR
for i in 1 2 3; do
  sleep 7
  xcrun simctl io "$ID" screenshot --type=jpeg "shots/time_map_$i.jpg" >/dev/null 2>&1
done
xcrun simctl shutdown "$ID"
SMALL=$(xcrun simctl create small "iPhone SE (3rd generation)") || exit 0
xcrun simctl boot "$SMALL"; xcrun simctl bootstatus "$SMALL" -b | tail -1
xcrun simctl install "$SMALL" "$APP"
xcrun simctl privacy "$SMALL" grant location com.localmate.app
xcrun simctl location "$SMALL" set 37.5299,126.9648
xcrun simctl launch "$SMALL" com.localmate.app -demo 1 -AppleLanguages "(ko)" -AppleLocale ko_KR
for i in $(seq 1 26); do
  xcrun simctl io "$SMALL" screenshot --type=jpeg "shots/small_$(printf %02d "$i").jpg" >/dev/null 2>&1
  sleep 3
done
exit 0
