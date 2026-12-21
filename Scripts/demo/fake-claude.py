#!/usr/bin/python3
# README 스크린샷용 가짜 claude: 실제 계정·대화 없이 예시 대화 화면만 그린다
import json, os, shutil, signal, subprocess, sys, time, unicodedata

args = sys.argv[1:]
conf = os.environ.get("CLAUDE_CONFIG_DIR") or os.path.join(os.environ["HOME"], ".claude")
work = "claude-profiles" in conf

if args[:2] == ["auth", "status"]:
    print(json.dumps({"loggedIn": True,
                      "email": "me@company.example" if work else "me@example.com",
                      "subscriptionType": "team" if work else "max"}))
    sys.exit(0)

if "-p" in args:
    # 지난 대화 자연어 검색 흉내: 검색어를 돌려주고, 후보에서는 쿠폰이 나온 것을 고른다
    text = sys.stdin.read()
    time.sleep(float(os.environ.get("CLAUDE_HUB_FAKE_DELAY", "1.5")))
    if "후보:" in text:
        blocks = text.split("후보:", 1)[1].strip().split("\n\n")
        out = {"picks": [{"n": i + 1, "reason": "같은 쿠폰이 두 번 더해지던 문제를 고치고 테스트를 추가한 대화"}
                         for i, b in enumerate(blocks) if "쿠폰" in b]}
    else:
        out = {"concepts": [["쿠폰", "테스트", "coupon"]], "days": None}
    print(json.dumps({"type": "result", "is_error": False, "result": "", "structured_output": out}))
    sys.exit(0)

sid = None
for flag in ("--session-id", "--resume"):
    if flag in args:
        sid = args[args.index(flag) + 1]
cwd = os.getcwd()
name = os.path.basename(cwd)

def hook(event, **extra):
    """앱이 등록한 훅을 실제 claude 처럼 불러 세션 상태(작업 중·입력 필요)를 바꾼다"""
    try:
        hooks = json.load(open(os.path.join(conf, "settings.json")))["hooks"][event]
        cmd = hooks[0]["hooks"][0]["command"]
    except Exception:
        return
    payload = dict(session_id=sid, hook_event_name=event, cwd=cwd, **extra)
    subprocess.run(cmd, shell=True, input=json.dumps(payload).encode())

def trust_dialog():
    """처음 여는 폴더의 신뢰 확인 창 흉내 (CLAUDE_HUB_FAKE_TRUST=1 일 때). 화살표·엔터로 고른다"""
    import termios, tty
    fd = sys.stdin.fileno(); old = termios.tcgetattr(fd); tty.setcbreak(fd)
    opts = ["Yes, I trust this folder", "No, exit"]; cur = 0
    def draw():
        sys.stdout.write("\033[2J\033[H Accessing workspace:\n\n " + cwd + "\n\n Files here can run code and change settings without asking.\n\n")
        for i, o in enumerate(opts):
            sys.stdout.write((" ❯ " if i == cur else "   ") + f"{i + 1}. {o}\n")
        sys.stdout.flush()
    draw()
    try:
        while True:
            c = os.read(fd, 8)
            if c in (b"\x1b[A", b"\x1bOA"): cur = max(0, cur - 1); draw()
            elif c in (b"\x1b[B", b"\x1bOB"): cur = min(1, cur + 1); draw()
            elif c in (b"\r", b"\n"): break
    finally:
        termios.tcsetattr(fd, termios.TCSADRAIN, old)
    sys.stdout.write("\033[2J\033[H"); sys.stdout.flush()
    if cur == 1: sys.exit(1)

if os.environ.get("CLAUDE_HUB_FAKE_TRUST") == "1" and "--resume" not in args:
    trust_dialog()

R = "\033[0m"; B = "\033[1m"; DIM = "\033[2m"
GRAY = "\033[38;5;245m"; ORANGE = "\033[38;2;215;119;87m"; GREEN = "\033[38;5;71m"
RED_BG = "\033[48;2;61;1;0m"; GREEN_BG = "\033[48;2;2;40;0m"; BLUE = "\033[38;5;75m"
USER_BG = "\033[48;5;237m"

def w(s):
    return sum(2 if unicodedata.east_asian_width(c) in "WF" else 1 for c in s)

cols = shutil.get_terminal_size((100, 40)).columns

def user(text):
    pad = max(0, cols - 2 - w(text) - 2)
    print(f"{USER_BG}{B} > {text}{' ' * pad}{R}")
    print()

def say(text):
    print(f"{B}⏺{R} {text}")
    print()

def tool(name, arg, result):
    print(f"{GREEN}⏺{R} {B}{name}{R}({arg})")
    print(f"  {GRAY}⎿  {result}{R}")
    print()

