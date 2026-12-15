#!/bin/bash
# 시연용 가짜 tailscale: 원격 접속 창을 "연결됨" 으로 찍기 위한 것. 실제 네트워크에는 아무것도 열지 않는다
# FAKE_TS_HTTPS=0 이거나 같은 폴더에 http-only 파일이 있으면 HTTPS 인증서가 꺼진 tailnet 처럼 군다. 받은 명령은 calls 파일에 남긴다
D="$(dirname "$0")"; S="$D/served"; N=my-mac.example.ts.net
echo "$*" >> "$D/calls"
if [ "${FAKE_TS_HTTPS:-1}" = 1 ] && [ ! -f "$D/http-only" ]; then CERT="\"CertDomains\":[\"$N\"],"; else CERT=""; fi
case "$*" in
  "status --json") echo "{\"BackendState\":\"Running\",$CERT\"CurrentTailnet\":{\"MagicDNSEnabled\":true},\"Self\":{\"DNSName\":\"$N.\"}}" ;;
  "serve status --json")
    if [ -f "$S" ]; then read -r p port < "$S"
      echo "{\"Web\":{\"$N:$p\":{\"Handlers\":{\"/claude-hub\":{\"Proxy\":\"http://127.0.0.1:$port\"}}}}}"
    else echo '{}'; fi ;;
  "serve --bg --yes --https=443 "*) echo "443 ${@: -1}" > "$S" ;;
  "serve --bg --yes --http=80 "*http*) ;;          # https 로 보내는 설정
  "serve --bg --yes --http=80 "*) echo "80 ${@: -1}" > "$S" ;;
  *"--https=443 "*" off") rm -f "$S" ;;
  *" off") [ -f "$S" ] && grep -q '^80 ' "$S" && rm -f "$S"; true ;;
  *) exit 1 ;;
esac
