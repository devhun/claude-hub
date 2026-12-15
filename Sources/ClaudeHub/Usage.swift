import CryptoKit
import Foundation

/// 한 계정(프로필)의 사용 한도 현황. Claude Code 가 상태줄 명령에 넘기는 rate_limits 에서 받는다
struct Usage: Codable, Equatable {
    struct Window: Codable, Equatable {
        /// 사용한 비율 (0~100)
        var usedPercent: Double
        var resetsAt: Date
    }
    var fiveHour: Window?
    var sevenDay: Window?
    var updatedAt: Date
}

/// 세션 하나의 상태줄 정보 (Claude Code 가 상태줄 명령에 넘기는 JSON 중 앱이 보여 주는 것)
struct SessionStatus: Equatable {
    var model: String?
    /// 컨텍스트 창을 채운 비율 (0~100)
    var contextPercent: Double?
    /// 지금 컨텍스트에 들어 있는 토큰 수
    var contextTokens: Int?
    var contextSize: Int?
    /// API 요금으로 환산한 이 세션 비용
    var costUSD: Double?
    var durationMs: Double?
    var apiDurationMs: Double?
    var linesAdded: Int?
    var linesRemoved: Int?
    var version: String?
    var outputStyle: String?
    /// 지금 작업 폴더 (세션을 연 폴더와 다를 수 있음)
    var currentDir: String?
    var updatedAt: Date

    init?(json data: Data, updatedAt: Date) {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func num(_ d: [String: Any]?, _ k: String) -> Double? { (d?[k] as? NSNumber)?.doubleValue }
        let model = o["model"] as? [String: Any]
        let ctx = o["context_window"] as? [String: Any]
        let cur = ctx?["current_usage"] as? [String: Any]
        let cost = o["cost"] as? [String: Any]
        self.model = (model?["display_name"] as? String) ?? (model?["id"] as? String)
        contextSize = num(ctx, "context_window_size").map { Int($0) }
        // 지금 컨텍스트 = 마지막 요청의 입력 토큰(캐시 포함). 출력은 다음 요청의 입력이 되므로 빼 둔다
        if let cur {
            contextTokens = Int((num(cur, "input_tokens") ?? 0) + (num(cur, "cache_creation_input_tokens") ?? 0)
                                + (num(cur, "cache_read_input_tokens") ?? 0))
        }
        // 막대와 옆의 토큰 수가 같은 값을 가리키도록 토큰으로 계산한다.
        // used_percentage 는 토큰 수와 어긋날 때가 있어 토큰이 없을 때만 쓴다
        contextPercent = zip2(contextTokens, contextSize).map { Double($0) / Double(max($1, 1)) * 100 }
            ?? num(ctx, "used_percentage")
        costUSD = num(cost, "total_cost_usd")
        durationMs = num(cost, "total_duration_ms")
        apiDurationMs = num(cost, "total_api_duration_ms")
        linesAdded = num(cost, "total_lines_added").map { Int($0) }
        linesRemoved = num(cost, "total_lines_removed").map { Int($0) }
        version = o["version"] as? String
        outputStyle = (o["output_style"] as? [String: Any])?["name"] as? String
        currentDir = ((o["workspace"] as? [String: Any])?["current_dir"] as? String) ?? (o["cwd"] as? String)
        self.updatedAt = updatedAt
    }
}

private func zip2<A, B>(_ a: A?, _ b: B?) -> (A, B)? {
    guard let a, let b else { return nil }
    return (a, b)
}

/// 작업 폴더의 git 상태
struct GitInfo: Equatable {
    var branch: String
    var ahead = 0
    var behind = 0
    /// 커밋하지 않은 변경 파일 수 (추적 안 하는 파일 포함)
    var changed = 0
    var checkedAt = Date()

    static func == (a: GitInfo, b: GitInfo) -> Bool {
        a.branch == b.branch && a.ahead == b.ahead && a.behind == b.behind && a.changed == b.changed
    }

