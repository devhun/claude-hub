#!/usr/bin/env python3
"""시연용 지난 대화 기록을 만든다 (최근 세션 / 전체 세션 화면 확인·스크린샷용).
사용: history.py <임시 홈>
~/.claude/projects 와 ~/.claude-profiles/work/projects 아래에 Claude Code 기록 형식(jsonl)으로 쓴다.
내용은 모두 지어낸 예시다."""
import json, os, re, sys, time, uuid

H = sys.argv[1].rstrip("/")
NOW = time.time()
DAY = 86400

# (설정 폴더, 프로젝트, 며칠 전, 제목, 대화)
# 대화: ("u", 요청) / ("a", 답변) / ("t", 도구, 입력[, toolUseResult[, 결과 글]]) / ("s", 압축 요약)
SESSIONS = [
    (".claude", "shop-web", 2, "장바구니 쿠폰 중복 적용 수정", [
        ("u", "쿠폰을 두 번 누르면 할인이 두 번 들어가. 고쳐 줘"),
        ("a", "쿠폰 적용 흐름부터 확인할게요."),
        ("t", "Grep", {"pattern": "applyCoupon"}),
        ("t", "Read", {"file_path": "src/cart/coupon.ts"}),
        ("a", "`applyCoupon` 이 이미 적용된 쿠폰인지 확인하지 않아서 같은 쿠폰이 두 번 더해지고 있어요.\n적용 목록에 있으면 건너뛰도록 고치겠습니다."),
        ("t", "Edit", {"file_path": "src/cart/coupon.ts"}),
        ("t", "Bash", {"command": "npm test -- coupon"}),
        ("a", "같은 쿠폰은 한 번만 적용되도록 고쳤고, 쿠폰 테스트 12개가 모두 통과했어요."),
        ("u", "고마워. 테스트도 하나 추가해 줘"),
        ("t", "Write", {"file_path": "src/cart/coupon.test.ts"}),
        ("a", "같은 쿠폰을 두 번 적용하는 테스트를 추가했어요. 전체 13개 통과합니다."),
    ]),
    (".claude", "shop-web", 12, "결제 페이지 컴포넌트 정리", [
        ("u", "결제 페이지 컴포넌트가 너무 커. 나눠 줘"),
        ("t", "Read", {"file_path": "src/pages/checkout.tsx"}),
        ("a", "주소 입력, 결제 수단, 주문 요약 세 부분으로 나눌게요."),
        ("t", "Write", {"file_path": "src/checkout/AddressForm.tsx"}),
        ("t", "Write", {"file_path": "src/checkout/PaymentMethod.tsx"}),
        ("t", "Write", {"file_path": "src/checkout/OrderSummary.tsx"}),
        ("a", "세 컴포넌트로 나눴고 화면은 그대로예요."),
    ]),
    (".claude", "api-server", 0.5, "주문 API 엔드포인트 정리", [
        ("u", "주문 관련 엔드포인트를 표로 정리해 줘"),
        ("s", "이전 대화 요약:\n\n1. 요청\n   - 주문 API 구조 파악\n2. 진행\n   - `internal/order` 패키지를 읽음"),
        ("t", "Grep", {"pattern": "r\\.(Get|Post|Delete)\\(\"/orders"}, {"mode": "files_with_matches", "numFiles": 2}),
        ("t", "Read", {"file_path": "internal/order/routes.go"}, {"type": "text", "file": {"numLines": 42}}),
        ("t", "Edit", {"file_path": "internal/order/routes.go"}, {"structuredPatch": [{"oldStart": 18, "oldLines": 4, "newStart": 18, "newLines": 5, "lines": [
            " \tr.Get(\"/orders\", h.List)",
            "-\tr.Get(\"/orders/:id\", h.Get)",
            "+\tr.Get(\"/orders/{id}\", h.Get)",
            "+\tr.Delete(\"/orders/{id}\", h.Cancel)",
            " \tr.Post(\"/orders\", h.Create)",
            " }"]}]}),
        ("t", "Bash", {"command": "go test ./internal/order/..."}, {"stdout": "ok  \tshop/api/internal/order\t0.412s\nok  \tshop/api/internal/order/store\t0.208s", "stderr": "", "interrupted": False}),
        ("t", "mcp__claude-artifacts__publish_version", {"title": "주문 API 엔드포인트 정리", "content": "<!DOCTYPE html>..."}, None,
         json.dumps({"slug": "8f1c2d3e-0000-4000-8000-000000000001", "title": "주문 API 엔드포인트 정리",
                     "url": "https://claude.ai/artifact/DemoOrderApiSummary", "version": "1-demo"}, ensure_ascii=False)),
        ("a", "## 주문 API\n\n지금 서버에 있는 주문 엔드포인트는 **4개**예요.\n\n| 메서드 | 경로 | 용도 |\n| --- | --- | --- |\n| GET | `/orders` | 주문 목록 (커서 페이지네이션) |\n| GET | `/orders/{id}` | 주문 상세 |\n| POST | `/orders` | 주문 생성 |\n| DELETE | `/orders/{id}` | 주문 취소 |\n\n확인할 점:\n\n- 취소는 결제 전 주문만 돼요\n- 목록은 최대 100개씩\n  - 기본값은 20개\n\n```go\nr.Get(\"/orders\", h.List)\nr.Post(\"/orders\", h.Create)\n```\n\n> 결제 연동은 `payment` 패키지에 따로 있어요.\n\n자세한 요청·응답 형식은 [주문 API 문서](https://example.com/docs/orders) 에 **정리해 뒀어요**."),
    ]),
    (".claude", "api-server", 1, "주문 목록 API 페이지네이션", [
        ("u", "주문 목록 API 에 커서 기반 페이지네이션 넣어 줘"),
        ("t", "Read", {"file_path": "internal/order/handler.go"}),
        ("a", "`created_at`, `id` 를 묶은 커서를 쓰겠습니다. 다음 페이지가 있으면 `next_cursor` 를 돌려줘요."),
        ("t", "Edit", {"file_path": "internal/order/handler.go"}),
        ("t", "Bash", {"command": "go test ./internal/order/..."}),
        ("a", "페이지네이션을 넣었고 테스트가 통과했어요. 기본 크기는 20개, 최대 100개예요."),
    ]),
    (".claude", "api-server", 20, "로그 형식 JSON 으로 통일", [
        ("u", "로그를 JSON 으로 통일하고 싶어"),
        ("a", "표준 라이브러리 `slog` 의 JSON 핸들러로 바꿀게요."),
        ("t", "Edit", {"file_path": "cmd/server/main.go"}),
        ("a", "모든 로그가 JSON 한 줄로 나와요. 요청 ID 도 함께 찍힙니다."),
    ]),
    (".claude", "docs-site", 30, "배포 가이드 작성", [
        ("u", "배포 가이드 문서 써 줘"),
        ("t", "Read", {"file_path": "package.json"}),
        ("t", "Write", {"file_path": "docs/deploy.md"}),
        ("a", "빌드, 환경 변수, 롤백 순서로 배포 가이드를 썼어요."),
        ("u", "롤백은 명령어 예시도 넣어 줘"),
        ("t", "Edit", {"file_path": "docs/deploy.md"}),
        ("a", "이전 버전으로 되돌리는 명령과 확인 방법을 예시로 넣었어요."),
    ]),
    (".claude-profiles/work", "design-system", 3, "버튼 다크 모드 색 수정", [
        ("u", "다크 모드에서 보조 버튼 글자가 잘 안 보여"),
        ("t", "Read", {"file_path": "src/tokens/color.ts"}),
        ("a", "보조 버튼이 밝은 모드 글자색을 그대로 쓰고 있어요. 다크 모드 토큰을 따로 두겠습니다."),
        ("t", "Edit", {"file_path": "src/tokens/color.ts"}),
        ("a", "다크 모드 대비가 4.8:1 이 되도록 고쳤어요."),
    ]),
    (".claude-profiles/work", "design-system", 15, "색 토큰 이름 정리", [
        ("u", "색 토큰 이름이 제각각이야. 규칙 맞춰 줘"),
        ("a", "`color.<용도>.<단계>` 형식으로 맞추겠습니다."),
        ("t", "Bash", {"command": "npm run lint:tokens"}),
        ("a", "토큰 42개 이름을 바꾸고 쓰는 곳도 모두 고쳤어요."),
    ]),
]

