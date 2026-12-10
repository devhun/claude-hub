#!/bin/bash
# 시험용 인스턴스(Scripts/ui-test.sh 로 띄운 앱)에 명령을 보내고 결과를 기다린다.
# 사용: Scripts/ui-control.sh <채널> <데이터폴더> cmd=snapshot name=home
set -euo pipefail
CH="$1"; DATA="$2"; shift 2
LAST="$DATA/snapshots/last.txt"
rm -f "$LAST"
/usr/bin/swift - "$CH" "$@" <<'SWIFT'
import Foundation
let a = CommandLine.arguments
var info: [String: String] = [:]
for kv in a.dropFirst(2) { let p = kv.split(separator: "=", maxSplits: 1); if p.count == 2 { info[String(p[0])] = String(p[1]) } }
DistributedNotificationCenter.default().postNotificationName(
    Notification.Name("kr.huns.claudehub.control." + a[1]), object: nil, userInfo: info, deliverImmediately: true)
SWIFT
for _ in $(seq 1 50); do [ -s "$LAST" ] && break; sleep 0.2; done
cat "$LAST" 2>/dev/null || echo "응답 없음"
# 종료 명령이면 프로세스가 실제로 끝났는지 확인한다 (Scripts/ui-test.sh 가 남긴 PID)
if [[ " $* " == *" cmd=quit "* ]] && [ -f "$DATA/../pid" ]; then
    PID="$(cat "$DATA/../pid")"
    for _ in $(seq 1 50); do kill -0 "$PID" 2>/dev/null || break; sleep 0.2; done
    kill -0 "$PID" 2>/dev/null && echo "종료 안 됨: PID $PID" || echo "종료됨: PID $PID"
fi
