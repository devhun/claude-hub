<p align="center">
  <img src="docs/images/icon.png" width="128" alt="Claude Hub 아이콘">
</p>

<h1 align="center">Claude Hub</h1>

<p align="center">Claude Code 세션 여러 개를 한 창에서 관리하는 macOS 앱</p>

<p align="center">
  <a href="https://github.com/devhun/claude-hub/releases/latest"><img src="https://img.shields.io/github/v/release/devhun/claude-hub?label=%EB%A6%B4%EB%A6%AC%EC%A6%88" alt="최신 릴리즈"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-000000?logo=apple&logoColor=white" alt="macOS 13 이상">
  <img src="https://img.shields.io/badge/Swift-SwiftUI-F05138?logo=swift&logoColor=white" alt="Swift · SwiftUI">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/devhun/claude-hub?label=%EB%9D%BC%EC%9D%B4%EC%84%A0%EC%8A%A4" alt="MIT 라이선스"></a>
</p>

<p align="center">
  <img src="docs/images/main.png" width="900" alt="Claude Hub 메인 화면: 왼쪽에 프로필별 세션 목록과 사용량, 오른쪽에 Claude Code 터미널과 상태 막대">
</p>
<p align="center"><sub>스크린샷의 프로젝트·계정·대화는 모두 시연용 예시입니다.</sub></p>

> 개인이 만든 비공식 도구이며 Anthropic 과 관련이 없다.

터미널에 Claude Code 를 여러 개 띄워 두고 쓰다 보면, 터미널 앱을 껐다 켜거나 재부팅하면 세션이 모두 사라진다. Claude Hub 는 세션을 앱 안의 터미널에서 실행하고, 앱을 다시 켜면 열려 있던 세션을 `claude --resume <session-id>` 로 다시 연다. 세션마다 셸·대화·Git·파일 탭을 붙여, 터미널을 오가지 않고 한 창에서 작업을 확인한다.

## 주요 기능

### 세션 관리