    /// git 저장소가 아니면 nil. `git status --porcelain=v2 --branch` 한 번으로 브랜치·앞뒤·변경 수를 얻는다
    static func read(dir: String) -> GitInfo? {
        guard let git = AppleTools.git else { return nil }
        let p = Process()
        p.executableURL = git
        p.arguments = ["-C", dir, "status", "--porcelain=v2", "--branch"]
        p.environment = ProcessInfo.processInfo.environment.merging(["GIT_OPTIONAL_LOCKS": "0"]) { $1 }
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0, let text = String(data: data, encoding: .utf8) else { return nil }
        var info = GitInfo(branch: "?")
        var oid = ""
        for line in text.split(separator: "\n") {
            if line.hasPrefix("# branch.head ") {
                info.branch = String(line.dropFirst("# branch.head ".count))
            } else if line.hasPrefix("# branch.oid ") {
                oid = String(line.dropFirst("# branch.oid ".count))
            } else if line.hasPrefix("# branch.ab ") {
                let parts = line.dropFirst("# branch.ab ".count).split(separator: " ")
                if parts.count == 2 {
                    info.ahead = Int(parts[0].dropFirst()) ?? 0
                    info.behind = Int(parts[1].dropFirst()) ?? 0
                }
            } else if !line.hasPrefix("#") {
                info.changed += 1
            }
        }
        // 브랜치가 아닌 커밋을 보고 있으면 짧은 해시로
        if info.branch == "(detached)" { info.branch = "(" + oid.prefix(7) + ")" }
        return info
    }
}

enum SessionStatusStore {
    static var dir: URL { Paths.supportDir.appendingPathComponent("status") }

    static func url(sessionId: String) -> URL {
        dir.appendingPathComponent(sessionId.replacingOccurrences(of: "/", with: "_") + ".json")
    }

    static func load(sessionId: String) -> SessionStatus? {
        let file = url(sessionId: sessionId)
        guard let data = try? Data(contentsOf: file) else { return nil }
        let mtime = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        return SessionStatus(json: data, updatedAt: mtime ?? Date())
    }

    /// 상태줄 입력을 세션별 파일로 남기고 앱에 알린다 (내용이 같으면 쓰지 않음)
    static func record(_ input: Data) {
        guard let o = try? JSONSerialization.jsonObject(with: input) as? [String: Any],
              let sid = o["session_id"] as? String, !sid.isEmpty
        else { return }
        let file = url(sessionId: sid)
        let old = try? Data(contentsOf: file)
        if old == input { return }
        let input = keepingContext(input, o, old: old)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard atomicWrite(input, to: file) else { return }
        DistributedNotificationCenter.default().postNotificationName(
            Const.statusNotification, object: nil, userInfo: ["sessionId": sid], deliverImmediately: true)
    }

    /// 세션을 --resume 으로 다시 열면 첫 응답 전까지 컨텍스트가 0 으로 온다.
    /// 그때는 저장해 둔 직전 컨텍스트를 그대로 둔다 (실제 대화 내용은 그대로 이어지므로)
    private static func keepingContext(_ input: Data, _ o: [String: Any], old: Data?) -> Data {
        func tokens(_ d: [String: Any]?) -> Double {
            guard let cur = (d?["context_window"] as? [String: Any])?["current_usage"] as? [String: Any] else { return 0 }
            return ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"]
                .reduce(0) { $0 + ((cur[$1] as? NSNumber)?.doubleValue ?? 0) }
        }
        guard tokens(o) == 0, let old,
              let prev = try? JSONSerialization.jsonObject(with: old) as? [String: Any],
              tokens(prev) > 0, let ctx = prev["context_window"]
        else { return input }
        var merged = o
        merged["context_window"] = ctx
        return (try? JSONSerialization.data(withJSONObject: merged)) ?? input
    }

    /// 일주일 넘게 갱신되지 않은 파일을 지운다
    static func prune() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return }
        let limit = Date().addingTimeInterval(-7 * 86400)
        for f in files {
            let m = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let m, m < limit { try? fm.removeItem(at: f) }
        }
    }
}

enum UsageStore {
    /// 프로필 설정 폴더별 파일 (상태줄이 여러 세션에서 동시에 불려도 프로필끼리 겹치지 않게)
    static func url(configDir: String) -> URL {
        let key = (configDir as NSString).standardizingPath
            .replacingOccurrences(of: "/", with: "_")
        return Paths.supportDir.appendingPathComponent("usage").appendingPathComponent(key + ".json")
    }

