#!/bin/bash
# 시연용 가짜 tailscale: 원격 접속 창을 "연결됨" 으로 찍기 위한 것. 실제 네트워크에는 아무것도 열지 않는다
S="$(dirname "$0")/served"
case "$*" in
  "status --json") echo '{"BackendState":"Running","CurrentTailnet":{"MagicDNSEnabled":true},"Self":{"DNSName":"my-mac.example.ts.net."}}' ;;
  "serve status --json")
    [ -f "$S" ] && echo "{\"Web\":{\"my-mac.example.ts.net:80\":{\"Handlers\":{\"/claude-hub\":{\"Proxy\":\"http://127.0.0.1:$(cat "$S")\"}}}}}" || echo '{}' ;;
  "serve --bg "*) echo "${@: -1}" > "$S" ;;
  *" off") rm -f "$S" ;;
  *) exit 1 ;;
esac