- **세션 목록**: 왼쪽에 세션 목록과 상태(작업 중 / 입력 필요 / 종료됨), Remote Control 연결 여부. 끌어서 순서를 바꾸면 저장된다 (전체 보기 트리에서는 같은 프로필 안에서만)
- **내장 터미널**: 진짜 `claude` CLI 를 실행하므로 슬래시 명령, 권한 요청 등 CLI 기능이 그대로 동작 ([SwiftTerm](https://github.com/migueldeicaza/SwiftTerm))
- **종료 후 복원**: 앱을 끄면 열린 세션 목록을 저장하고 세션을 끈다. 다시 켜면 그 세션들을 이어서 연다
  - `/exit` · Ctrl-D 로 직접 종료한 세션과 탭을 닫은 세션은 다시 열지 않음
  - 재부팅 때도 같은 흐름 (로그인 시 실행을 켜 두면 부팅 후 자동으로 열림)
  - 새 세션을 Remote Control 을 켠 채로 시작하는 옵션 (툴바의 안테나 버튼 또는 설정)
  - Remote Control(`/rc`)이 켜져 있던 세션은 `--remote-control` 을 붙여 다시 열어 원격 연결도 이어짐
- **종료 확인**: 작업 중이거나 입력을 기다리는 세션이 있으면 끄기 전에 끝나면 종료 / 지금 종료 / 취소를 묻는다. 재시동·로그아웃 때도 같다
- **다른 터미널 세션 가져오기**: iTerm 등에서 실행 중인 세션을 목록에 보여 주고, 가져오면 그 터미널의 Claude 를 종료한 뒤 같은 대화를 앱에서 이어서 연다
- **최근 세션 / 전체 세션**: 사이드바의 두 줄을 누르면 지난 대화 목록과 대화 내용을 보여 주고, 아래 막대의 "이어서 열기"로 `--resume` 해서 연다 (재부팅으로 사라진 터미널 세션 복구용)
  - 최근 세션은 최근 7일, 전체 세션은 이 Mac 의 모든 기록을 폴더 트리로 묶어 보여 준다(경로순·최근순). 앱이나 다른 터미널에서 열려 있는 세션은 뺀다
  - 목록 위 검색창으로 요청·답변 본문, 제목, 폴더에서 찾는다. 도구 입력·결과까지 찾을 수도 있다
  - ✨ 를 켜면 자연어 검색: "지난주에 쿠폰 버그 고친 대화"처럼 쓰고 엔터를 누르면 Claude(Sonnet)가 맞는 세션을 이유와 함께 고른다. 검색어로 찾은 상위 20개 세션의 발췌를 그 프로필의 Claude 계정으로 보내며, 이 질문은 세션 기록에 남지 않는다
  - 검색은 지금 열려 있는 세션에서도 찾는다. "열려 있음" 표시가 붙고, 열면 그 세션으로 간다
  - 대화 내용은 Claude Code 터미널처럼 요청·답변·도구 사용과 결과(수정 diff, 명령 출력 앞부분)를 보여 주고, 답변의 Markdown(표·목록·코드·링크)을 해석한다. 생각·하위 에이전트 대화는 빼고, 대화를 압축한 지점의 요약은 접어 둔다
  - 그 세션이 올린 아티팩트(claude.ai 링크)를 페이지 제목으로 보여 주고 바로 열 수 있다. 목록에서는 아티팩트가 있는 세션에 문서 아이콘이 붙는다
- **서브에이전트 보기**: 세션이 띄운 서브에이전트(Agent 도구)를 세션 목록에서 그 세션 아래에 걸린 시간과 함께 보여 준다
  - 터미널 위 오른쪽에 떠 있는 패널로 서브에이전트 목록과 고른 서브에이전트의 기록(받은 지시·답변·도구 사용·결과 보고)을 본다. 터미널 크기는 바뀌지 않는다
  - 새 서브에이전트가 시작되면 패널이 열리고, 탭 줄 오른쪽 버튼으로 숨기거나 다시 연다
  - 서브에이전트는 세션의 claude 안에서 돌기 때문에 Claude Code 가 남기는 기록 파일을 읽어 보여 준다. 끝난 서브에이전트는 그 요청이 끝나면 목록에서 빠진다

### 지휘 세션 (오케스트레이션)

지휘 세션은 다른 Claude Code 세션(연주 세션)을 열어 일을 나눠 맡기는 세션이다. 큰 작업을 폴더·범위별로 나눠 여러 세션에서 동시에 돌리고, 지휘 세션이 결과를 모은다.

- **만들기**: 새 세션 메뉴의 "지휘 세션으로 열기…", 또는 열린 세션을 오른쪽 클릭해 "지휘 세션으로 다시 열기" (대화는 `--resume` 으로 이어진다). 목록에서 이름 앞에 "지휘" 칩이 붙는다
- **연주 세션**: 지휘 세션이 앱의 MCP 도구로 연다. 각자 터미널이 있는 보통 Claude Code 세션이라 작업한 대화는 전체 세션에도 남는다
  - 목록에서 지휘 세션 아래에 들여 써서 보이고, 지휘 세션과 프로필이 다르면 프로필 이름 칩이 붙는다
  - 지시와 겹치지 않게 늘 읽기 전용(자물쇠)이다. 터미널 위 배너의 "직접 조작"으로 잠시 풀 수 있다
  - 열려 있는 일반 세션을 오른쪽 클릭 → "지휘 세션 아래로 넣기"로 연주 세션으로 넣을 수 있다 (지휘 세션이 여럿이면 골라서)
  - 동시에 열 수 있는 수는 설정 → 지휘 세션 → 연주 세션 수 (기본 8개). ⌘1~⌘9 이동에서는 빠진다
- **사용자 확인은 지휘 세션으로**: 연주 세션이 폴더 신뢰 확인이나 권한 요청에서 멈추면 앱이 화면을 읽어 질문과 선택지를 지휘 세션에 넘긴다. 지휘 세션은 사용자에게 묻고, 사용자가 고른 대로 답한다 (이 두 도구는 쓸 때마다 사용자 승인을 받는다)
- **지휘 세션 깨우기**: 지휘 세션이 기다리고 있지 않아도 연주 세션이 끝나거나 입력이 필요해지면 앱이 지휘 세션 입력창에 소식을 넣어 알린다
- **닫기**: 연주 세션이 남아 있으면 지휘를 끌 수 없다. 지휘 세션을 닫으면 연주 세션도 함께 닫는다

### 세션 화면의 탭

세션 화면 위에 **터미널 | 셸 | 대화 | Git | 파일** 탭이 있다. 탭과 그 안의 화면은 세션마다 기억한다.

- **셸**: 세션 폴더에서 로그인 셸을 열어 Claude 와 따로 명령을 실행한다. VS Code 터미널처럼 여러 개를 열어 오가고, 세션을 닫으면 함께 끝난다 (⌃` 셸 오가기, ⌃⇧` 새 셸, ⌃Tab 셸 사이 이동)
- **대화**: 열려 있는 세션의 대화를 터미널과 비슷한 모양으로 보여 주되 Markdown 표·링크를 해석한다
  - 보고 있는 동안 새 대화를 따라 읽는다. 위쪽을 읽는 중이면 그 자리에 머문다
  - 표와 답변 전체를 Markdown 원문으로 복사할 수 있다 (답변은 마우스를 올리면 버튼이 나온다)
- **Git** (⇧⌘G): VS Code 워크스페이스처럼 세션을 연 폴더 아래(8단계까지)의 git 저장소를 모두 트리로 보여 주고, 고른 저장소의 변경·브랜치·로그를 연다 (`node_modules`·`build` 같은 폴더는 건너뛴다)
  - 변경: 스테이지됨·변경됨·추적 안 함을 폴더 > 파일 트리로 보여 주고 파일·폴더 단위로 스테이지·취소. 파일을 누르면 diff
  - **코드 블록·줄 단위 스테이지**: diff 의 블록마다 스테이지·스테이지 취소·되돌리기. 블록 안의 줄을 클릭·⌘클릭·⇧클릭·끌기로 골라 그 줄만 적용할 수도 있다 (Sourcetree 처럼)
  - **커밋**: 변경 목록 아래에 메시지를 쓰고 커밋 (⌘↩). 커밋 훅은 사용자 셸 환경으로 돈다
  - **Fetch · Pull · Push**: Pull 은 설정대로·병합·rebase·fast-forward 중 고른다. 원격 브랜치가 없으면 만들어 올리고 추적한다. 병합·rebase 충돌 때는 계속·취소 버튼이 나온다. 강제 push 는 없다
  - 변경 버리기(되돌릴 수 없어 확인을 받는다), 추적 안 하는 파일은 휴지통으로
  - 브랜치: 로컬·원격 목록. 누르면 로그에서 그 커밋으로 이동
  - 로그: 색 선 그래프. 범위는 로컬 / 현재 브랜치 / 전체(기본) 중 선택하고, 현재 브랜치를 맨 왼쪽 열에 고정
- **파일** (⇧⌘E): 세션 폴더를 트리로 보고 파일을 열어 고친다. 파일이 바뀌면 저절로 다시 읽는다
  - 코드는 [Monaco](https://microsoft.github.io/monaco-editor/) 편집기로, 이미지·SVG·PDF 도 표시
  - 고치면 탭에 ● 가 붙고 ⌘S 로 저장한다. 원래 인코딩(UTF-8·BOM·UTF-16·CP949)·줄바꿈·권한을 지킨다
  - 고치는 동안 Claude 가 같은 파일을 바꾸면 알려 주고, 디스크 내용을 불러오거나 내 것을 유지할 수 있다. 저장하지 않은 채 닫거나 앱을 끄면 먼저 묻는다
  - 실험실의 "저장할 때 prettier 적용"을 켜면, 프로젝트에 prettier 설정과 설치(`node_modules`)가 있을 때 그 prettier 로 정리해 저장한다
  - 트리에서 오른쪽 클릭하면 그 항목을 선택하고 메뉴를 띄운다. 파일은 열기·다음으로 열기·Finder 에서 보기, 폴더는 Finder 에서 열기·VS Code 로 열기(설치돼 있을 때), 경로 복사
  - Markdown 은 GitHub 의 README 와 같은 모양으로 그린다 (섞인 HTML·배지·표·체크박스·각주·`> [!NOTE]` 알림 상자, 원문 전환 가능). 상대 경로 링크는 파일 탭에서 열고, 스크립트 같은 위험한 HTML 은 걸러 낸다
  - HTML 도 미리보기로 그린다. 페이지의 스크립트는 꺼 두고, 필요하면 위쪽 버튼으로 켠다
  - Markdown·HTML·PDF 보기에서 ⌘F 로 찾고 ⌘G · ⇧⌘G 로 다음·이전 결과로 간다
  - 바이너리·아주 큰 파일은 Hex 로 표시하며 크기와 관계없이 바로 열린다
  - 열린 파일은 탭으로: 한 번 누르면 미리보기, 두 번 누르면 고정. ⌘W · 휠 클릭으로 닫고 ⌃Tab 으로 이동
  - **언어 서버**로 정의·참조 이동과 코드 힌트. TypeScript·JavaScript 는 바로, Swift·C 계열은 Xcode 명령줄 도구의 서버로, PHP·Python·Go·Java·Rust·Shell·YAML·Dockerfile 은 설정에서 설치해 쓴다 (앱 전용 폴더에만 설치)
  - 뒤로·앞으로를 마우스 엄지 버튼·스와이프·⌘[ ⌘] 로 이동
- **git 창**: 상태 막대의 브랜치를 누르면 지금 작업 폴더의 저장소를 연다. 세션을 연 폴더 아래 저장소면 Git 탭에서 그 저장소를 고르고, 그 밖이면 Git 탭과 같은 화면을 따로 창으로 띄운다

### 알림과 상태

- **macOS 알림**: 작업 완료·실패, 권한 요청 등 입력이 필요할 때 (보고 있는 세션은 제외). 알림을 누르면 그 세션의 터미널로 이동 (다른 탭을 보고 있었어도 터미널로, 다른 프로필 탭이면 전환, 앱이 꺼져 있었으면 복원 뒤 이동)
  - 연주 세션의 완료·실패는 알리지 않고 지휘 세션의 알림으로 받는다 (입력 필요는 그대로 알린다)
  - 제목: 종류와 세션 이름 (`✅ 작업 완료` · `❌ 작업 실패` · `✋ 입력 필요`)
  - 부제목: 마지막으로 보낸 요청 (`💬`)
  - 본문: Claude 답변 앞부분 (`🤖`), 권한 요청이면 도구 이름 (`🔐`), 답변이 없으면 작업 폴더 (`📁`)
- **Dock 배지**: 입력을 기다리는 세션과, 보지 않는 사이 작업을 마친 세션 수. 마친 세션은 사이드바에 "완료" 로 표시되고 열거나 다시 입력하면 지워진다
- **사용량**: 사이드바에 프로필별 5시간·1주일 사용량과 리셋까지 남은 시간 (설정에서 사용한 양 / 남은 양 선택)
- **상태 막대**: 터미널 아래에 작업 폴더·git 상태·모델·컨텍스트·비용·시간·변경 줄 수·Claude Code 버전, 세션이 올린 아티팩트 메뉴(claude.ai 링크 열기·복사)

### 프로필과 설정

- **프로필**: 계정·설정을 나눠 쓰는 프로필. Default 는 `~/.claude`, 추가 프로필은 `~/.claude-profiles/<폴더>` 를 `CLAUDE_CONFIG_DIR` 로 넘겨 실행
  - 폴더 이름은 프로필 이름에서 만든다. 한글 등은 로마자로 바꾸고 영문 소문자·숫자·`-`·`_` 만 남긴다 (`회사` → `hoesa`, `훈이의 MacBook Pro` → `hun-iui-macbook-pro`)
  - 사이드바 위 탭으로 전체 / 프로필별 세션 목록 보기
  - 설정과 프로필 관리 팝오버에서 손잡이(≡)를 끌어 순서 변경 (Default 는 맨 앞 고정), 연필 버튼이나 이름 더블클릭으로 이름 변경 (Default 포함, 폴더는 그대로)
  - 추가할 때 기존 프로필 설정을 항목별로 골라 복사 (settings.json, CLAUDE.md 와 그 안에서 참조하는 폴더, skills·agents·commands 등, 플러그인, MCP 서버). 파일 안의 설정 경로는 새 프로필 경로로 치환
  - 만든 뒤 `claude auth login` 으로 바로 로그인 (세션을 열지 않아 폴더 신뢰 확인이 없음), 프로필 메뉴에서 다시 로그인 가능. 삭제했던 프로필 폴더는 "기존 폴더 등록"으로 다시 등록. 삭제하면 기본은 목록에서만 빠지고 설정 폴더는 남음. 삭제 확인 창에서 체크하면 폴더도 휴지통으로 옮김 (Default 는 삭제 불가)
- **화면 모드**: 설정 → 화면에서 시스템 / 라이트 / 다크. Claude 터미널과 셸도 함께 바뀌고, Claude Code 테마(`/theme`)를 auto 로 두면 Claude 화면 색도 따라 바뀐다
- **개발 도구 설치**: Apple 명령줄 도구가 없는 Mac 에서는 Git 화면과 설정에 설치 버튼을 보여 주고, 설치가 끝나면 저절로 다시 읽는다

### 실험실

- **[원격 접속](docs/remote.md)**: 폰·태블릿이나 다른 컴퓨터의 브라우저에서 앱의 세션을 보고 조작한다. 기본은 꺼져 있다
  - 폰에서는 홈 화면에 앱(PWA)으로 설치해 쓰고, 작업 완료·실패·입력 필요를 웹 푸시 알림으로 받는다 (https 주소)
  - 웹에서도 서브에이전트 패널과 지휘·연주 세션 표시를 앱과 같이 보여 준다
- **저장할 때 prettier 적용**: 파일 탭에서 ⌘S 로 저장할 때 프로젝트에 설치된 prettier 로 정리한다. prettier 설정 파일과 `node_modules` 안의 prettier 가 둘 다 있을 때만 동작하고, ⌘Z 한 번이면 정리 전으로 돌아간다. 기본은 꺼져 있다

## 둘러보기

### 입력이 필요한 세션을 바로 확인

권한 요청처럼 내 답을 기다리는 세션은 목록에 주황색 "입력 필요" 와 요청 내용이 뜨고, 다른 앱을 보고 있으면 알림과 Dock 배지로 알려 준다. 작업 중인 세션은 초록색, 보지 않는 사이 끝난 세션은 "완료" 로 표시된다.

<p align="center">
  <img src="docs/images/permission.png" width="820" alt="권한 요청을 기다리는 세션이 목록에 입력 필요로 표시된 화면">
</p>

### 셸 패널

Claude 가 일하는 동안 같은 폴더에서 직접 명령을 돌려 본다. 셸 탭 위의 + 로 여러 개를 열고, ⌃` 로 Claude 터미널과 오간다.

<p align="center">
  <img src="docs/images/shell.png" width="820" alt="셸 탭: 세션 폴더에서 연 zsh 에 git status 와 git log 그래프 출력">
</p>

### 대화 탭

지금 세션의 대화를 처음부터 터미널과 비슷한 모양으로 보여 준다. 터미널에서 읽기 불편한 Markdown 표와 링크가 제대로 보이고, 표와 답변은 Markdown 원문으로 복사할 수 있다. 세션이 올린 아티팩트는 어느 탭에서나 상태 막대의 "아티팩트 N" 메뉴로 연다.

<p align="center">
  <img src="docs/images/conversation.png" width="820" alt="대화 탭: 요청·도구 사용·수정 diff 아래에 표로 그려진 답변, 상태 막대에 아티팩트 메뉴">
</p>

### 파일 탭

Claude 가 고친 파일을 터미널 밖에서 바로 열어 본다. 코드는 문법 색과 함께, 언어 서버를 쓰면 함수 정의로 이동하거나 타입 힌트를 볼 수 있다.

<p align="center">
  <img src="docs/images/files.png" width="820" alt="파일 탭: 왼쪽에 세션 폴더 트리, 오른쪽에 TypeScript 파일이 열린 코드 보기">
</p>

### Git 탭

세션을 연 폴더 아래의 저장소가 트리로 보인다. 저장소마다 브랜치와 커밋하지 않은 변경 수가 붙고, 고르면 오른쪽에 그 저장소의 변경·브랜치·로그가 열린다. 변경 화면에서 블록·줄 단위로 스테이지하고 커밋한 뒤 Push 까지 한다.

<p align="center">
  <img src="docs/images/git-tab.png" width="820" alt="Git 탭: 왼쪽에 폴더 아래 저장소 트리, 오른쪽에 고른 저장소의 변경 파일과 diff">
</p>

### git 창

세션을 연 폴더 밖의 저장소는 상태 막대의 브랜치 이름을 눌러 따로 git 창으로 연다. Git 탭과 같은 화면이다.

<table>
  <tr>
    <td width="50%"><img src="docs/images/git-changes.png" alt="git 창 변경 탭: 스테이지된 파일과 변경된 파일 트리, 오른쪽에 diff, 아래에 커밋 입력 칸"></td>
    <td width="50%"><img src="docs/images/git-log.png" alt="git 창 로그 탭: 브랜치와 병합이 색 선 그래프로 보이는 커밋 목록"></td>
  </tr>
  <tr>
    <td align="center"><sub>변경: 파일 트리, 블록·줄 단위 스테이지, 커밋, Fetch · Pull · Push</sub></td>
    <td align="center"><sub>로그: 색 선 그래프, 로컬 / 현재 브랜치 / 전체 범위</sub></td>
  </tr>
</table>

### 지난 대화 다시 열기

사이드바의 "최근 세션"·"전체 세션"을 누르면 열려 있지 않은 지난 대화를 보여 준다. 고르면 대화 내용을 미리 보고, "이어서 열기"로 그 대화를 이어서 연다. 목록 위 검색창에서 대화 내용으로 찾고, ✨ 를 켜면 문장으로 물어 Claude 가 고르게 할 수도 있다.

<p align="center">
  <img src="docs/images/history.png" width="820" alt="전체 세션 화면: 왼쪽에 대화 내용으로 검색한 지난 대화 목록, 오른쪽에 터미널처럼 보이는 대화 내용과 이어서 열기 버튼">
</p>

### 프로필

계정·설정을 나눠 쓰는 프로필을 만들고, 로그인 상태를 한눈에 본다. 끌어서 순서를 바꾸고 연필 버튼으로 이름을 바꿀 수 있다.

<p align="center">
  <img src="docs/images/settings.png" width="460" alt="설정 창의 프로필 목록: 프로필별 설정 폴더와 로그인 상태">
</p>

## 설치

[Releases](https://github.com/devhun/claude-hub/releases/latest) 에서 둘 중 하나를 받는다.

- `ClaudeHub-<버전>-macos-universal.dmg` : 열어서 `Claude Hub` 를 옆의 `Applications` 폴더로 끌어다 놓는다
- `ClaudeHub-<버전>-macos-universal.zip` : 풀고 `Claude Hub.app` 을 `/Applications` 로 옮긴다

ad-hoc 서명이라 처음 열 때 Gatekeeper 가 막으면 아래 명령으로 격리 속성을 지운다.

```bash
xattr -dr com.apple.quarantine "/Applications/Claude Hub.app"
```

직접 빌드하려면 Xcode Command Line Tools(Swift 5.9 이상)가 필요하다.

```bash
./build.sh --install   # 빌드 → /Applications/Claude Hub.app 설치 → 실행 (버전 0.0.0-dev)
./build.sh --install --rebuild   # build/ 의 앱이 최신이어도 다시 빌드
```

`--install` 은 `build/Claude Hub.app` 이 소스·리소스·빌드 설정보다 새로우면 빌드를 건너뛰고 설치만 한다. 서명이 깨졌거나 `VERSION`·`UNIVERSAL` 을 지정하면 항상 빌드한다.

처음 실행하면 알림 권한을 묻는다. Claude Code(`claude`)가 없으면 공식 설치 명령(`curl -fsSL https://claude.ai/install.sh | bash`)으로 설치할지 묻고, 거절하면 앱을 종료한다.

## 업데이트

시작 15초 후와 이후 1시간마다 새 릴리즈를 확인한다. **설치는 자동으로 하지 않는다.** 앱을 다시 시작하면 실행 중인 claude 가 꺼지므로, 작업 도중에 저절로 재시작되지 않게 하기 위해서다.

- 사이드바 맨 아래에 앱 버전을 늘 보여 주고, 누르면 바로 확인한다. 새 버전이 있으면 한 번 알림을 띄우고 그 자리에 현재 버전과 함께 새 버전 안내를 보여 준다. 눌러야 설치한다
- 설치 전에 실행 중·작업 중인 세션을 알려 주고 확인을 받는다. 설치 후 다시 시작하면 세션은 `--resume` 으로 이어서 열린다
- 메뉴 `Claude Hub → 업데이트 확인…` 또는 설정에서 바로 확인할 수 있다. 자동 확인은 설정에서 끌 수 있다
- `api.github.com` 대신 `https://github.com/devhun/claude-hub/releases/latest` 의 리다이렉트에서 최신 태그를 읽어 API 호출 한도에 걸리지 않는다
- zip 은 릴리즈의 `checksums.txt`(SHA-256)로 검증한 뒤 교체한다
- 직접 빌드한 앱(`0.0.0-dev`)은 자동 확인하지 않는다. 수동 확인하면 최신 릴리즈로 바꿀 수 있다

## 단축키

| 단축키 | 동작 |
| --- | --- |
| ⌘T | 새 세션 (폴더 선택) |
| ⇧⌘W | 세션 닫기 |
| ⇧⌘R | 종료된 세션 다시 열기 |
| ⇧⌘[ · ⇧⌘] | 이전 · 다음 세션 |
| ⌘1 ~ ⌘9 | N 번째 세션 (연주 세션은 빼고 센다) |
| ⌃` | 터미널 · 셸 탭 전환 |
| ⌃⇧` | 새 셸 |
| ⇧⌘G | 터미널 · Git 탭 전환 |
| ⇧⌘E | 터미널 · 파일 탭 전환 |
| ⌃Tab · ⌃⇧Tab | 셸 · 열린 파일 탭 사이 이동 |
| ⌘[ · ⌘] | 파일 탭 뒤로 · 앞으로 |
| ⌘W | 열린 파일 탭 닫기 (파일 탭에서) |
| ⌘↩ | Git 커밋 |
| ⌘R | Git 화면 다시 읽기 |
| ⌘, | 설정 |

## 동작 방식

### 세션 ID

새 세션은 앱이 UUID 를 정해 `claude --session-id <uuid>` 로 실행한다. `/clear` 로 세션 ID 가 바뀌면 훅으로 받아 탭이 새 ID 를 따라간다. 복원할 때 대화 기록(`~/.claude/projects/*/<id>.jsonl`)이 있으면 `--resume`, 없으면(대화 전에 끈 세션) 같은 ID 로 새로 시작한다.

### 훅 자동 등록

앱이 켜질 때 `~/.claude/settings.json` 에 앱의 훅을 등록한다. 따로 설치 명령은 없다.

- 등록 이벤트: `SessionStart` `SessionEnd` `UserPromptSubmit` `PostToolUse` `PermissionRequest` `Notification` `Stop` `StopFailure`
- 다른 훅과 설정은 건드리지 않고, 키 순서·들여쓰기를 그대로 둔다 (JavaScriptCore 로 처리)
- 처음 바꿀 때 `settings.json.claude-hub.bak` 로 한 번 백업한다
- 앱 위치가 바뀌면 다음 실행 때 경로를 맞춘다
- 제거: 설정(⌘,) → **훅 제거하고 종료**

사용량·상태 막대 정보는 상태줄(`statusLine`)에서 받는다. 앱이 기존 상태줄 명령을 감싸 정보를 받은 뒤 원래 명령을 그대로 실행하므로 쓰던 상태줄은 그대로 보인다. 앱이 없으면 원래 명령만 실행하고, 훅을 제거하면 원래 설정으로 되돌린다. 사용량은 사용량 API 도 10분 간격으로 함께 조회한다.

훅은 앱 실행 파일을 `--claude-hub-hook` 인자로 실행한다. 이때는 창 없이 이벤트를 등록부에 기록하고 실행 중인 앱에 알린 뒤 바로 끝난다 (약 70ms). 앱 밖(다른 터미널)에서 연 세션도 기록되지만, 화면에는 앱 안의 세션만 보인다.

### 지휘 세션의 도구

지휘 세션은 `--mcp-config` 로 앱의 MCP 서버(`ClaudeHub --claude-hub-mcp`)를 붙여 실행한다. MCP 서버는 도구 호출을 앱 데이터 폴더의 소켓(`orchestra.sock`)으로 넘기고, 앱은 지휘 세션마다 발급한 토큰으로 호출한 세션을 확인한다.

| 도구 | 하는 일 |
| --- | --- |
| `list_sessions` | 열린 세션과 상태, 이 세션이 연 연주 세션인지 |
| `spawn_session` | 연주 세션 열기 (폴더·첫 지시·이름·프로필) |
| `send_task` | 지시 보내기. 작업 중이면 끝난 뒤 들어간다 |
| `wait` | 연주 세션이 끝나거나 입력이 필요해지거나 종료될 때까지 기다리기 |
| `get_status` · `get_reply` | 상태와 묻는 내용, 마지막 답변 전체 |
| `trust_folder` · `answer_prompt` | 폴더 신뢰 확인·권한 요청에 사용자가 고른 대로 답하기 (쓸 때마다 승인) |
| `close_session` | 연주 세션 닫기 |

지시와 소식은 앱이 연주 세션·지휘 세션의 터미널 입력창에 넣는다. 그래서 Claude Code 의 대화 기록에는 사람이 입력한 것처럼 남는다.

### 데이터

| 경로 | 내용 |
| --- | --- |
| `~/Library/Application Support/Claude Hub/workspace.json` | 탭 목록(세션 ID, 작업 폴더, 복원 여부, 지휘 세션·연주 세션 관계), 최근 폴더 |
| `~/Library/Application Support/Claude Hub/registry.json` | 훅 이벤트로 쌓는 세션 상태. 닫힌 세션은 30일 뒤 정리 |
| `~/Library/Application Support/Claude Hub/language-servers/` | 설정에서 설치한 언어 서버와 그 서버용 Node.js (앱 전용) |
| `~/Library/Application Support/Claude Hub/remote.json` | 원격 접속에 등록한 기기(열쇠는 해시로만), 접속 방법, 기기별 알림 구독 |
| `~/Library/Application Support/Claude Hub/push-key` | 웹 푸시를 보낼 때 서명하는 VAPID 키 (0600) |
| `~/Library/Application Support/Claude Hub/orchestra.sock` | 지휘 세션의 MCP 서버가 앱에 도구 호출을 넘기는 소켓 |
| `~/.claude/sessions/<pid>.json` | Claude Code 가 실행 중인 세션마다 남기는 파일 (읽기만 함). 세션 이름·Remote Control 여부 |

### 세션 상태

| 상태 | 판단 기준 |
| --- | --- |
| 작업 중 | `UserPromptSubmit` · `PostToolUse` |
| 입력 필요 | `PermissionRequest` · `Notification`(`idle_prompt` 제외) |
| 대기 | `Stop` · `StopFailure` · `SessionStart` |
| 종료됨 | claude 프로세스가 끝남. 다음 실행 때 복원하지 않음 |

## 개발

```bash
swift build              # 디버그 빌드
./build.sh               # build/Claude Hub.app 만 생성
UNIVERSAL=1 VERSION=1.2.3 ./build.sh   # 릴리즈와 같은 유니버설 빌드
./Scripts/make-icon.sh   # 아이콘 다시 만들기 (Scripts/make-icon.swift → Resources/AppIcon.icns)
./Scripts/make-dmg.sh "build/Claude Hub.app" build/ClaudeHub.dmg   # 배경·아이콘 배치를 넣은 DMG 만들기 (Finder 사용)
./Scripts/demo/screenshots.sh   # README 스크린샷 다시 찍기 → docs/images
./Scripts/hang-report.sh   # 앱이 멈췄을 때 끄기 전에 실행: 무엇을 기다리는지 바탕화면에 기록
```

README 스크린샷은 시연 인스턴스에서 찍는다. `Scripts/demo/setup.sh` 가 임시 홈에 데모 프로젝트·프로필·세션을 만들고, claude 대신 예시 대화를 그리는 `Scripts/demo/fake-claude.py` 로 앱을 띄운다. 실제 계정·대화·경로는 쓰지 않는다. 셸 패널은 시연 폴더의 zsh 설정(`ZDOTDIR`)만 읽어 실제 셸 설정·기록을 쓰지 않는다. 원격 접속 화면은 가짜 tailscale(`Scripts/demo/fake-tailscale.sh`)과 화면 없는 Chrome 으로 찍으므로 Chrome 과 Node 22 이상이 필요하다.

DMG 배경(`Resources/dmg-background.tiff`)은 앱 안 `Contents/Resources` 에 넣어 서명한다. 다시 그리려면:

```bash
swift Scripts/dmg-background.swift /tmp/bg
tiffutil -cathidpicheck /tmp/bg/bg.png /tmp/bg/bg@2x.png -out Resources/dmg-background.tiff
```

테스트할 때 실제 파일 대신 쓸 경로:

| 환경변수 | 기본값 |
| --- | --- |
| `CLAUDE_HUB_SETTINGS` | `~/.claude/settings.json` |
| `CLAUDE_HUB_SESSIONS_DIR` | `~/.claude/sessions` |
| `CLAUDE_HUB_HOME` | `~/Library/Application Support/Claude Hub` |
| `CLAUDE_HUB_REMOTE_PORT` | `8799` (원격 접속 서버 포트) |

`.app` 번들이 아닌 곳에서 실행하면(`swift run` 등) 훅을 등록하지 않는다.

## 릴리즈

`v*` 태그를 푸시하면 GitHub Actions(macOS 러너)가 유니버설로 빌드해 Release 에 zip·dmg 와 `checksums.txt` 를 올린다. 앱의 업데이트 확인은 zip 을 쓴다. 릴리즈 노트는 `.github/release-notes/<태그>.md` 를 쓰고, 파일이 없으면 `Scripts/release-notes.sh` 가 이전 태그부터의 `feat`·`fix`·`perf`·`refactor` 커밋 제목으로 만든다.
앱 버전은 태그에서 가져온다 (`v1.2.0` → `1.2.0`).

```bash
git tag -a v1.2.0 -m "v1.2.0"
git push origin v1.2.0
```

## 라이선스

MIT

앱에 함께 넣은 오픈소스: [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm), [Monaco Editor](https://github.com/microsoft/monaco-editor), [markdown-it](https://github.com/markdown-it/markdown-it), [DOMPurify](https://github.com/cure53/DOMPurify), [github-markdown-css](https://github.com/sindresorhus/github-markdown-css), [highlight.js](https://github.com/highlightjs/highlight.js). 각 라이선스는 앱 안의 `Resources/editor/monaco`, `Resources/markdown/lib/licenses` 에 있다.