# 열려 있는 세션(setup.sh 의 shop-web 탭)의 대화. 대화 탭 화면용이며 fake-claude.py 의 터미널 화면과 같은 내용이다
OPEN = ("aaaaaaa1-0000-4000-8000-000000000001", ".claude", "shop-web", 0.01, "장바구니 합계 즉시 갱신", [
    ("u", "장바구니에서 수량을 바꾸면 합계가 바로 갱신되게 해줘"),
    ("a", "장바구니 합계를 계산하는 곳부터 확인할게요."),
    ("t", "Read", {"file_path": "src/cart/CartSummary.tsx"}, {"type": "text", "file": {"numLines": 84}}),
    ("t", "Grep", {"pattern": "useCartTotal"}, {"mode": "files_with_matches", "numFiles": 3}),
    ("t", "Edit", {"file_path": "src/cart/useCart.ts"}, {"structuredPatch": [{"oldStart": 41, "oldLines": 3, "newStart": 41, "newLines": 5, "lines": [
        " const setQuantity = (id: string, qty: number) => {",
        "-  items[id].qty = qty",
        "+  setItems(prev => ({ ...prev, [id]: { ...prev[id], qty } }))",
        "+  // 합계는 items 에서 매번 다시 계산",
        "+  track('cart_quantity_changed', { id, qty })",
        " }"]}]}),
    ("t", "Bash", {"command": "npm test -- cart"}, {"stdout": "Tests: 18 passed, 18 total", "stderr": "", "interrupted": False}),
    ("t", "mcp__claude-artifacts__publish_version", {"title": "장바구니 합계 흐름", "content": "<!DOCTYPE html>..."}, None,
     json.dumps({"slug": "8f1c2d3e-0000-4000-8000-000000000002", "title": "장바구니 합계 흐름",
                 "url": "https://claude.ai/artifact/DemoCartTotalFlow", "version": "1-demo"}, ensure_ascii=False)),
    ("a", "수량을 바꾸면 합계가 **바로 갱신**돼요. 바뀐 동작은 이래요.\n\n```markdown\n| 동작 | 전 | 후 |\n| --- | --- | --- |\n| 수량 변경 | 새로 고침해야 반영 | 바로 반영 |\n| 상품 삭제 | 바로 반영 | 바로 반영 |\n| 쿠폰 적용 | 합계가 늦게 바뀜 | 바로 반영 |\n```\n\n- 합계는 `items` 에서 매번 다시 계산해요\n- 장바구니 테스트 18개가 모두 통과했어요"),
])


