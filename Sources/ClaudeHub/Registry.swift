import Foundation

enum SessionState: String, Codable {
    /// 실행 중
    case open
    /// 사용자가 /exit · Ctrl-D 로 직접 닫음 → 복원하지 않음
    case exited
    /// /clear 로 새 세션으로 넘어감 → 복원하지 않음
    case cleared
    /// 재부팅·터미널 종료 등으로 중단됨 → 복원 대상
    case killed
}

enum Activity: String, Codable {
    case working, waiting, idle
}

struct SessionRecord: Codable, Identifiable {
    var id: String
    var cwd: String
    var name: String?
    /// Claude Hub 탭에서 실행된 세션이면 그 탭 ID (환경변수 CLAUDE_HUB_TAB)
    var tabId: String?
    var itermSessionId: String?
    var termProgram: String?
    var pid: Int?
    var state: SessionState
    var endReason: String?
    var activity: Activity
    var waitingMessage: String?
    /// 훅 이벤트를 한 번이라도 받았는지 (앱 설치 전에 시작한 세션은 false)
    var hookSeen: Bool
    var startedAt: Date
    var lastEventAt: Date
    var lastAliveAt: Date?
    var endedAt: Date?
    var restoredAt: Date?
    var dismissed: Bool

    init(id: String, cwd: String, now: Date = Date()) {
        self.id = id
        self.cwd = cwd
        self.state = .open
        self.activity = .idle
        self.hookSeen = false
        self.startedAt = now
        self.lastEventAt = now
        self.dismissed = false
    }

    var displayName: String {
        if let n = name, !n.isEmpty { return n }
        return (cwd as NSString).lastPathComponent
    }

    /// 마지막으로 살아 있던 시각
    var lastAlive: Date { lastAliveAt ?? lastEventAt }

    /// 중단된 뒤 아직 다시 열지 않았는지
    var isRestorable: Bool {
        guard state == .killed, !dismissed else { return false }
        if let r = restoredAt, r >= (endedAt ?? lastAlive) { return false }
        return true
    }
}

struct RegistryData: Codable {
    var sessions: [String: SessionRecord] = [:]
    /// 자동 복원을 마친 부팅 시각 (같은 부팅에서 두 번 복원하지 않기 위함)
    var lastAutoRestoreBoot: Double?
}

/// 세션 등록부. 훅 프로세스 여러 개가 동시에 쓰므로 flock 으로 잠그고 원자적으로 교체한다
enum Registry {
    private static let keepDays: Double = 30

    static func load() -> RegistryData {
        guard let data = try? Data(contentsOf: Paths.registry) else { return RegistryData() }
        return (try? decoder.decode(RegistryData.self, from: data)) ?? RegistryData()
    }

    @discardableResult
    static func update(_ body: (inout RegistryData) -> Void) -> RegistryData {
        let fm = FileManager.default
        try? fm.createDirectory(at: Paths.supportDir, withIntermediateDirectories: true)

        let fd = open(Paths.lock.path, O_CREAT | O_RDWR, 0o644)
        if fd >= 0 { flock(fd, LOCK_EX) }
        defer {
            if fd >= 0 { flock(fd, LOCK_UN); close(fd) }
        }

        var data = load()
        body(&data)
        prune(&data)
        if let out = try? encoder.encode(data) {
            atomicWrite(out, to: Paths.registry)
        }
        return data
    }

    private static func prune(_ data: inout RegistryData) {
        let limit = Date().addingTimeInterval(-keepDays * 86400)
        data.sessions = data.sessions.filter { _, r in
            r.state == .open || (r.endedAt ?? r.lastEventAt) > limit
        }
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }()
}

/// 같은 폴더에 임시 파일을 쓰고 rename 으로 교체한다 (읽는 쪽이 반쯤 쓴 파일을 보지 않게)
@discardableResult
func atomicWrite(_ data: Data, to url: URL) -> Bool {
    let tmp = url.deletingLastPathComponent()
        .appendingPathComponent(".\(url.lastPathComponent).\(getpid()).tmp")
    do {
        try data.write(to: tmp)
        if rename(tmp.path, url.path) != 0 {
            try? FileManager.default.removeItem(at: tmp)
            return false
        }
        return true
    } catch {
        NSLog("[ClaudeHub] 파일 쓰기 실패 \(url.path): \(error)")
        return false
    }
}
