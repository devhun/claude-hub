#!/bin/bash
# Claude Hub.app 빌드
#   ./build.sh            → build/Claude Hub.app 생성
#   ./build.sh --install  → 빌드 후 /Applications 에 설치하고 실행
#                           build/ 의 앱이 소스보다 새로우면 빌드를 건너뛰고 설치만 한다
#   ./build.sh --install --rebuild → 건너뛰지 않고 다시 빌드해 설치
#
#   VERSION=1.2.3 ./build.sh   → 번들 버전 지정 (CI 에서 태그 값 사용). 없으면 0.0.0-dev
#   UNIVERSAL=1 ./build.sh     → x86_64 + arm64 유니버설 빌드
set -euo pipefail
cd "$(dirname "$0")"

APP="build/Claude Hub.app"
INSTALL=""; REBUILD=""
for a in "$@"; do
    case "$a" in
        --install) INSTALL=1 ;;
        --rebuild) REBUILD=1 ;;
    esac
done

# 설치만 할 때: 이미 만든 앱이 소스·리소스·빌드 설정보다 새로우면 다시 빌드하지 않는다
# (버전 지정·유니버설 빌드는 같은 산출물인지 알 수 없어 항상 빌드)
up_to_date() {
    [[ -n "$INSTALL" && -z "$REBUILD" && -z "${VERSION:-}" && -z "${UNIVERSAL:-}" ]] || return 1
    [[ -x "$APP/Contents/MacOS/ClaudeHub" ]] || return 1
    codesign -v "$APP" 2>/dev/null || return 1
    local newer
    newer="$(find Sources Resources Package.swift Package.resolved build.sh -newer "$APP/Contents/MacOS/ClaudeHub" -print -quit 2>/dev/null)"
    [[ -z "$newer" ]]
}

SKIP=""
up_to_date && SKIP=1

if [[ -n "$SKIP" ]]; then
    echo "빌드 생략: $APP 가 최신이에요 (다시 빌드하려면 --rebuild)"
elif [[ -n "${UNIVERSAL:-}" ]]; then
    # 아키텍처별로 빌드해 lipo 로 합친다 (Xcode 없이 Command Line Tools 만으로 가능)
    for arch in arm64 x86_64; do
        swift build -c release --arch "$arch" ${SWIFT_BUILD_FLAGS:-}
    done
    mkdir -p build
    BIN="build/ClaudeHub-universal"
    lipo -create .build/arm64-apple-macosx/release/ClaudeHub .build/x86_64-apple-macosx/release/ClaudeHub -output "$BIN"
else
    swift build -c release ${SWIFT_BUILD_FLAGS:-}
    BIN=".build/release/ClaudeHub"
fi

if [[ -z "$SKIP" ]]; then
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/ClaudeHub"
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [[ -n "${VERSION:-}" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $VERSION" "$APP/Contents/Info.plist"
fi
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# DMG 창 배경 (DMG 맨 위에 숨김 폴더를 두지 않으려고 앱 안에 넣는다. 다시 그리기: Scripts/dmg-background.swift)
cp Resources/dmg-background.tiff "$APP/Contents/Resources/dmg-background.tiff"
# 파일 탭의 코드 보기 (Monaco. 버전 올리기: Scripts/update-monaco.sh)
cp -R Resources/editor "$APP/Contents/Resources/editor"
# 파일 탭의 Markdown 보기 (markdown-it·GitHub CSS. 버전 올리기: Scripts/update-markdown.sh)
cp -R Resources/markdown "$APP/Contents/Resources/markdown"
# 원격 웹의 홈 화면 아이콘 (다시 만들기: Scripts/web-icons.swift)
cp -R Resources/web "$APP/Contents/Resources/web"
codesign --force --sign - --identifier kr.huns.claudehub "$APP"
lipo -info "$APP/Contents/MacOS/ClaudeHub"
echo "빌드 완료: $APP ($(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist"))"
fi

if [[ -n "$INSTALL" ]]; then
    # 실행 중이면 정상 종료를 요청한다 (열린 세션 목록을 저장하고 세션을 끔 → 새 버전이 --resume 으로 다시 엶)
    if pgrep -xq ClaudeHub; then
        osascript -e 'tell application id "kr.huns.claudehub" to quit' >/dev/null 2>&1 || true
        for _ in $(seq 1 50); do pgrep -xq ClaudeHub || break; sleep 0.2; done
        pkill -x ClaudeHub 2>/dev/null || true
    fi
    rm -rf "/Applications/Claude Hub.app"
    cp -R "$APP" /Applications/
    # 알림·독에 앱 아이콘이 나오도록 설치한 번들만 Launch Services 에 등록해 둔다
    # (같은 번들 ID 의 빌드 사본이 등록돼 있으면 알림 센터가 그쪽을 집어 아이콘이 빠질 수 있다)
    LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
    "$LSREGISTER" -u "$PWD/$APP" >/dev/null 2>&1 || true
    "$LSREGISTER" -f "/Applications/Claude Hub.app" >/dev/null 2>&1 || true
    open "/Applications/Claude Hub.app"
    echo "설치 완료: /Applications/Claude Hub.app"
fi