    static func load(configDir: String) -> Usage? {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        guard let data = try? Data(contentsOf: url(configDir: configDir)) else { return nil }
        return try? dec.decode(Usage.self, from: data)
    }

    static func save(_ usage: Usage, configDir: String) {
        let file = url(configDir: configDir)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        if let data = try? enc.encode(usage) { _ = atomicWrite(data, to: file) }
    }
}

/// 상태줄 진입점. Claude Code 가 `ClaudeHub --claude-hub-statusline <원래 statusLine>` 으로 실행하면
/// stdin JSON 의 rate_limits 를 프로필별로 저장해 앱에 알리고, 원래 상태줄 명령에 같은 입력을 넘겨 출력을 그대로 내보낸다.
enum StatusLineEntry {
    static func run() -> Never {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        record(input)
        SessionStatusStore.record(input)

        // 원래 statusLine 설정(JSON, 퍼센트 인코딩)
        let args = CommandLine.arguments
        guard args.count >= 3,
              let json = args[2].removingPercentEncoding,
              let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let command = obj["command"] as? String, !command.isEmpty
        else { exit(0) }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", command]
        let pipe = Pipe()
        p.standardInput = pipe
        do { try p.run() } catch { exit(0) }
        pipe.fileHandleForWriting.write(input)
        try? pipe.fileHandleForWriting.close()
        p.waitUntilExit()
        exit(p.terminationStatus)
    }

    private static func record(_ input: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: input) as? [String: Any],
              let rl = obj["rate_limits"] as? [String: Any]
        else { return }
        func window(_ key: String) -> Usage.Window? {
            guard let w = rl[key] as? [String: Any],
                  let pct = (w["used_percentage"] as? NSNumber)?.doubleValue,
                  let reset = (w["resets_at"] as? NSNumber)?.doubleValue
            else { return nil }
            return Usage.Window(usedPercent: pct, resetsAt: Date(timeIntervalSince1970: reset))
        }
        let usage = Usage(fiveHour: window("five_hour"), sevenDay: window("seven_day"), updatedAt: Date())
        guard usage.fiveHour != nil || usage.sevenDay != nil else { return }

        let configDir = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"] ?? Paths.defaultClaudeDir.path
        // 값이 그대로면 쓰지 않는다 (상태줄은 자주 불린다)
        if let old = UsageStore.load(configDir: configDir),
           old.fiveHour == usage.fiveHour, old.sevenDay == usage.sevenDay,
           Date().timeIntervalSince(old.updatedAt) < 60 { return }
        UsageStore.save(usage, configDir: configDir)
        DistributedNotificationCenter.default().postNotificationName(
            Const.usageNotification, object: nil, userInfo: ["configDir": configDir], deliverImmediately: true)
    }
}

/// settings.json 의 statusLine 을 앱이 감싸거나 원래대로 되돌린다.
/// 명령: [ -x '<앱>' ] && exec '<앱>' --claude-hub-statusline '<원래 설정>'; <원래 명령>
/// - 원래 설정은 감싼 명령의 인자로 들고 있어 앱을 지웠다 깔아도 되돌릴 수 있다
/// - 앱 파일이 없으면(삭제·업데이트 중) 원래 명령이 그대로 실행된다
enum StatusLineInstaller {
    static func sync(executable: String, enable: Bool, settings: URL) -> HookInstaller.Result {
        let exe = "'" + executable.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return HookInstaller.transform(settings: settings, script: script, function: "syncStatusLine",
                                       arguments: [exe, Const.statusLineFlag, enable])
    }

