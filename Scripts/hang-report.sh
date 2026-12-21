#!/bin/bash
# 앱이 멈췄을 때(글자 입력이 안 됨, 로딩만 돎) 지금 무엇을 기다리는지 기록한다. 앱을 끄기 전에 실행한다.
# macOS 의 sample 로 3초 동안 스레드가 어느 코드에 있는지만 적는다. 앱을 멈추거나 바꾸지 않고, 대화 내용도 담지 않는다.
# 사용: Scripts/hang-report.sh   → 바탕화면에 claude-hub-hang-날짜-시각.txt
set -euo pipefail
# pgrep 은 자기를 띄운 앱을 빼고 찾으므로(앱 안의 터미널에서 실행한 경우) ps 로 찾는다
PID="$(/bin/ps -axo pid=,command= | /usr/bin/awk '/\/Applications\/Claude Hub\.app\/Contents\/MacOS\/ClaudeHub$/ && !p { p = $1 } END { print p }')"
[ -n "$PID" ] || { echo "실행 중인 Claude Hub 를 찾지 못했어요."; exit 1; }
OUT="${1:-$HOME/Desktop}/claude-hub-hang-$(date +%Y%m%d-%H%M%S).txt"
echo "Claude Hub(PID $PID)를 3초 동안 살펴봅니다…"
/usr/bin/sample "$PID" 3 -mayDie -file "$OUT" >/dev/null 2>&1 || true
[ -s "$OUT" ] || { echo "기록하지 못했어요. 일반 터미널에서 다시 실행해 보세요."; exit 1; }
echo "저장했어요: $OUT"
