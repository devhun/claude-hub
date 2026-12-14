#!/bin/bash
# 파일 탭의 코드 보기에 쓰는 Monaco 편집기를 npm 에서 받아 Resources/editor/monaco 에 넣는다 (버전을 올릴 때만 쓴다)
# 사용: Scripts/update-monaco.sh [버전]
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:-0.58.0}"
OUT="$PWD/Resources/editor/monaco"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
(cd "$T" && npm pack "monaco-editor@$VERSION" --silent >/dev/null && tar xzf monaco-editor-*.tgz)
rm -rf "$OUT"; mkdir -p "$OUT"
cp -R "$T/package/min/vs" "$OUT/vs"
# 화면 글은 한국어만 쓴다
find "$OUT/vs/nls/lang" -type f ! -name ko.js -delete
cp "$T/package/LICENSE" "$T/package/ThirdPartyNotices.txt" "$OUT/"
echo "$VERSION" > "$OUT/VERSION"
du -sh "$OUT"
