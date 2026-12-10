#!/bin/bash
# 앱 번들로 드래그&드롭 설치용 DMG 를 만든다.
# 사용: Scripts/make-dmg.sh "build/Claude Hub.app" dist/ClaudeHub-v1.0.0-macos-universal.dmg
set -euo pipefail

APP="$1"
OUT="$2"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

# 창 안에 앱과 응용 프로그램 폴더 바로가기를 나란히 둔다
ditto "$APP" "$STAGE/Claude Hub.app"
ln -s /Applications "$STAGE/Applications"

mkdir -p "$(dirname "$OUT")"
rm -f "$OUT"
hdiutil create -volname "Claude Hub" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$OUT" >/dev/null
echo "DMG: $OUT"