    private static let script = """
    function syncStatusLine(text, exe, marker, enable) {
      var s = text.trim() ? JSON.parse(text) : {};
      var cur = s.statusLine;
      var ours = cur && typeof cur.command === 'string' && cur.command.indexOf(' ' + marker) >= 0;
      var original = null; // 감싸기 전 statusLine
      if (ours) {
        var at = cur.command.indexOf(' ' + marker + " '");
        var m = at >= 0 ? cur.command.slice(at).match(/^ \\S+ '([^']*)'/) : null;
        var enc = m ? m[1] : '';
        original = enc ? JSON.parse(decodeURIComponent(enc)) : null;
      } else if (cur) {
        original = cur;
      }
      var before = JSON.stringify(s);
      if (enable) {
        var arg = original ? encodeURIComponent(JSON.stringify(original)).replace(/'/g, '%27') : '';
        // 실행 파일이 있으면 중계를 거치고(exec 로 셸을 대신함), 앱을 지웠으면 원래 명령을 바로 실행한다
        var fallback = original && typeof original.command === 'string' && original.command ? original.command : ':';
        var wrapped = { type: 'command',
          command: '[ -x ' + exe + ' ] && exec ' + exe + ' ' + marker + " '" + arg + "'; " + fallback };
        if (original && original.padding !== undefined) wrapped.padding = original.padding;
        if (original && original.refreshInterval !== undefined) wrapped.refreshInterval = original.refreshInterval;
        s.statusLine = wrapped;
      } else if (ours) {
        if (original) s.statusLine = original; else delete s.statusLine;
      }
      var after = JSON.stringify(s);
      return { changed: before !== after, text: JSON.stringify(s, null, 2) + '\\n' };
    }
    """
}

/// 상태줄 값이 없을 때(세션이 응답하기 전·세션이 없을 때)를 위해 사용량 API 를 직접 조회한다.
/// - 토큰은 Claude Code 가 키체인에 넣어 둔 것을 읽기만 한다. 만료됐으면 갱신하지 않고 건너뛴다
///   (앱이 갱신하면 refresh token 이 바뀌어 Claude 로그인이 끊길 수 있다)
/// - 공개 문서에 없는 엔드포인트라 실패해도 조용히 넘어간다
enum UsageAPI {
    enum Outcome {
        case ok(Usage)
        /// 로그인 안 됨·토큰 만료 등 조회할 수 없음
        case unavailable
        /// 요청 제한. 이 시간 뒤에 다시
        case retryAfter(TimeInterval)
    }

    /// 프로필의 키체인 항목 이름: Default 는 그대로, 나머지는 설정 폴더 경로 sha256 앞 8자리를 붙인다
    static func keychainService(configDir: String, isDefault: Bool) -> String {
        if isDefault { return "Claude Code-credentials" }
        let hash = SHA256.hash(data: Data(configDir.utf8)).map { String(format: "%02x", $0) }.joined()
        return "Claude Code-credentials-" + hash.prefix(8)
    }

    static func fetch(configDir: String, isDefault: Bool) async -> Outcome {
        guard let token = accessToken(service: keychainService(configDir: configDir, isDefault: isDefault))
        else { return .unavailable }

        var req = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!, timeoutInterval: 10)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        req.setValue("claude-hub", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse
        else { return .unavailable }
        if http.statusCode == 429 {
            let after = http.value(forHTTPHeaderField: "retry-after").flatMap(TimeInterval.init) ?? 600
            return .retryAfter(max(after, 60))
        }
        guard http.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return .unavailable }

        func window(_ key: String) -> Usage.Window? {
            guard let w = obj[key] as? [String: Any],
                  let pct = ((w["utilization_precise"] ?? w["utilization"]) as? NSNumber)?.doubleValue,
                  let reset = (w["resets_at"] as? String).flatMap(parseDate)
            else { return nil }
            return Usage.Window(usedPercent: pct, resetsAt: reset)
        }
        let usage = Usage(fiveHour: window("five_hour"), sevenDay: window("seven_day"), updatedAt: Date())
        return usage.fiveHour != nil || usage.sevenDay != nil ? .ok(usage) : .unavailable
    }

    /// 키체인의 Claude Code 자격 증명에서 만료되지 않은 access token 만 꺼낸다. 값은 어디에도 남기지 않는다
    private static func accessToken(service: String) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = ["find-generic-password", "-s", service, "-w"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = obj["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String, !token.isEmpty
        else { return nil }
        if let exp = (oauth["expiresAt"] as? NSNumber)?.doubleValue,
           Date(timeIntervalSince1970: exp / 1000) < Date() { return nil }
        return token
    }

    /// "2026-12-10T15:00:00.123456+00:00" 같은 ISO 8601 (소수 초 자릿수가 제각각)
    private static func parseDate(_ s: String) -> Date? {
        let trimmed = s.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        return ISO8601DateFormatter().date(from: trimmed)
    }
}
