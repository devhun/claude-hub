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

터미널에 Claude Code 를 여러 개 띄워 두고 쓰다 보면, 터미널 앱을 껐다 켜거나 재부팅하면 세션이 모두 사라진다. Claude Hub 는 세션을 앱 안의 터미널에서 실행하고, 앱을 다시 켜면 열려 있던 세션을 `claude --resume <session-id>` 로 다시 연다.

- **세션 목록**: 왼쪽에 세션 목록과 상태(작업 중 / 입력 필요 / 종료됨), Remote Control 연결 여부. 끌어서 순서를 바꾸면 저장된다 (전체 보기 트리에서는 같은 프로필 안에서만)
- **내장 터미널**: 진짜 `claude` CLI 를 실행하므로 슬래시 명령, 권한 요청 등 CLI 기능이 그대로 동작 ([SwiftTerm](https://github.com/migueldeicaza/SwiftTerm))
- **종료 후 복원**: 앱을 끄면 열린 세션 목록을 저장하고 세션을 끈다. 다시 켜면 그 세션들을 이어서 연다
  - `/exit` · Ctrl-D 로 직접 종료한 세션과 탭을 닫은 세션은 다시 열지 않음
  - 재부팅 때도 같은 흐름 (로그인 시 실행을 켜 두면 부팅 후 자동으로 열림)
  - 새 세션을 Remote Control 을 켠 채로 시작하는 옵션 (툴바의 안테나 버튼 또는 설정)
  - Remote Control(`/rc`)이 켜져 있던 세션은 `--remote-control` 을 붙여 다시 열어 원격 연결도 이어짐
- **macOS 알림**: 작업 완료·실패, 권한 요청 등 입력이 필요할 때 (보고 있는 세션은 제외). 알림을 누르면 그 세션의 터미널로 이동 (대화·Git 탭을 보고 있었어도 터미널로, 다른 프로필 탭이면 전환, 앱이 꺼져 있었으면 복원 뒤 이동)
  - 제목: 종류와 세션 이름 (`✅ 작업 완료` · `❌ 작업 실패` · `✋ 입력 필요`)
  - 부제목: 마지막으로 보낸 요청 (`💬`)
  - 본문: Claude 답변 앞부분 (`🤖`), 권한 요청이면 도구 이름 (`🔐`), 답변이 없으면 작업 폴더 (`📁`)
- **Dock 배지**: 입력을 기다리는 세션과, 보지 않는 사이 작업을 마친 세션 수. 마친 세션은 사이드바에 "완료" 로 표시되고 열거나 다시 입력하면 지워진다
- **사용량**: 사이드바에 프로필별 5시간·1주일 사용량과 리셋까지 남은 시간 (설정에서 사용한 양 / 남은 양 선택)
- **상태 막대**: 터미널 아래에 작업 폴더·git 상태·모델·컨텍스트·비용·시간·변경 줄 수·Claude Code 버전, 세션이 올린 아티팩트 메뉴(claude.ai 링크 열기·복사)
- **대화 탭**: 세션 화면 위 터미널 | 대화 | Git 탭. 열려 있는 세션의 대화를 터미널과 비슷한 모양으로 보여 주되 Markdown 표·링크를 해석한다
  - 보고 있는 동안 새 대화를 따라 읽는다. 위쪽을 읽는 중이면 그 자리에 머문다
  - 표와 답변 전체를 Markdown 원문으로 복사할 수 있다 (답변은 마우스를 올리면 버튼이 나온다)
- **Git 탭**: 세션 화면 위의 Git 탭 (⇧⌘G). VS Code 워크스페이스처럼 세션을 연 폴더 아래(8단계까지)의 git 저장소를 모두 트리로 보여 주고, 고른 저장소의 변경·브랜치·로그를 연다
  - 목록과 화면은 세션마다 기억해 탭을 오가면 바로 보이고, 들어올 때마다 뒤에서 다시 읽는다
  - `node_modules`·`build` 같은 폴더는 건너뛴다
- **git 창**: 상태 막대의 브랜치를 누르면 지금 작업 폴더의 저장소를 연다. 세션을 연 폴더 아래 저장소면 Git 탭에서 그 저장소를 고르고, 그 밖이면 따로 git 창을 띄운다
  - 변경: 스테이지됨·변경됨·추적 안 함을 폴더 > 파일 트리로 보여 주고, 파일·폴더 단위로 스테이지·취소. 파일을 누르면 diff
  - 브랜치: 로컬·원격 목록. 누르면 로그에서 그 커밋으로 이동
  - 로그: 색 선 그래프. 범위는 로컬 / 현재 브랜치 / 전체(기본) 중 선택하고, 현재 브랜치를 맨 왼쪽 열에 고정
  - 커밋·푸시 등 스테이지 외의 작업은 하지 않는다
- **종료 확인**: 작업 중이거나 입력을 기다리는 세션이 있으면 끄기 전에 끝나면 종료 / 지금 종료 / 취소를 묻는다. 재시동·로그아웃 때도 같다
- **다른 터미널 세션 가져오기**: iTerm 등에서 실행 중인 세션을 목록에 보여 주고, 가져오면 그 터미널의 Claude 를 종료한 뒤 같은 대화를 앱에서 이어서 연다
- **프로필**: 계정·설정을 나눠 쓰는 프로필. Default 는 `~/.claude`, 추가 프로필은 `~/.claude-profiles/<폴더>` 를 `CLAUDE_CONFIG_DIR` 로 넘겨 실행
  - 폴더 이름은 프로필 이름에서 만든다. 한글 등은 로마자로 바꾸고 영문 소문자·숫자·`-`·`_` 만 남긴다 (`회사` → `hoesa`, `훈이의 MacBook Pro` → `hun-iui-macbook-pro`)
  - 사이드바 위 탭으로 전체 / 프로필별 세션 목록 보기
  - 설정과 프로필 관리 팝오버에서 손잡이(≡)를 끌어 순서 변경 (Default 는 맨 앞 고정), 연필 버튼이나 이름 더블클릭으로 이름 변경 (Default 포함, 폴더는 그대로)
  - 추가할 때 기존 프로필 설정을 항목별로 골라 복사 (settings.json, CLAUDE.md 와 그 안에서 참조하는 폴더, skills·agents·commands 등, 플러그인, MCP 서버). 파일 안의 설정 경로는 새 프로필 경로로 치환
  - 만든 뒤 `claude auth login` 으로 바로 로그인 (세션을 열지 않아 폴더 신뢰 확인이 없음), 프로필 메뉴에서 다시 로그인 가능. 삭제했던 프로필 폴더는 "기존 폴더 등록"으로 다시 등록. 삭제하면 기본은 목록에서만 빠지고 설정 폴더는 남음. 삭제 확인 창에서 체크하면 폴더도 휴지통으로 옮김 (Default 는 삭제 불가)
- **최근 세션 / 전체 세션**: 사이드바의 두 줄을 누르면 지난 대화 목록과 대화 내용을 보여 주고, 아래 막대의 "이어서 열기"로 `--resume` 해서 연다 (재부팅으로 사라진 터미널 세션 복구용)
  - 최근 세션은 최근 7일, 전체 세션은 이 Mac 의 모든 기록을 폴더 트리로 묶어 보여 준다(경로순·최근순). 앱이나 다른 터미널에서 열려 있는 세션은 뺀다. 두 줄은 늘 보이고, 처음 기록을 읽는 동안은 개수 자리에 스피너가 돈다
  - 대화 내용은 Claude Code 터미널처럼 요청·답변·도구 사용과 결과(수정 diff, 명령 출력 앞부분)를 보여 주고, 답변의 Markdown(표·목록·코드·링크)을 해석한다. 생각·하위 에이전트 대화는 빼고, 대화를 압축한 지점의 요약은 접어 둔다. 기록은 처음부터 끝까지 모두 보여 준다
  - 그 세션이 올린 아티팩트(claude.ai 링크)를 기록 전체에서 찾아 페이지 제목으로 보여 주고, 아래 막대의 "아티팩트 N" 메뉴와 대화 속 도구 줄에서 바로 열 수 있다. 목록에서는 아티팩트가 있는 세션에 문서 아이콘이 붙는다 (목록이 뜬 뒤 뒤에서 찾아 채운다)
- **원격 접속 (실험실)**: 폰·태블릿이나 다른 컴퓨터의 브라우저에서 앱의 세션을 보고 조작한다. 기본은 꺼져 있다 ([사용 방법](#원격-접속-실험실))

## 둘러보기

### 입력이 필요한 세션을 바로 확인

권한 요청처럼 내 답을 기다리는 세션은 목록에 주황색 "입력 필요" 와 요청 내용이 뜨고, 다른 앱을 보고 있으면 알림과 Dock 배지로 알려 준다. 작업 중인 세션은 초록색, 보지 않는 사이 끝난 세션은 "완료" 로 표시된다.

<p align="center">
  <img src="docs/images/permission.png" width="820" alt="권한 요청을 기다리는 세션이 목록에 입력 필요로 표시된 화면">
</p>

### 대화 탭

세션 화면 위의 대화 탭을 누르면 지금 세션의 대화를 처음부터 터미널과 비슷한 모양으로 보여 준다. 터미널에서 읽기 불편한 Markdown 표와 링크가 제대로 보이고, 표와 답변은 Markdown 원문으로 복사할 수 있다. 세션이 올린 아티팩트는 어느 탭에서나 상태 막대의 "아티팩트 N" 메뉴로 연다.

<p align="center">
  <img src="docs/images/conversation.png" width="820" alt="대화 탭: 요청·도구 사용·수정 diff 아래에 표로 그려진 답변, 상태 막대에 아티팩트 메뉴">
</p>

### Git 탭

세션 화면 위의 Git 탭을 누르면 세션을 연 폴더 아래의 저장소가 트리로 보인다. 저장소마다 브랜치와 커밋하지 않은 변경 수가 붙고, 고르면 오른쪽에 그 저장소의 변경·브랜치·로그가 열린다.

<p align="center">
  <img src="docs/images/git-tab.png" width="820" alt="Git 탭: 왼쪽에 폴더 아래 저장소 트리, 오른쪽에 고른 저장소의 변경 파일과 diff">
</p>

### git 창

세션을 연 폴더 밖의 저장소는 상태 막대의 브랜치 이름을 눌러 따로 git 창으로 연다. Git 탭과 같은 화면이다. 변경 파일을 트리로 보고 스테이지하거나, 브랜치 그래프로 이력을 살펴볼 수 있다.

<table>
  <tr>
    <td width="50%"><img src="docs/images/git-changes.png" alt="git 창 변경 탭: 스테이지된 파일과 변경된 파일 트리, 오른쪽에 diff"></td>
    <td width="50%"><img src="docs/images/git-log.png" alt="git 창 로그 탭: 브랜치와 병합이 색 선 그래프로 보이는 커밋 목록"></td>
  </tr>
  <tr>
    <td align="center"><sub>변경: 폴더 > 파일 트리, 파일·폴더 단위 스테이지, diff</sub></td>
    <td align="center"><sub>로그: 색 선 그래프, 로컬 / 현재 브랜치 / 전체 범위</sub></td>
  </tr>
</table>

### 지난 대화 다시 열기

사이드바의 "최근 세션"·"전체 세션"을 누르면 열려 있지 않은 지난 대화를 보여 준다. 전체 세션은 폴더 트리로 묶고, 오른쪽 위에서 경로순·최근순을 고른다. 고르면 대화 내용을 Claude Code 터미널과 비슷한 모양(요청·답변·도구 사용과 결과, 수정 diff, 표)으로 미리 보고, "이어서 열기"로 그 대화를 이어서 연다. 대화를 압축한 지점의 요약은 접어서 따로 보여 준다. 아티팩트를 올린 세션은 목록에 문서 아이콘이 붙는다.

<p align="center">
  <img src="docs/images/history.png" width="820" alt="전체 세션 화면: 왼쪽에 폴더 트리로 묶은 지난 대화 목록, 오른쪽에 터미널처럼 보이는 대화 내용과 이어서 열기 버튼">
</p>

### 프로필

계정·설정을 나눠 쓰는 프로필을 만들고, 로그인 상태를 한눈에 본다. 끌어서 순서를 바꾸고 연필 버튼으로 이름을 바꿀 수 있다.

<p align="center">
  <img src="docs/images/settings.png" width="460" alt="설정 창의 프로필 목록: 프로필별 설정 폴더와 로그인 상태">
</p>

### 원격 접속 (실험실)

밖에서 폰·태블릿이나 다른 컴퓨터의 브라우저로 앱의 세션을 이어서 쓴다. 세션 목록과 상태, 터미널·대화·Git 탭, 최근·전체 세션까지 앱과 비슷한 모양으로 보여 주고, 지난 세션도 이어서 열 수 있다. 실험실 기능이라 바뀌거나 없어질 수 있다.

<p align="center">
  <img src="docs/images/remote-tablet.png" width="640" alt="태블릿 브라우저에서 연 Claude Hub: 왼쪽에 프로필별 세션 목록, 오른쪽에 터미널과 입력 칸">
  <img src="docs/images/remote-phone.png" width="222" alt="폰 브라우저에서 연 세션의 대화 탭">
</p>

> [!WARNING]
> 등록한 기기는 이 Mac 에서 무슨 명령이든 실행할 수 있다. 내 기기만 등록하고, 쓰지 않는 기기는 목록에서 지운다.

**켜기**

1. 설정(⌘,) → 실험실에서 **원격 접속**을 켜고 "설정…" 을 누른다 (그 뒤로는 툴바 버튼으로도 연다)
2. **원격 접속 켜기**를 켜고, 접속하는 방법 하나를 골라 연다
3. **등록하기**를 누른다. 폰·태블릿은 QR 을 찍고, 다른 컴퓨터는 접속 주소를 열어 8자리 코드를 입력한다
4. 기기와 Mac 에 같은 숫자가 보이면 Mac 에서 **허용**을 누른다

<p align="center">
  <img src="docs/images/remote-window.png" width="460" alt="원격 접속 창: 접속 방법 탭과 접속 주소, 기기 등록, 등록한 기기 목록">
</p>

**접속하는 방법** (한 번에 하나만 쓴다. 터널은 앱이 실행하고, 끄거나 앱을 종료하면 같이 닫는다)

| 방법 | 열리는 범위 | 필요한 것 |
| --- | --- | --- |
| Tailscale Serve (추천) | 내 Tailscale 네트워크 안 | Mac 과 접속할 기기에 [Tailscale](https://tailscale.com/download), MagicDNS |
| Tailscale Funnel | 인터넷 | Mac 에 Tailscale, 네트워크 관리자의 Funnel 허용 |
| Cloudflare 도메인 | 인터넷 | Mac 에 [cloudflared](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/downloads/), Cloudflare 에 등록한 도메인 |
| Cloudflare 임시 | 인터넷 | Mac 에 cloudflared. 켤 때마다 주소가 바뀌어 기기를 다시 등록해야 한다 |

인터넷에 열리는 방법은 주소를 아는 누구나 등록 화면까지 올 수 있다. Cloudflare 도메인을 쓰면 [Cloudflare Access](https://developers.cloudflare.com/cloudflare-one/policies/access/) 로 내 계정만 허용해 두는 것을 강력히 추천한다.

**보호 방식**

- 서버는 이 Mac 안(`127.0.0.1`)에서만 받고, 밖에서는 위에서 연 터널로만 들어온다
- 등록 코드는 한 번만 쓸 수 있고 5분 뒤 만료된다. 8자리 코드는 다섯 번 틀리면 막힌다. 코드가 맞아도 Mac 에서 허용해야 등록된다
- 기기 열쇠는 Mac 에 해시로만 저장하고, 등록한 주소에서만 쓸 수 있다. 30일 동안 접속하지 않거나 등록한 지 180일이 지나면 다시 등록한다
- 기기를 목록에서 지우면 접속 중이어도 바로 끊긴다

**쓸 때 알아 둘 점**

- 터미널 크기는 하나라서 웹에서는 글자를 줄여 보여 준다. **여기에 맞추기**를 누르면 그 기기에 맞게 터미널 크기가 바뀌고 Mac 화면도 같이 바뀐다. Mac 에서 입력하면 원래 크기로 돌아온다
- 실행 중인 세션에 추가 요청을 바로 보내려면 `Ctrl+⏎` 버튼을 쓴다
- Mac 이 잠자기에 들어가면 접속할 수 없다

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
| ⌘1 ~ ⌘9 | N 번째 세션 |
| ⇧⌘G | 터미널 · Git 탭 전환 |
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

### 데이터

| 경로 | 내용 |
| --- | --- |
| `~/Library/Application Support/Claude Hub/workspace.json` | 탭 목록(세션 ID, 작업 폴더, 복원 여부), 최근 폴더 |
| `~/Library/Application Support/Claude Hub/registry.json` | 훅 이벤트로 쌓는 세션 상태. 닫힌 세션은 30일 뒤 정리 |
| `~/Library/Application Support/Claude Hub/remote.json` | 원격 접속에 등록한 기기(열쇠는 해시로만)와 접속 방법 |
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
```

README 스크린샷은 시연 인스턴스에서 찍는다. `Scripts/demo/setup.sh` 가 임시 홈에 데모 프로젝트·프로필·세션을 만들고, claude 대신 예시 대화를 그리는 `Scripts/demo/fake-claude.py` 로 앱을 띄운다. 실제 계정·대화·경로는 쓰지 않는다. 원격 접속 화면은 가짜 tailscale(`Scripts/demo/fake-tailscale.sh`)과 화면 없는 Chrome 으로 찍으므로 Chrome 과 Node 22 이상이 필요하다.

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
git tag v1.2.0
git push origin v1.2.0
```

## 라이선스

MIT
