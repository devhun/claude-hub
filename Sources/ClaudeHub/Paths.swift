import Foundation

/// 경로 모음. 테스트할 때는 환경변수로 실제 파일 대신 다른 경로를 쓸 수 있다.
enum Paths {
    private static let env = ProcessInfo.processInfo.environment
    private static let home = FileManager.default.homeDirectoryForCurrentUser

    /// 테스트용: CLAUDE_HUB_SIMULATE_NO_CLAUDE=<임시 홈> 이면 claude 가 없는 새 맥처럼 동작한다.
    /// claude 설치·~/.claude 아래 모든 경로·앱에서 여는 세션의 HOME 이 그 임시 홈을 쓴다
    static let simulatedHome = env["CLAUDE_HUB_SIMULATE_NO_CLAUDE"]

    /// 시험 인스턴스 (앱 데이터나 홈을 임시 폴더로 바꿔 실행). 시스템 전역에 흔적을 남기는 일은 하지 않는다
    static var isTest: Bool { env["CLAUDE_HUB_HOME"] != nil || simulatedHome != nil }

    /// 시험 모드에서 macOS 알림을 띄우지 않음 (CLAUDE_HUB_QUIET=1, 시연 스크립트용)
    static var quietNotifications: Bool { isTest && env["CLAUDE_HUB_QUIET"] == "1" }

    /// 사용자 홈 (시험 모드면 임시 홈)
    static var userHome: URL {
        if let sim = simulatedHome { return URL(fileURLWithPath: sim) }
        return home
    }

    /// Default 프로필의 Claude Code 데이터 폴더 (~/.claude)
    static var defaultClaudeDir: URL { userHome.appendingPathComponent(".claude") }
    private static var claudeDir: URL { defaultClaudeDir }

    /// Claude Code 사용자 설정 (훅 등록 대상)
    static var claudeSettings: URL {
        if let p = env["CLAUDE_HUB_SETTINGS"] { return URL(fileURLWithPath: p) }
        return claudeDir.appendingPathComponent("settings.json")
    }

    /// Claude Code 가 실행 중인 세션마다 남기는 메타 파일 폴더 (세션이 끝나면 지워짐)
    static var claudeSessionsDir: URL {
        if let p = env["CLAUDE_HUB_SESSIONS_DIR"] { return URL(fileURLWithPath: p) }
        return claudeDir.appendingPathComponent("sessions")
    }

    /// 앱 데이터 폴더 (세션 등록부)
    static var supportDir: URL {
        if let p = env["CLAUDE_HUB_HOME"] { return URL(fileURLWithPath: p) }
        return home.appendingPathComponent("Library/Application Support/Claude Hub")
    }

    static var registry: URL { supportDir.appendingPathComponent("registry.json") }
    static var lock: URL { supportDir.appendingPathComponent("registry.lock") }
    /// 앱의 탭 목록 (다음 실행 때 복원할 세션)
    static var workspace: URL { supportDir.appendingPathComponent("workspace.json") }

}

enum Const {
    /// 훅 명령 식별자. settings.json 에서 이 문자열이 들어간 훅만 앱 소유로 본다
    static let hookFlag = "--claude-hub-hook"
    /// 상태줄 중계 명령 식별자. settings.json 의 statusLine 명령에 이 문자열이 있으면 앱이 감싼 것
    static let statusLineFlag = "--claude-hub-statusline"
    /// 상태줄 중계 → 앱 사용량 갱신 알림
    static let usageNotification = Notification.Name("kr.huns.claudehub.usage")
    /// 상태줄 중계 → 앱 세션 상태(모델·컨텍스트 등) 갱신 알림. userInfo["sessionId"]
    static let statusNotification = Notification.Name("kr.huns.claudehub.status")
    /// 훅 프로세스 → 앱 이벤트 전달용 분산 알림 이름
    static let eventNotification = Notification.Name("kr.huns.claudehub.event")
    /// 앱이 등록하는 훅 이벤트
    static let hookEvents = [
        "SessionStart", "SessionEnd", "UserPromptSubmit", "PostToolUse",
        "PermissionRequest", "Notification", "Stop", "StopFailure",
    ]
}
