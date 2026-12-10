import Foundation

/// Finder 에서 실행한 GUI 앱은 셸 설정(PATH, LANG 등)을 물려받지 못한다.
/// 사용자의 로그인 셸을 한 번 실행해 PATH 와 claude 경로를 알아낸다
enum ClaudeEnv {
    struct Resolved {
        var claudePath: String
        var environment: [String: String]
        /// claude 실행 파일을 찾았는지
        var installed: Bool { claudePath.hasPrefix("/") }
    }

    /// 공식 설치 명령 (https://docs.claude.com/en/docs/claude-code/setup)
    static let installCommand = "curl -fsSL https://claude.ai/install.sh | bash"


    static func resolve() -> Resolved {
        var env = ProcessInfo.processInfo.environment
        let shell = env["SHELL"] ?? "/bin/zsh"
        let home = FileManager.default.homeDirectoryForCurrentUser.path

        let out = run(shell, ["-l", "-i", "-c",
            "echo __CH_PATH__=$PATH; echo __CH_LANG__=$LANG; echo __CH_CLAUDE__=$(command -v claude)"])
        func value(_ key: String) -> String? {
            out.split(separator: "\n").first { $0.hasPrefix(key) }
                .map { String($0.dropFirst(key.count)) }
                .flatMap { $0.isEmpty ? nil : $0 }
        }

        if let path = value("__CH_PATH__=") { env["PATH"] = path }
        env["LANG"] = value("__CH_LANG__=") ?? env["LANG"] ?? "ko_KR.UTF-8"
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        // 터미널 앱에서 실행했을 때 묻어오는 값은 지운다
        for key in ["TERM_PROGRAM", "TERM_PROGRAM_VERSION", "TERM_SESSION_ID", "ITERM_SESSION_ID", "ITERM_PROFILE"] {
            env.removeValue(forKey: key)
        }

        if let sim = Paths.simulatedHome {
            // 세션도 임시 홈에서 실행해 진짜 ~/.claude 와 섞이지 않게 한다
            env["HOME"] = sim
            let path = "\(sim)/.local/bin/claude"
            let found = FileManager.default.isExecutableFile(atPath: path)
            return Resolved(claudePath: found ? path : "claude", environment: env)
        }

        var claude = value("__CH_CLAUDE__=") ?? ""
        if claude.isEmpty || !FileManager.default.isExecutableFile(atPath: claude) {
            claude = ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
                .first { FileManager.default.isExecutableFile(atPath: $0) } ?? "claude"
        }
        return Resolved(claudePath: claude, environment: env)
    }

    private static func run(_ exe: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return "" }
        // 셸 설정이 멈추는 경우를 대비해 8초 뒤 강제 종료
        DispatchQueue.global().asyncAfter(deadline: .now() + 8) { if p.isRunning { p.terminate() } }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}

/// 세션의 대화 기록이 있는지 (없으면 --resume 이 실패하므로 새로 시작해야 함)
enum Transcript {
    static func exists(sessionId: String) -> Bool {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(atPath: Paths.claudeProjectsDir.path) else { return false }
        return dirs.contains {
            fm.fileExists(atPath: Paths.claudeProjectsDir.appendingPathComponent("\($0)/\(sessionId).jsonl").path)
        }
    }
}
