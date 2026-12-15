#!/bin/bash
# README 스크린샷용 시연 인스턴스: 임시 홈·데이터에 데모 프로젝트·프로필·세션을 만들고 앱을 띄운다.
# 실제 계정·대화·경로가 찍히지 않도록 claude 대신 예시 대화를 그리는 fake-claude.py 를 쓴다.
# 사용: Scripts/demo/setup.sh [임시폴더]   (먼저 ./build.sh 로 build/Claude Hub.app 을 만든다)
#   → 조작은 Scripts/ui-control.sh uitest <임시폴더>/data cmd=... 로 한다
set -euo pipefail
DEMO="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DEMO/../.." && pwd)"
U="${1:-${TMPDIR:-/tmp}/claude-hub-demo}"
U="${U%/}"
H=$U/home; D=$U/data
rm -rf "$U"; mkdir -p "$H/.claude" "$H/.claude-profiles/work" "$H/.local/bin" "$D/status" "$D/usage" "$H/projects"
ln -sf "$DEMO/fake-claude.py" "$H/.local/bin/claude"
# 셸 패널 시연용 zsh 설정 (ZDOTDIR=$H 로 띄우면 실제 홈의 설정·기록을 쓰지 않는다)
cat > "$H/.zshrc" <<'Z'
PROMPT='%F{cyan}%1~%f %# '
RPROMPT=''
Z

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME="Demo" GIT_AUTHOR_EMAIL="demo@example.com" GIT_COMMITTER_NAME="Demo" GIT_COMMITTER_EMAIL="demo@example.com"
c() { # c <날짜(일 전)> <메시지> [파일 내용 추가할 파일]
  local d=$(( $(date +%s) - $1 * 86400 - RANDOM % 7200 ))
  case "${3:-}" in *.ts) echo "// $2" >> "$3" ;; *) echo "$2" >> "${3:-CHANGELOG.md}" ;; esac; git add -A
  GIT_AUTHOR_DATE="$d +0900" GIT_COMMITTER_DATE="$d +0900" git commit -qm "$2"
}

# shop-web: 브랜치·병합이 있는 저장소
mkdir -p "$H/projects/shop-web/src/cart" && cd "$H/projects/shop-web"
git init -qb main
mkdir -p docs src/components public
cat > README.md <<'M'
# shop-web

장바구니와 결제를 담당하는 쇼핑몰 웹 프런트엔드.

![장바구니 흐름](docs/cart-flow.svg)

## 시작하기

```bash
npm install
npm run dev
```

## 폴더

| 폴더 | 내용 |
| --- | --- |
| `src/cart` | 장바구니 상태와 합계 계산 |
| `src/components` | 화면 부품 |
| `docs` | 설계 문서와 그림 |

- 합계는 **항상 items 에서 다시 계산**한다
- 쿠폰은 한 번에 하나만 적용한다
M
cat > docs/cart-flow.svg <<'M'
<svg xmlns="http://www.w3.org/2000/svg" width="560" height="120" viewBox="0 0 560 120" font-family="Helvetica" font-size="15" text-anchor="middle">
  <rect width="560" height="120" rx="12" fill="#26262b"/>
  <g fill="#0a84ff"><rect x="24" y="38" width="130" height="44" rx="8"/><rect x="215" y="38" width="130" height="44" rx="8"/><rect x="406" y="38" width="130" height="44" rx="8" fill="#30a46c"/></g>
  <g stroke="#9a9aa2" stroke-width="2" fill="none"><path d="M158 60h50m-8-6 8 6-8 6M349 60h50m-8-6 8 6-8 6"/></g>
  <g fill="#fff"><text x="89" y="65">수량 변경</text><text x="280" y="65">items 갱신</text><text x="471" y="65">합계 표시</text></g>
</svg>
M
cat > src/components/ProductCard.tsx <<'M'
import { useCart } from '@/cart/useCart'
import { formatPrice } from '../lib/format'

