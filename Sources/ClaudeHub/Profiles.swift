import Foundation

/// Claude Code 설정 디렉토리 하나 = 프로필 하나.
/// Default 는 항상 ~/.claude 를 쓰고, 나머지는 ~/.claude-profiles/<폴더> 를 CLAUDE_CONFIG_DIR 로 넘겨 실행한다
struct Profile: Codable, Identifiable, Hashable {
    static let defaultId = "default"

    var id: String
    var name: String
    /// 설정 디렉토리 절대 경로
    var configDir: String

    var isDefault: Bool { id == Self.defaultId }
    private var dir: URL { URL(fileURLWithPath: configDir) }

    /// 세션 실행 시 넣을 환경변수 (Default 는 넣지 않는다)
    var environment: [String: String] { isDefault ? [:] : ["CLAUDE_CONFIG_DIR": configDir] }

    var settingsURL: URL { isDefault ? Paths.claudeSettings : dir.appendingPathComponent("settings.json") }
    var sessionsDir: URL { isDefault ? Paths.claudeSessionsDir : dir.appendingPathComponent("sessions") }
    var projectsDir: URL { dir.appendingPathComponent("projects") }
    /// 계정·MCP 등 전역 상태 파일. Default 는 홈의 ~/.claude.json, 나머지는 설정 디렉토리 안
    var globalStateURL: URL {
        isDefault ? Paths.userHome.appendingPathComponent(".claude.json") : dir.appendingPathComponent(".claude.json")
    }

    static var defaultProfile: Profile {
        Profile(id: defaultId, name: "Default", configDir: Paths.defaultClaudeDir.path)
    }
}

/// 프로필의 로그인 상태 (`claude auth status` 결과)
struct AuthStatus: Equatable {
    var loggedIn: Bool
    var email: String?
    /// 요금제 (max, pro 등)
    var plan: String?

    /// claude auth status 는 JSON 을 출력한다. 로그인 안 됨이면 loggedIn: false
    static func check(claudePath: String, environment: [String: String]) -> AuthStatus? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: claudePath)
        p.arguments = ["auth", "status"]
        p.environment = environment
        p.currentDirectoryURL = URL(fileURLWithPath: NSHomeDirectory())
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let loggedIn = o["loggedIn"] as? Bool
        else { return nil }
        return AuthStatus(loggedIn: loggedIn, email: o["email"] as? String,
                          plan: (o["subscriptionType"] as? String) ?? (o["planTier"] as? String))
    }
}

enum ProfileStore {
    private static var url: URL { Paths.supportDir.appendingPathComponent("profiles.json") }

    /// 추가 프로필 디렉토리를 만드는 곳
    static var root: URL { Paths.userHome.appendingPathComponent(".claude-profiles") }

    /// Default 가 항상 맨 앞에 온다
    static func load() -> [Profile] {
        var list: [Profile] = []
        var defaultProfile = Profile.defaultProfile
        if let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode([Profile].self, from: data) {
            list = saved.filter { !$0.isDefault }
            // Default 는 이름만 바꿀 수 있다 (폴더는 항상 ~/.claude)
            if let d = saved.first(where: \.isDefault), !d.name.isEmpty { defaultProfile.name = d.name }
        }
        return [defaultProfile] + list
    }

