import Foundation

// 같은 실행 파일이 두 역할을 한다
// - `ClaudeHub --claude-hub-hook` : Claude Code 훅 진입점 (창 없이 기록만 하고 종료)
// - 그 외                         : 메뉴바 앱
if CommandLine.arguments.contains(Const.hookFlag) {
    HookEntry.run()
}
ClaudeHubApp.main()
