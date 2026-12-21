#!/bin/bash
# README 스크린샷을 다시 찍어 docs/images 에 넣는다 (시연 인스턴스를 띄우고, 찍고, 끈다)
# 사용: Scripts/demo/screenshots.sh [임시폴더]
set -euo pipefail
cd "$(dirname "$0")/../.."
U="${1:-${TMPDIR:-/tmp}/claude-hub-demo}"; U="${U%/}"
./build.sh >/dev/null
# 원격 접속: 실제 앱과 겹치지 않는 포트와 가짜 tailscale 을 쓴다
export CLAUDE_HUB_REMOTE_PORT=18799 CLAUDE_HUB_TOOLS="$U-tools"
mkdir -p "$CLAUDE_HUB_TOOLS"; rm -f "$CLAUDE_HUB_TOOLS/served" "$CLAUDE_HUB_TOOLS/http-only"
/bin/cp -f Scripts/demo/fake-tailscale.sh "$CLAUDE_HUB_TOOLS/tailscale"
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
c cmd=pane id=T1 pane=files; c cmd=file id=T1 open=src; c cmd=file id=T1 open=src/cart; c cmd=file id=T1 path=src/cart/useCart.ts; sleep 4
shot files 0 files.png
c cmd=shell id=T1 do=add zdotdir="$U/home"; sleep 2
c cmd=shell id=T1 do=type text='clear; git status -sb\n'; sleep 1
c cmd=shell id=T1 do=type text='git log --oneline --graph -8\n'; sleep 1.5
# 가려진 창의 터미널은 그리기를 멈추므로 크기를 살짝 바꿔 다시 그리게 한다
c cmd=resize w=1430 h=880; sleep 0.5; c cmd=resize w=1440 h=880; sleep 1.5
shot shell 0 shell.png
c cmd=pane id=T1 pane=terminal; sleep 0.5
c cmd=select id=history:all:default; sleep 2; c cmd=history-search q=주문; sleep 2; shot history 0 history.png
c cmd=select id=T1; sleep 1
c cmd=git dir="$P/shop-web" tab=log; sleep 2.5
c cmd=resize title=shop-web w=1440 h=880; sleep 1.5; shot gitlog last git-log.png
c cmd=git dir="$P/shop-web" tab=changes; sleep 2
c cmd=resize title=shop-web w=1440 h=880; sleep 1.5; shot gitchanges last git-changes.png
c cmd=close title=shop-web; sleep 1
c cmd=settings; sleep 1.5; shot settings last settings.png
c cmd=lab on=1; c cmd=scroll title=Settings to=bottom; sleep 1
c cmd=click title=Settings x=413 y=257; sleep 1.5  # 실험실 → 원격 접속 "설정…"
# 웹은 터널 없이 이 Mac 에서 바로 찍는다 (Chrome, Node 22 이상). https 인증서가 없어 http 로 연 것처럼 해서 들어간다
touch "$CLAUDE_HUB_TOOLS/http-only"
c cmd=remote method=tailscale do=on; sleep 4
node Scripts/demo/web-shots.mjs "$D" "$CLAUDE_HUB_REMOTE_PORT" docs/images
# 창은 https 로 연 모습으로 찍는다
rm -f "$CLAUDE_HUB_TOOLS/http-only"
c cmd=remote do=off; sleep 2; c cmd=remote method=tailscale do=on; sleep 4
shot remote last remote-window.png
echo "docs/images 에 저장했어요"