    /// Default 는 이름을 바꿨을 때만 남긴다 (예전 버전은 Default 항목을 무시하므로 호환됨)
    static func save(_ profiles: [Profile]) {
        try? FileManager.default.createDirectory(at: Paths.supportDir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let list = profiles.filter { !$0.isDefault || $0.name != Profile.defaultProfile.name }
        if let data = try? enc.encode(list) { atomicWrite(data, to: url) }
    }

    /// ~/.claude-profiles 안에서 아직 등록되지 않은 폴더 (삭제했던 프로필 등)
    static func unregisteredFolders(_ profiles: [Profile]) -> [URL] {
        let registered = Set(profiles.map { URL(fileURLWithPath: $0.configDir).standardizedFileURL.path })
        let items = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        return items
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .filter { !registered.contains($0.standardizedFileURL.path) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// 이름으로 폴더명을 만든다 (영문·숫자·-·_ 만, 없으면 profile-N).
    /// 한글 등은 macOS 가 컴퓨터 이름으로 호스트 이름을 만들 때처럼 로마자로 바꾼다 (회사 → hoesa)
    static func folderName(for name: String, existing: [Profile]) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-_")
        let latin = (name.applyingTransform(.toLatin, reverse: false) ?? name)
            .applyingTransform(.stripDiacritics, reverse: false) ?? name
        var base = String(latin.lowercased().map { allowed.contains($0) ? $0 : "-" })
            .split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-")
        if base.isEmpty || base == Profile.defaultId { base = "profile" }
        let taken = Set(existing.map { ($0.configDir as NSString).lastPathComponent })
        var candidate = base
        var n = 2
        while taken.contains(candidate) || FileManager.default.fileExists(atPath: root.appendingPathComponent(candidate).path) {
            candidate = "\(base)-\(n)"
            n += 1
        }
        return candidate
    }
}

// MARK: - 설정 복사

/// 새 프로필을 만들 때 고를 수 있는 복사 항목
struct CopyOption: Identifiable {
    enum Kind {
        /// 설정 디렉토리 기준 상대 경로의 파일·폴더
        case path(String)
        /// 플러그인 설치 정보 (installed_plugins.json, known_marketplaces.json, marketplaces/, cache/)
        case plugins
        /// MCP 서버 묶음 (자식이 서버 하나씩)
        case mcpGroup
        case mcpServer(String)
    }

    let id: String
    let title: String
    let detail: String
    let kind: Kind
    var on = true
    var children: [CopyOption] = []
}

enum ProfileCopier {
    /// 참조돼도 복사하지 않는 것 (대화 기록·실행 상태·캐시 등)
    private static let neverCopy: Set<String> = [
        "projects", "sessions", "session-env", "shell-snapshots", "history.jsonl", "todos", "plans", "tasks",
        "file-history", "paste-cache", "statsig", "telemetry", "debug", "cache", "stats-cache.json", "backups",
        "daemon", "ide", "jobs", "downloads", "feedback", "state", "plugins", ".claude.json",
        "settings.json", "CLAUDE.md",
    ]
    /// 있으면 고를 수 있게 보여 주는 사용자 확장 폴더·파일
    private static let extras = ["skills", "agents", "commands", "output-styles", "rules", "hooks", "keybindings.json"]

    static func options(from source: Profile) -> [CopyOption] {
        let fm = FileManager.default
        let src = URL(fileURLWithPath: source.configDir)
        func exists(_ rel: String) -> Bool { fm.fileExists(atPath: src.appendingPathComponent(rel).path) }
        var result: [CopyOption] = []

        if exists("settings.json") {
            result.append(CopyOption(id: "settings.json", title: "settings.json",
                                     detail: "권한·샌드박스·훅·statusLine·플러그인 설정", kind: .path("settings.json")))
        }
        var referenced: [String] = []
        if exists("CLAUDE.md") {
            referenced = references(inClaudeMd: src.appendingPathComponent("CLAUDE.md"), configDir: src)
            let children = referenced.map {
                CopyOption(id: "ref:" + $0, title: $0 + (isDir(src.appendingPathComponent($0)) ? "/" : ""),
                           detail: "CLAUDE.md 가 참조 · " + summary(src.appendingPathComponent($0)), kind: .path($0))
            }
            result.append(CopyOption(id: "CLAUDE.md", title: "CLAUDE.md", detail: "전역 지침",
                                     kind: .path("CLAUDE.md"), children: children))
        }
        for name in extras where exists(name) && !referenced.contains(name) {
            let url = src.appendingPathComponent(name)
            result.append(CopyOption(id: name, title: name + (isDir(url) ? "/" : ""), detail: summary(url), kind: .path(name)))
        }
        if exists("plugins/installed_plugins.json") {
            result.append(CopyOption(id: "plugins", title: "plugins/", detail: "설치된 플러그인과 마켓플레이스", kind: .plugins))
        }
        let servers = mcpServers(of: source)
        if !servers.isEmpty {
            let children = servers.keys.sorted().map {
                CopyOption(id: "mcp:" + $0, title: $0, detail: "MCP 서버", kind: .mcpServer($0))
            }
            result.append(CopyOption(id: "mcp", title: "MCP 서버", detail: "사용자 범위 MCP 설정 (.claude.json 의 mcpServers)",
                                     kind: .mcpGroup, children: children))
        }
        return result
    }

    /// CLAUDE.md 안의 링크·경로 중 설정 디렉토리 안을 가리키는 것의 최상위 항목 (예: docs/git.md → docs)
    static func references(inClaudeMd file: URL, configDir: URL) -> [String] {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        let home = Paths.userHome.path
        let base = configDir.standardizedFileURL.path
        let patterns = [
            #"\]\(([^)\s]+)\)"#,                                     // [제목](경로)
            #"`([^`\s]+)`"#,                                         // `경로`
            #"((?:~|\$HOME|\$\{HOME\})/\.claude[^\s)`'"]*)"#,        // ~/.claude/…
        ]
        var found: [String] = []
        for p in patterns {
            guard let re = try? NSRegularExpression(pattern: p) else { continue }
            for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let r = Range(m.range(at: 1), in: text) else { continue }
                var s = String(text[r])
                if let hash = s.firstIndex(of: "#") { s = String(s[..<hash]) }
                if s.isEmpty || s.contains("://") { continue }
                for prefix in ["~/", "$HOME/", "${HOME}/"] where s.hasPrefix(prefix) {
                    s = home + "/" + s.dropFirst(prefix.count)
                }
                let path = s.hasPrefix("/") ? s : base + "/" + s
                let std = URL(fileURLWithPath: path).standardizedFileURL.path
                guard std.hasPrefix(base + "/"), FileManager.default.fileExists(atPath: std) else { continue }
                let top = String(std.dropFirst(base.count + 1).split(separator: "/").first ?? "")
                if !top.isEmpty, !neverCopy.contains(top), !found.contains(top) { found.append(top) }
            }
        }
        return found
    }

    static func mcpServers(of profile: Profile) -> [String: Any] {
        guard let data = try? Data(contentsOf: profile.globalStateURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return obj["mcpServers"] as? [String: Any] ?? [:]
    }

    /// 고른 항목을 복사하고, 텍스트 파일 안의 원본 설정 경로를 새 경로로 바꾼다
    static func copy(_ options: [CopyOption], from source: Profile, to target: Profile) -> [String] {
        let fm = FileManager.default
        let src = URL(fileURLWithPath: source.configDir)
        let dst = URL(fileURLWithPath: target.configDir)
        var errors: [String] = []
        var rewrite: [URL] = []

        func copyPath(_ rel: String, rewriteContents: Bool = true) {
            let from = src.appendingPathComponent(rel), to = dst.appendingPathComponent(rel)
            guard fm.fileExists(atPath: from.path) else { return }
            do {
                try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: to.path) { try fm.removeItem(at: to) }
                try fm.copyItem(at: from, to: to)
                if rewriteContents { rewrite.append(to) }
            } catch {
                errors.append("\(rel): \(error.localizedDescription)")
            }
        }

        var mcp: [String: Any] = [:]
        let servers = mcpServers(of: source)
        for opt in options where opt.on {
            switch opt.kind {
            case .path(let rel):
                copyPath(rel)
                for child in opt.children where child.on {
                    if case .path(let r) = child.kind { copyPath(r) }
                }
            case .plugins:
                // 플러그인 코드는 그대로 두고 설치 정보(경로가 들어 있음)만 치환한다
                copyPath("plugins/installed_plugins.json")
                copyPath("plugins/known_marketplaces.json")
                copyPath("plugins/blocklist.json", rewriteContents: false)
                copyPath("plugins/marketplaces", rewriteContents: false)
                copyPath("plugins/cache", rewriteContents: false)
            case .mcpGroup:
                for child in opt.children where child.on {
                    if case .mcpServer(let name) = child.kind, let v = servers[name] { mcp[name] = v }
                }
            case .mcpServer:
                break
            }
        }

        if !mcp.isEmpty {
            do {
                let data = try JSONSerialization.data(withJSONObject: ["mcpServers": mcp], options: [.prettyPrinted, .sortedKeys])
                let url = target.globalStateURL
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url)
                rewrite.append(url)
            } catch {
                errors.append(".claude.json: \(error.localizedDescription)")
            }
        }

        for url in rewrite { rewritePaths(in: url, from: src.path, to: dst.path) }
        return errors
    }

