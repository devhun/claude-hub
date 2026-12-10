#!/bin/bash
# UI 확인용 시험 인스턴스를 띄운다. 실제 앱·설정·세션은 건드리지 않는다:
#   - 홈은 임시 폴더(…/home). claude 는 실제 실행 파일을 링크해 쓴다
#   - 앱 데이터(세션 목록·프로필·스크린샷)도 임시 폴더(…/data)를 쓴다
# 사용: Scripts/ui-test.sh <임시폴더>   (먼저 ./build.sh 로 build/Claude Hub.app 을 만든다)
#   → 백그라운드로 실행하고 PID 를 <임시폴더>/pid 에 남긴다. 조작은 Scripts/ui-control.sh 로 한다
set -euo pipefail
cd "$(dirname "$0")/.."

BIN="build/Claude Hub.app/Contents/MacOS/ClaudeHub"
[ -x "$BIN" ] || { echo "먼저 ./build.sh 를 실행하세요"; exit 1; }
T="$1"
CLAUDE="$(command -v claude || echo "$HOME/.local/bin/claude")"
mkdir -p "$T/home/.claude" "$T/home/.local/bin" "$T/data"
ln -sf "$CLAUDE" "$T/home/.local/bin/claude"

CLAUDE_HUB_SIMULATE_NO_CLAUDE="$T/home" \
CLAUDE_HUB_HOME="$T/data" \
CLAUDE_HUB_CONTROL="uitest" \
    "$BIN" >"$T/app.log" 2>&1 &
echo $! > "$T/pid"
echo "시험 인스턴스 PID $(cat "$T/pid"), 폴더 $T"
