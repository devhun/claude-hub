import Foundation

// 같은 실행 파일이 두 역할을 한다
// - `ClaudeHub --claude-hub-hook` : Claude Code 훅 진입점 (창 없이 기록만 하고 종료)
// - `ClaudeHub --claude-hub-statusline <원래 statusLine>` : 사용량을 받아 두고 원래 상태줄 명령을 대신 실행
// - 그 외                         : 메뉴바 앱
if CommandLine.arguments.contains(Const.hookFlag) {
    HookEntry.run()
}
// - `ClaudeHub --claude-hub-mcp` : 지휘 세션용 MCP 서버 (stdio, 도구 호출은 앱 소켓으로 넘김)
if CommandLine.arguments.contains(OrchestraMCP.flag) {
    OrchestraMCP.run()
}
if CommandLine.arguments.count >= 2, CommandLine.arguments[1] == Const.statusLineFlag {
    StatusLineEntry.run()
}
ClaudeHubApp.main()