    /// 파일(폴더면 안의 텍스트 파일 전부)에서 원본 설정 경로를 새 경로로 치환한다
    private static func rewritePaths(in url: URL, from: String, to: String) {
        let fm = FileManager.default
        var files: [URL] = []
        if isDir(url) {
            let en = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey])
            while let f = en?.nextObject() as? URL {
                let v = try? f.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                if v?.isRegularFile == true, (v?.fileSize ?? 0) < 2_000_000 { files.append(f) }
            }
        } else {
            files = [url]
        }
        for f in files {
            guard let data = try? Data(contentsOf: f), !data.contains(0),
                  let text = String(data: data, encoding: .utf8)
            else { continue }
            let out = replacePaths(text, from: from, to: to)
            if out != text { _ = atomicWrite(Data(out.utf8), to: f) }
        }
    }

    /// /Users/me/.claude, ~/.claude, $HOME/.claude, ${HOME}/.claude 를 새 경로로 바꾼다.
    /// 뒤에 이름 글자가 이어지면(.claude.json, .claude-profiles) 다른 경로이므로 건드리지 않는다
    static func replacePaths(_ text: String, from: String, to: String) -> String {
        let home = Paths.userHome.path
        var pairs = [(from, to)]
        if from.hasPrefix(home + "/") {
            let rf = String(from.dropFirst(home.count + 1))
            // 새 경로가 홈 밖이면 절대 경로로 바꿔 넣는다
            let rt = to.hasPrefix(home + "/") ? String(to.dropFirst(home.count + 1)) : nil
            for p in ["~/", "$HOME/", "${HOME}/"] { pairs.append((p + rf, rt.map { p + $0 } ?? to)) }
        }
        var out = text
        for (a, b) in pairs {
            let pattern = NSRegularExpression.escapedPattern(for: a) + #"(?![A-Za-z0-9_.\-])"#
            guard let re = try? NSRegularExpression(pattern: pattern) else { continue }
            out = re.stringByReplacingMatches(
                in: out, range: NSRange(out.startIndex..., in: out),
                withTemplate: NSRegularExpression.escapedTemplate(for: b))
        }
        return out
    }

    private static func isDir(_ url: URL) -> Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &d) && d.boolValue
    }

    private static func summary(_ url: URL) -> String {
        guard isDir(url) else { return "파일" }
        let n = (try? FileManager.default.contentsOfDirectory(atPath: url.path).filter { !$0.hasPrefix(".") }.count) ?? 0
        return "항목 \(n)개"
    }
}
