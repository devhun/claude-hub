#!/bin/bash
# 파일 탭의 Markdown 보기에 쓰는 라이브러리를 npm 에서 받아 Resources/markdown/lib 에 넣는다 (버전을 올릴 때만 쓴다)
#  - markdown-it (+ 각주·체크박스): GitHub 과 같은 CommonMark·GFM 해석
#  - DOMPurify: README 에 섞인 HTML 에서 스크립트 등 위험한 것을 걸러 냄
#  - github-markdown-css: GitHub 의 README 모양 (라이트·다크)
#  - highlight.js: 코드블록 문법 색
# 사용: Scripts/update-markdown.sh
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$PWD/Resources/markdown/lib"
T="$(mktemp -d "${TMPDIR:-/tmp}/markdown.XXXXXX")"; trap 'rm -rf "$T"' EXIT
PKGS=(markdown-it@14.1.0 markdown-it-footnote@4.0.0 markdown-it-task-lists@2.1.1 dompurify@3.2.6 github-markdown-css@5.8.1 @highlightjs/cdn-assets@11.11.1)
for p in "${PKGS[@]}"; do
  d="$T/$(echo "$p" | tr '/@' '__')"; mkdir -p "$d"
  (cd "$d" && npm pack "$p" --silent >/dev/null && tar xzf ./*.tgz)
done
pkg() { echo "$T/$(echo "$1" | tr '/@' '__')/package"; }
rm -rf "$OUT"; mkdir -p "$OUT/licenses"
cp "$(pkg markdown-it@14.1.0)/dist/markdown-it.min.js" "$OUT/"
cp "$(pkg markdown-it-footnote@4.0.0)/dist/markdown-it-footnote.min.js" "$OUT/"
cp "$(pkg markdown-it-task-lists@2.1.1)/dist/markdown-it-task-lists.min.js" "$OUT/"
cp "$(pkg dompurify@3.2.6)/dist/purify.min.js" "$OUT/"
cp "$(pkg github-markdown-css@5.8.1)/github-markdown.css" "$OUT/"
H="$(pkg @highlightjs/cdn-assets@11.11.1)"
cp "$H/highlight.min.js" "$OUT/"
# 코드 색은 화면 모드에 맞춰 둘 중 하나만 쓴다
{ echo '@media (prefers-color-scheme: light) {'; cat "$H/styles/github.min.css"; echo '}'
  echo '@media (prefers-color-scheme: dark) {'; cat "$H/styles/github-dark.min.css"; echo '}'; } > "$OUT/highlight.css"
for p in "${PKGS[@]}"; do
  n="$(echo "${p%@*}" | tr '/' '_')"
  cp "$(pkg "$p")"/LICENSE* "$OUT/licenses/$n.txt" 2>/dev/null || true
done
printf '%s\n' "${PKGS[@]}" > "$OUT/VERSIONS"
du -sh "$OUT"
