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
    /// 마지막으로 보낸 요청. 기록 파일 끝의 last-prompt 항목에서 읽는다 (앱을 다시 켠 뒤 알림 문구용)
    static func lastPrompt(sessionId: String, in root: URL) -> String? {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(atPath: root.path) else { return nil }
        for d in dirs {
            let url = root.appendingPathComponent("\(d)/\(sessionId).jsonl")
            guard let h = try? FileHandle(forReadingFrom: url) else { continue }
            defer { try? h.close() }
            let size = (try? h.seekToEnd()) ?? 0
            let chunk: UInt64 = 256 * 1024
            try? h.seek(toOffset: size > chunk ? size - chunk : 0)
            let text = String(decoding: h.readData(ofLength: Int(chunk)), as: UTF8.self)
            for line in text.split(separator: "\n").reversed() where line.contains("\"last-prompt\"") {
                guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      let p = o["lastPrompt"] as? String, !p.isEmpty else { continue }
                return p
            }
            return nil
        }
        return nil
    }

    static func exists(sessionId: String, in root: URL) -> Bool { file(sessionId: sessionId, in: root) != nil }

    /// 세션의 기록 파일 (아직 대화가 없으면 nil)
    static func file(sessionId: String, in root: URL) -> URL? {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(atPath: root.path) else { return nil }
        return dirs.lazy.map { root.appendingPathComponent("\($0)/\(sessionId).jsonl") }
            .first { fm.fileExists(atPath: $0.path) }
    }
}
