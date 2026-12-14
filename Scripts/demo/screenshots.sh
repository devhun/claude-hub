#!/bin/bash
# README 스크린샷을 다시 찍어 docs/images 에 넣는다 (시연 인스턴스를 띄우고, 찍고, 끈다)
# 사용: Scripts/demo/screenshots.sh [임시폴더]
set -euo pipefail
cd "$(dirname "$0")/../.."
U="${1:-${TMPDIR:-/tmp}/claude-hub-demo}"; U="${U%/}"
./build.sh >/dev/null
Scripts/demo/setup.sh "$U"
D="$U/data"; P="$U/home/projects"; S="$D/snapshots"
c() { Scripts/ui-control.sh uitest "$D" "$@" >/dev/null; }
shot() { # shot <이름> <창 번호> <저장할 파일> : 창 번호 0 = 메인 창, last = 마지막 창(그 위에 연 git·설정 창)
  rm -f "$S/$1"-*.png
  c cmd=snapshot name="$1"
  local f="$S/$1-$2.png"
  [ "$2" = last ] && f="$(ls "$S/$1"-*.png | sort | tail -1)"
  /bin/cp -f "$f" "docs/images/$3"
}
trap 'c cmd=quit || true' EXIT
sleep 2
c cmd=resize w=1440 h=880; sleep 4
c cmd=select id=T1; sleep 1.5; shot main 0 main.png
c cmd=pane id=T1 pane=conversation; sleep 3; shot conv 0 conversation.png
c cmd=pane id=T1 pane=terminal; sleep 0.5
c cmd=select id=T3; sleep 1.5; shot perm 0 permission.png
c cmd=select id=T5; c cmd=branch id=T5 dir="$P/shop-web"; sleep 3; shot gittab 0 git-tab.png
c cmd=pane id=T5 git=0; c cmd=select id=T1; sleep 1
c cmd=select id=history:all:default; sleep 2; shot history 0 history.png
c cmd=select id=T1; sleep 1
c cmd=git dir="$P/shop-web" tab=log; sleep 2.5
c cmd=resize title=shop-web w=1440 h=880; sleep 1.5; shot gitlog last git-log.png
c cmd=git dir="$P/shop-web" tab=changes; sleep 2
c cmd=resize title=shop-web w=1440 h=880; sleep 1.5; shot gitchanges last git-changes.png
c cmd=close title=shop-web; sleep 1
c cmd=settings; sleep 1.5; shot settings last settings.png
echo "docs/images 에 저장했어요"
