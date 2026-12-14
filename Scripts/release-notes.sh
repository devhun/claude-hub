#!/bin/bash
# 릴리즈 노트(Markdown)를 출력한다.
# .github/release-notes/<태그>.md 가 있으면 그 내용을 쓰고, 없으면 이전 태그부터의 커밋 제목으로 만든다.
# 커밋은 한 기능이 여러 개로 나뉘므로, 태그를 올리기 전에 기능별로 묶은 파일을 써 두는 것이 좋다
# feat → 새 기능, fix → 버그 수정, perf·refactor → 개선. docs·chore·build 등 쓰는 사람과 상관없는 커밋은 뺀다
# 사용: Scripts/release-notes.sh <태그> [저장소(owner/name)]
set -euo pipefail
cd "$(dirname "$0")/.."
TAG="${1:?태그를 지정하세요 (예: v1.0.0)}"
NOTES=".github/release-notes/$TAG.md"
if [ -f "$NOTES" ]; then cat "$NOTES"; exit 0; fi

URL="https://github.com/${2:-${GITHUB_REPOSITORY:-devhun/claude-hub}}"
PREV="$(git describe --tags --abbrev=0 "$TAG^" 2>/dev/null || true)"

LOG="$(git log --no-merges --reverse --format='%H %h %s' "${PREV:+$PREV..}$TAG")"

section() { # section <제목> <커밋 종류 정규식>
  local out="" full short subject
  local re="^($2)(\([^)]*\))?!?: (.+)$"
  while read -r full short subject; do
    if [[ "$subject" =~ $re ]]; then
      out+="- ${BASH_REMATCH[3]} ([\`$short\`]($URL/commit/$full))"$'\n'
    fi
  done <<< "$LOG"
  if [ -n "$out" ]; then printf '### %s\n\n%s\n' "$1" "$out"; fi
}

section "새 기능" "feat"
section "버그 수정" "fix"
section "개선" "perf|refactor"
if [ -n "$PREV" ]; then
  echo "**전체 변경 내역**: [$PREV...$TAG]($URL/compare/$PREV...$TAG)"
fi