def write(config, project, days, title, talk, sid=None):
    cwd = f"{H}/projects/{project}"
    folder = f"{H}/{config}/projects/" + re.sub(r"[^A-Za-z0-9]", "-", cwd)
    os.makedirs(folder, exist_ok=True)
    sid = sid or str(uuid.uuid5(uuid.NAMESPACE_URL, f"{config}/{project}/{title}"))
    t0 = NOW - days * DAY
    lines = []
    def absolute(inp):
        # 실제 기록처럼 파일 경로는 절대 경로로
        if isinstance(inp.get("file_path"), str) and not inp["file_path"].startswith("/"):
            return {**inp, "file_path": f"{cwd}/{inp['file_path']}"}
        return inp
    for i, m in enumerate(talk):
        ts = time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime(t0 + i * 40))
        base = {"cwd": cwd, "sessionId": sid, "timestamp": ts, "isSidechain": False, "uuid": str(uuid.uuid4())}
        if m[0] == "s":
            lines.append({**base, "type": "user", "isCompactSummary": True, "isVisibleInTranscriptOnly": True,
                          "message": {"role": "user", "content": m[1]}})
        elif m[0] == "u":
            lines.append({**base, "type": "user", "message": {"role": "user", "content": m[1]}})
        elif m[0] == "a":
            lines.append({**base, "type": "assistant",
                          "message": {"role": "assistant", "content": [{"type": "text", "text": m[1]}]}})
        else:
            tid = "toolu_" + uuid.uuid4().hex[:20]
            lines.append({**base, "type": "assistant", "message": {"role": "assistant", "content": [
                {"type": "tool_use", "id": tid, "name": m[1], "input": absolute(m[2])}]}})
            result = {**base, "type": "user", "message": {"role": "user", "content": [
                {"type": "tool_result", "tool_use_id": tid, "content": m[4] if len(m) > 4 else "ok"}]}}
            if len(m) > 3 and m[3] is not None:
                result["toolUseResult"] = m[3]
            lines.append(result)
    lines.append({"type": "ai-title", "sessionId": sid, "aiTitle": title})
    path = f"{folder}/{sid}.jsonl"
    with open(path, "w") as f:
        for l in lines:
            f.write(json.dumps(l, ensure_ascii=False) + "\n")
    t = t0 + len(talk) * 40
    os.utime(path, (t, t))


for s in SESSIONS:
    write(*s)
write(*OPEN[1:], sid=OPEN[0])
print(f"지난 대화 {len(SESSIONS)}개")
