#!/bin/bash
# 앱 아이콘 다시 만들기: Scripts/make-icon.swift → Resources/AppIcon.icns
set -euo pipefail
cd "$(dirname "$0")/.."
WORK="build/icon"
rm -rf "$WORK" && mkdir -p "$WORK"
swiftc Scripts/make-icon.swift -o "$WORK/make-icon"
"$WORK/make-icon" "$WORK/AppIcon.iconset"
iconutil -c icns "$WORK/AppIcon.iconset" -o Resources/AppIcon.icns
echo "생성: Resources/AppIcon.icns"
