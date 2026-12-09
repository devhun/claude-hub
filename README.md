# Claude Hub

Claude Code 세션 여러 개를 한 창에서 관리하는 macOS 앱.

> 개인이 만든 비공식 도구이며 Anthropic 과 관련이 없다.

터미널에 Claude Code 를 여러 개 띄워 두고 쓰다 보면, 터미널 앱을 껐다 켜거나 재부팅하면 세션이 모두 사라진다. Claude Hub 는 세션을 앱 안의 터미널에서 실행하고, 앱을 다시 켜면 열려 있던 세션을 `claude --resume <session-id>` 로 다시 연다.

- **세션 목록**: 왼쪽에 세션 목록과 상태(작업 중 / 입력 필요 / 종료됨), Remote Control 연결 여부
- **내장 터미널**: 진짜 `claude` CLI 를 실행하므로 슬래시 명령, 권한 요청 등 CLI 기능이 그대로 동작 ([SwiftTerm](https://github.com/migueldeicaza/SwiftTerm))
- **종료 후 복원**: 앱을 끄면 열린 세션 목록을 저장하고 세션을 끈다. 다시 켜면 그 세션들을 이어서 연다
  - `/exit` · Ctrl-D 로 직접 종료한 세션과 탭을 닫은 세션은 다시 열지 않음
  - 재부팅 때도 같은 흐름 (로그인 시 실행을 켜 두면 부팅 후 자동으로 열림)
  - Remote Control(`/rc`)이 켜져 있던 세션은 `--remote-control` 을 붙여 다시 열어 원격 연결도 이어짐
- **macOS 알림**: 작업 완료·실패, 권한 요청 등 입력이 필요할 때 (보고 있는 세션은 제외). 알림을 누르면 그 세션으로 이동
- **Dock 배지**: 입력을 기다리는 세션 수
- **다른 터미널 세션 가져오기**: iTerm 등에서 실행 중인 세션을 목록에 보여 주고, 가져오면 그 터미널의 Claude 를 종료한 뒤 같은 대화를 앱에서 이어서 연다
- **최근 세션**: 최근 7일 대화 기록 중 열려 있지 않은 것을 보여 주고, 눌러서 이어서 열 수 있다 (재부팅으로 사라진 터미널 세션 복구용)

## 설치

```bash
./build.sh --install   # 빌드 → /Applications/Claude Hub.app 설치 → 실행
```

Xcode Command Line Tools(Swift 5.9 이상)가 필요하다. 처음 실행하면 알림 권한을 묻는다.

## 단축키

| 단축키 | 동작 |
| --- | --- |
| ⌘T | 새 세션 (폴더 선택) |
| ⇧⌘W | 세션 닫기 |
| ⇧⌘R | 종료된 세션 다시 열기 |
| ⇧⌘[ · ⇧⌘] | 이전 · 다음 세션 |
| ⌘1 ~ ⌘9 | N 번째 세션 |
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

훅은 앱 실행 파일을 `--claude-hub-hook` 인자로 실행한다. 이때는 창 없이 이벤트를 등록부에 기록하고 실행 중인 앱에 알린 뒤 바로 끝난다 (약 70ms). 앱 밖(다른 터미널)에서 연 세션도 기록되지만, 화면에는 앱 안의 세션만 보인다.

### 데이터

| 경로 | 내용 |
| --- | --- |
| `~/Library/Application Support/Claude Hub/workspace.json` | 탭 목록(세션 ID, 작업 폴더, 복원 여부), 최근 폴더 |
| `~/Library/Application Support/Claude Hub/registry.json` | 훅 이벤트로 쌓는 세션 상태. 닫힌 세션은 30일 뒤 정리 |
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
./Scripts/make-icon.sh   # 아이콘 다시 만들기 (Scripts/make-icon.swift → Resources/AppIcon.icns)
```

테스트할 때 실제 파일 대신 쓸 경로:

| 환경변수 | 기본값 |
| --- | --- |
| `CLAUDE_HUB_SETTINGS` | `~/.claude/settings.json` |
| `CLAUDE_HUB_SESSIONS_DIR` | `~/.claude/sessions` |
| `CLAUDE_HUB_HOME` | `~/Library/Application Support/Claude Hub` |

`.app` 번들이 아닌 곳에서 실행하면(`swift run` 등) 훅을 등록하지 않는다.

## 라이선스

MIT