def diff(lines):
    for n, sign, code in lines:
        if sign == "-":
            print(f"      {RED_BG}{n:>3} - {code}{' ' * max(0, cols - 16 - w(code))}{R}")
        elif sign == "+":
            print(f"      {GREEN_BG}{n:>3} + {code}{' ' * max(0, cols - 16 - w(code))}{R}")
        else:
            print(f"      {GRAY}{n:>3}{R}   {code}")
    print()

def prompt_box(hint="? for shortcuts"):
    line = "─" * (cols - 2)
    print(f"{GRAY}╭{line}╮{R}")
    print(f"{GRAY}│{R} > {' ' * (cols - 5)}{GRAY}│{R}")
    print(f"{GRAY}╰{line}╯{R}")
    print(f"  {GRAY}{hint}{R}")

def render():
    global cols
    cols = shutil.get_terminal_size((100, 40)).columns
    print("\033[2J\033[H", end="")
    if name == "shop-web":
        user("장바구니에서 수량을 바꾸면 합계가 바로 갱신되게 해줘")
        say("장바구니 합계를 계산하는 곳부터 확인할게요.")
        tool("Read", "src/cart/CartSummary.tsx", "Read 84 lines")
        tool("Search", 'pattern: "useCartTotal"', "Found 3 files")
        print(f"{GREEN}⏺{R} {B}Update{R}(src/cart/useCart.ts)")
        print(f"  {GRAY}⎿  Updated src/cart/useCart.ts with 3 additions and 1 removal{R}")
        diff([(41, " ", "const setQuantity = (id: string, qty: number) => {"),
              (42, "-", "  items[id].qty = qty"),
              (42, "+", "  setItems(prev => ({ ...prev, [id]: { ...prev[id], qty } }))"),
              (43, "+", "  // 합계는 items 에서 매번 다시 계산"),
              (44, "+", "  track('cart_quantity_changed', { id, qty })"),
              (45, " ", "}")])
        tool("Bash", "npm test -- cart", "Tests: 18 passed, 18 total")
        say("수량을 바꾸면 상태를 새 객체로 교체하도록 고쳐서 합계가 바로 다시 계산됩니다.\n  장바구니 테스트 18개가 모두 통과했어요.")
        prompt_box()
        pass  # hook("SessionStart")
        pass  # hook("Stop")
    elif name == "api-server":
        user("주문 목록 API 에 페이지네이션 추가하고 테스트도 만들어줘")
        say("주문 목록 핸들러와 기존 테스트를 먼저 볼게요.")
        tool("Read", "internal/order/handler.go", "Read 132 lines")
        tool("Read", "internal/order/handler_test.go", "Read 76 lines")
        print(f"{ORANGE}✻{R} {ORANGE}Writing tests…{R} {GRAY}(42s · ↓ 1.2k tokens · esc to interrupt){R}")
        print()
        prompt_box()
        pass  # hook("SessionStart")
        pass  # hook("UserPromptSubmit", prompt="주문 목록 API 에 페이지네이션 추가하고 테스트도 만들어줘")
    elif name == "design-system":
        user("버튼 컴포넌트 색상 토큰을 새 팔레트로 바꿔줘")
        say("토큰 파일을 고치기 전에 빌드 스크립트를 실행해 현재 상태를 확인하겠습니다.")
        line = "─" * (cols - 2)
        print(f"{BLUE}╭{line}╮{R}")
        rows = [f"{B}Bash command{R}", "", "  npm run tokens:build", "  디자인 토큰을 다시 생성합니다", "",
                "Do you want to proceed?", f"{BLUE}❯ 1. Yes{R}", "  2. Yes, and don't ask again for npm run commands",
                "  3. No, and tell Claude what to do differently (esc)"]
        for r in rows:
            vis = w(r.replace(B, "").replace(R, "").replace(BLUE, ""))
            print(f"{BLUE}│{R} {r}{' ' * max(0, cols - 4 - vis)} {BLUE}│{R}")
        print(f"{BLUE}╰{line}╯{R}")
        pass  # hook("SessionStart")
        pass  # hook("PermissionRequest", tool_name="Bash")
    else:
        user("README 에 설치 방법 정리해줘")
        say("README 를 정리했습니다. 설치 · 실행 · 설정 순서로 나눴어요.")
        prompt_box()
        pass  # hook("SessionStart")
        pass  # hook("Stop")



def send_hooks():
    if name == "shop-web" or name not in ("api-server", "design-system"):
        hook("SessionStart"); hook("Stop")
    elif name == "api-server":
        hook("SessionStart"); hook("UserPromptSubmit", prompt="주문 목록 API 에 페이지네이션 추가하고 테스트도 만들어줘")
    else:
        hook("SessionStart"); hook("PermissionRequest", tool_name="Bash")

render()
send_hooks()
signal.signal(signal.SIGWINCH, lambda *_: (render(), sys.stdout.flush()))
sys.stdout.flush()
signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
signal.signal(signal.SIGHUP, lambda *_: sys.exit(0))
while True:
    time.sleep(3600)
