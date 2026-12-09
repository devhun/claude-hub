import Foundation

/// 경로 모음. 테스트할 때는 환경변수로 실제 파일 대신 다른 경로를 쓸 수 있다.
enum Paths {
    private static let env = ProcessInfo.processInfo.environment
    private static let home = FileManager.default.homeDirectoryForCurrentUser

    /// Claude Code 사용자 설정 (훅 등록 대상)
    static var claudeSettings: URL {
        if let p = env["CLAUDE_HUB_SETTINGS"] { return URL(fileURLWithPath: p) }
        return home.appendingPathComponent(".claude/settings.json")
    }

    /// Claude Code 가 실행 중인 세션마다 남기는 메타 파일 폴더 (세션이 끝나면 지워짐)
    static var claudeSessionsDir: URL {
        if let p = env["CLAUDE_HUB_SESSIONS_DIR"] { return URL(fileURLWithPath: p) }
        return home.appendingPathComponent(".claude/sessions")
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

    /// Claude Code 대화 기록 폴더 (~/.claude/projects/<인코딩된 cwd>/<sessionId>.jsonl)
    static var claudeProjectsDir: URL {
        home.appendingPathComponent(".claude/projects")
    }
}

enum Const {
    /// 훅 명령 식별자. settings.json 에서 이 문자열이 들어간 훅만 앱 소유로 본다
    static let hookFlag = "--claude-hub-hook"
    /// 훅 프로세스 → 앱 이벤트 전달용 분산 알림 이름
    static let eventNotification = Notification.Name("kr.huns.claudehub.event")
    /// 앱이 등록하는 훅 이벤트
    static let hookEvents = [
        "SessionStart", "SessionEnd", "UserPromptSubmit", "PostToolUse",
        "PermissionRequest", "Notification", "Stop", "StopFailure",
    ]
}