interface Product {
  id: string
  name: string
  price: number
  soldOut?: boolean
}

/** 상품 하나. 품절이면 담기 버튼을 막는다 */
export function ProductCard({ product }: { product: Product }) {
  const { add, quantity } = useCart(product.id)
  const label = product.soldOut ? '품절' : quantity > 0 ? `담김 ${quantity}` : '담기'

  return (
    <article className="product-card">
      <h3>{product.name}</h3>
      <p>{formatPrice(product.price)}</p>
      <button disabled={product.soldOut} onClick={() => add(product)}>
        {label}
      </button>
    </article>
  )
}
M
mkdir -p src/lib src/cart
cat > src/cart/useCart.ts <<'M'
import { useState } from 'react'

export interface CartItem { id: string; price: number; qty: number }

/** 상품 하나의 장바구니 상태 */
export function useCart(id: string) {
  const [items, setItems] = useState<Record<string, CartItem>>({})
  const quantity = items[id]?.qty ?? 0
  const add = (p: { id: string; price: number }) =>
    setItems(prev => ({ ...prev, [p.id]: { ...p, qty: quantity + 1 } }))
  return { items, add, quantity }
}
M
cat > src/lib/format.ts <<'M'
/** 원화 표시: 12000 → ₩12,000 */
export function formatPrice(value: number): string {
  return new Intl.NumberFormat('ko-KR', { style: 'currency', currency: 'KRW' }).format(value)
}
M
printf '{\n  // 경로 별칭\n  "compilerOptions": { "strict": true, "jsx": "react-jsx", "paths": { "@/*": ["./src/*"] } }\n}\n' > tsconfig.json
c 20 "chore: 프로젝트 초기 설정"
c 18 "feat: 상품 목록 페이지"
git checkout -qb feature/cart
c 16 "feat: 장바구니 담기" src/cart/useCart.ts
c 15 "feat: 장바구니 수량 변경" src/cart/useCart.ts
git checkout -q main
c 14 "fix: 상품 이미지 비율 깨짐 수정"
GIT_AUTHOR_DATE="$(( $(date +%s) - 13*86400 )) +0900" GIT_COMMITTER_DATE="$(( $(date +%s) - 13*86400 )) +0900" git merge -q --no-ff feature/cart -m "Merge branch 'feature/cart'"
git checkout -qb feature/payment
c 10 "feat: 결제 수단 선택 화면" src/payment.ts
c 8 "feat: 카드 결제 연동" src/payment.ts
git checkout -q main
c 9 "docs: 개발 환경 안내 추가" docs/SETUP.md
GIT_AUTHOR_DATE="$(( $(date +%s) - 7*86400 )) +0900" GIT_COMMITTER_DATE="$(( $(date +%s) - 7*86400 )) +0900" git merge -q --no-ff feature/payment -m "Merge branch 'feature/payment'"
c 5 "refactor: 장바구니 상태 관리 정리" src/cart/useCart.ts
git tag -a v1.2.0 -m "v1.2.0"
git checkout -qb fix/coupon
c 3 "fix: 쿠폰 중복 적용 막기" src/coupon.ts
git checkout -q main
c 2 "feat: 주문 내역 페이지"
c 1 "chore: 의존성 업데이트" package.json
git checkout -qb feature/cart-total
c 0 "feat: 장바구니 합계 즉시 갱신" src/cart/useCart.ts
printf 'export const total = (items) =>\n  items.reduce((s, i) => s + i.price * i.qty, 0)\n' > src/cart/CartSummary.tsx
printf '\nconst setQuantity = (id, qty) => {\n  setItems(prev => ({ ...prev, [id]: { ...prev[id], qty } }))\n}\n' >> src/cart/useCart.ts
git add src/cart/CartSummary.tsx
echo "- 수량 변경 시 합계 즉시 갱신" >> CHANGELOG.md

