#!/bin/bash
# Claude Hub.app 빌드
#   ./build.sh            → build/Claude Hub.app 생성
#   ./build.sh --install  → 빌드 후 /Applications 에 설치하고 실행
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release

APP="build/Claude Hub.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/ClaudeHub "$APP/Contents/MacOS/ClaudeHub"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - --identifier kr.huns.claudehub "$APP"
echo "빌드 완료: $APP"

if [[ "${1:-}" == "--install" ]]; then
    # 실행 중이면 정상 종료를 요청한다 (열린 세션 목록을 저장하고 세션을 끔 → 새 버전이 --resume 으로 다시 엶)
    if pgrep -xq ClaudeHub; then
        osascript -e 'tell application id "kr.huns.claudehub" to quit' >/dev/null 2>&1 || true
        for _ in $(seq 1 50); do pgrep -xq ClaudeHub || break; sleep 0.2; done
        pkill -x ClaudeHub 2>/dev/null || true
    fi
    rm -rf "/Applications/Claude Hub.app"
    cp -R "$APP" /Applications/
    open "/Applications/Claude Hub.app"
    echo "설치 완료: /Applications/Claude Hub.app"
fi
