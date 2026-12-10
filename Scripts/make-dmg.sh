#!/bin/bash
# 드래그&드롭 설치용 DMG 를 만든다: 배경 이미지와 앱·Applications 아이콘 배치.
# 사용: Scripts/make-dmg.sh "build/Claude Hub.app" dist/ClaudeHub-v1.0.0-macos-universal.dmg
# - 창 배치는 Finder 를 스크립트로 조작해 .DS_Store 에 저장한다 (처음엔 Finder 제어 권한을 물을 수 있다)
# - 배경은 앱 안의 Contents/Resources/dmg-background.tiff 를 쓴다 (build.sh 가 넣음).
#   DMG 맨 위에 숨김 폴더·파일을 두면 숨김 파일 보기를 켠 Finder 에 보이거나 스크롤 막대가 생겨서다
set -euo pipefail
cd "$(dirname "$0")/.."

APP="$1"
OUT="$2"
VOL="Claude Hub"
MNT="/Volumes/$VOL"
BG="Contents/Resources/dmg-background.tiff"
[ -f "$APP/$BG" ] || { echo "$APP 에 배경 이미지가 없어요 (build.sh 로 다시 빌드하세요)"; exit 1; }
if [ -d "$MNT" ]; then
    echo "이미 '$VOL' 디스크가 연결돼 있어요. 꺼낸 뒤 다시 실행하세요"; exit 1
fi

WORK="$(mktemp -d)"
DEV=""
cleanup() {
    [ -n "$DEV" ] && hdiutil detach "$DEV" -force >/dev/null 2>&1 || true
    rm -rf "$WORK"
}
trap cleanup EXIT

# 1) 내용: 앱과 Applications 바로가기
STAGE="$WORK/stage"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/$VOL.app"
ln -s /Applications "$STAGE/Applications"

# 2) 쓰기 가능한 이미지로 만들어 연결
RW="$WORK/rw.dmg"
hdiutil create -volname "$VOL" -srcfolder "$STAGE" -fs HFS+ -format UDRW -ov "$RW" >/dev/null
DEV="$(hdiutil attach -readwrite -noverify -noautoopen "$RW" | awk '/Apple_HFS/ {print $1; exit}')"
[ -d "$MNT" ] || { echo "디스크 연결 실패"; exit 1; }

# 3) Finder 창 모양과 아이콘 위치 (Scripts/dmg-background.swift 의 좌표와 맞춘다)
osascript <<APPLESCRIPT
tell application "Finder"
    -- 막 연결한 디스크를 Finder 가 알아챌 때까지 기다린다 (최대 20초)
    repeat 40 times
        if exists disk "$VOL" then exit repeat
        delay 0.5
    end repeat
    tell disk "$VOL"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set pathbar visible of container window to false
        -- 내용 영역이 배경(660×420)과 같도록 제목 막대 높이만큼 더한다
        set the bounds of container window to {200, 120, 860, 572}
        set opts to the icon view options of container window
        set arrangement of opts to not arranged
        set icon size of opts to 112
        set text size of opts to 13
        set background picture of opts to file "$VOL.app:Contents:Resources:dmg-background.tiff"
        -- 아이콘이 배경 화살표(y=215) 높이에 오도록 Finder 가 아이콘을 내려 그리는 만큼(약 38) 올린다
        set position of item "$VOL.app" of container window to {170, 177}
        set position of item "Applications" of container window to {490, 177}
        close
        open
        update without registering applications
        delay 2
        close
    end tell
end tell
APPLESCRIPT

# 4) 정리하고 압축 이미지로 변환
rm -rf "$MNT/.fseventsd" "$MNT/.Trashes"
sync
hdiutil detach "$DEV" >/dev/null
DEV=""
mkdir -p "$(dirname "$OUT")"
rm -f "$OUT"
hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -o "$OUT" >/dev/null
echo "DMG: $OUT"