# api-server · design-system · docs
for p in api-server design-system docs-site libs/ui-kit libs/utils; do
  mkdir -p "$H/projects/$p" && cd "$H/projects/$p" && git init -qb main
  c 6 "chore: 초기 설정" README.md; c 2 "feat: 기본 구조"; c 1 "fix: 설정 정리"
done
cd "$H/projects/api-server" && echo "// TODO" >> handler.go

# 최근 세션 / 전체 세션 화면용 지난 대화 기록
python3 "$DEMO/history.py" "$H" >/dev/null

cat > "$D/profiles.json" <<J
[{"id":"work","name":"회사","configDir":"$H/.claude-profiles/work"}]
J
S1=aaaaaaa1-0000-4000-8000-000000000001; S2=aaaaaaa2-0000-4000-8000-000000000002
S3=aaaaaaa3-0000-4000-8000-000000000003; S4=aaaaaaa4-0000-4000-8000-000000000004
S5=aaaaaaa5-0000-4000-8000-000000000005
cat > "$D/workspace.json" <<J
{"tabs":[
 {"id":"T1","sessionId":"$S1","cwd":"$H/projects/shop-web","open":true},
 {"id":"T2","sessionId":"$S2","cwd":"$H/projects/api-server","open":true},
 {"id":"T4","sessionId":"$S4","cwd":"$H/projects/docs-site","open":true},
 {"id":"T5","sessionId":"$S5","cwd":"$H/projects","open":true},
 {"id":"T3","sessionId":"$S3","cwd":"$H/projects/design-system","open":true,"profileId":"work"}],
 "selectedId":"T1","recentDirs":[]}
J
st() { # st <sid> <폴더> <비용> <분> <컨텍스트 토큰> <추가> <삭제>
cat > "$D/status/$1.json" <<J
{"session_id":"$1","cwd":"$2","model":{"id":"claude-opus-5-5","display_name":"Opus 5.5"},
 "workspace":{"current_dir":"$2","project_dir":"$2"},"version":"2.1.341",
 "cost":{"total_cost_usd":$3,"total_duration_ms":$(( $4 * 60000 )),"total_api_duration_ms":600000,"total_lines_added":$6,"total_lines_removed":$7},
 "context_window":{"total_input_tokens":$5,"total_output_tokens":2000,"context_window_size":1000000,
  "current_usage":{"input_tokens":$5,"output_tokens":2000,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}
J
}
st $S1 "$H/projects/shop-web" 3.42 47 384000 128 41
st $S2 "$H/projects/api-server" 1.87 22 212000 64 12
st $S3 "$H/projects/design-system" 0.95 15 98000 30 8
st $S4 "$H/projects/docs-site" 0.41 9 61000 22 5
st $S5 "$H/projects" 0.66 12 74000 18 3

now=$(date +%s)
us() { echo "{\"fiveHour\":{\"resetsAt\":$(( now + $2 )),\"usedPercent\":$3},\"sevenDay\":{\"resetsAt\":$(( now + $4 )),\"usedPercent\":$5},\"updatedAt\":$now}" > "$D/usage/$(echo "$1" | sed -e 's#^/private##' -e 's#/#_#g').json"; }
us "$H/.claude" 6000 34 300000 21
us "$H/.claude-profiles/work" 9000 12 500000 8

# 실행 (Scripts/ui-test.sh 와 같은 환경. claude 는 위의 가짜 스크립트)
cd "$ROOT"
CLAUDE_HUB_SIMULATE_NO_CLAUDE="$H" CLAUDE_HUB_HOME="$D" CLAUDE_HUB_CONTROL="uitest" CLAUDE_HUB_QUIET=1 \
  "build/Claude Hub.app/Contents/MacOS/ClaudeHub" >"$U/app.log" 2>&1 &
echo $! > "$U/pid"
for _ in $(seq 1 50); do [ -s "$D/snapshots/last.txt" ] && break; sleep 0.2; done
echo "시연 인스턴스 PID $(cat "$U/pid"), 폴더 $U"; cat "$D/snapshots/last.txt" 2>/dev/null
