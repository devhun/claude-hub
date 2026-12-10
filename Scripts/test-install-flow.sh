#!/bin/bash
# claude 가 없는 맥에서의 첫 실행 흐름을 시험한다.
# 실제 claude·설정·세션은 건드리지 않는다:
#   - claude 는 없는 것으로 보고, 설치는 임시 홈(…/home)에 한다
#   - ~/.claude 아래(훅 설정·대화 기록·실행 중 세션)와 앱에서 여는 세션의 HOME 도 임시 홈을 쓴다
#   - 앱 데이터(세션 목록)도 임시 폴더를 쓴다
# 사용: Scripts/test-install-flow.sh   (먼저 ./build.sh 로 build/Claude Hub.app 을 만든다)
set -euo pipefail
cd "$(dirname "$0")/.."

BIN="build/Claude Hub.app/Contents/MacOS/ClaudeHub"
[ -x "$BIN" ] || { echo "먼저 ./build.sh 를 실행하세요"; exit 1; }

T="$(mktemp -d /tmp/claude-hub-install-test.XXXXXX)"
mkdir -p "$T/home/.claude" "$T/data"
echo "임시 폴더: $T"

CLAUDE_HUB_SIMULATE_NO_CLAUDE="$T/home" \
CLAUDE_HUB_HOME="$T/data" \
    "$BIN" || true

echo
echo "== 결과"
ls -la "$T/home/.local/bin/claude" 2>/dev/null && echo "설치됨" || echo "설치 안 됨"
echo "훅 등록 수: $(grep -c claude-hub-hook "$T/home/.claude/settings.json" 2>/dev/null || echo 0)"
echo "정리: rm -rf $T"
