import Foundation

/// 세션이 띄운 서브에이전트 하나.
/// 서브에이전트는 따로 된 프로세스·터미널 없이 세션의 claude 프로세스 안에서 돈다.
/// Claude Code 가 세션 기록 옆 `<세션ID>/subagents/` 에 남기는 meta·기록 파일을 읽어 보여 준다
struct Subagent: Identifiable, Equatable {
    enum State: Equatable { case running, done, stopped }
    let id: String
    var title: String
    var kind: String
    var background: Bool
    var started: Date
    var updated: Date
    var state: State
    /// 최근 동작 한 줄 (목록용)
    var last: String
}

/// 서브에이전트 기록 한 칸 (패널 아래쪽)
struct SubagentEntry: Identifiable, Equatable {
    enum Kind: Equatable { case task, text, tool, result, report }
    let id: Int
    let kind: Kind
    let text: String
}

/// 실행 중인 세션들의 서브에이전트를 1.5초마다 살핀다. 기록 파일은 늘어난 부분만 읽는다
@MainActor
final class SubagentWatcher {
    static let shared = SubagentWatcher()
    private let queue = DispatchQueue(label: "kr.huns.claudehub.subagents", qos: .utility)
    private var timer: Timer?
    /// 기록 파일 경로 → 읽은 상태 (queue 에서만 만진다)
    nonisolated(unsafe) private var logs: [String: AgentLog] = [:]
    /// 세션 ID → 세션 기록 폴더 (찾은 것만 기억)
    private var dirs: [String: URL] = [:]
    /// 기록 파일을 아직 못 찾은 세션 → 다시 찾을 시각 (대화 전 세션 때문에 매번 전체 폴더를 뒤지지 않게)
    private var missing: [String: Date] = [:]
    private var busy = false

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { _ in
            MainActor.assumeIsolated { SubagentWatcher.shared.tick() }
        }
    }

    private struct Job {
        let tabId: String
        let dir: URL
        let since: Date
        let running: Bool
        let cwd: String
    }

    private func tick() {
        guard !busy else { return }
        let model = AppModel.shared
        var jobs: [Job] = []
        for tab in model.tabs {
            // 끝난 세션은 남은 것만 멈춤으로 바꾸고 더 읽지 않는다
            guard tab.running else {
                if tab.subagents.contains(where: { $0.state == .running }) {
                    tab.subagents = tab.subagents.map { var a = $0; if a.state == .running { a.state = .stopped }; return a }
                }
                continue
            }
            guard let dir = sessionDir(tab, projects: model.profile(tab.profileId).projectsDir) else { continue }
            jobs.append(Job(tabId: tab.id, dir: dir.appendingPathComponent("subagents"),
                            since: tab.subSince ?? Date().addingTimeInterval(-600), running: tab.running, cwd: tab.cwd))
        }
        guard !jobs.isEmpty else { return }
        busy = true
        queue.async { [self] in
            let results = jobs.map { ($0.tabId, scan($0)) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.busy = false
                    for (tabId, r) in results {
                        guard let tab = AppModel.shared.tabs.first(where: { $0.id == tabId }) else { continue }
                        tab.apply(r.agents, entries: r.entries)
                    }
                }
            }
        }
    }

    /// 세션 기록 파일이 있는 폴더 + 세션 ID (서브에이전트 폴더의 부모)
    private func sessionDir(_ tab: SessionTab, projects: URL) -> URL? {
        if let d = dirs[tab.sessionId] { return d }
        if let next = missing[tab.sessionId], next > Date() { return nil }
        guard let f = Transcript.file(sessionId: tab.sessionId, in: projects) else {
            missing[tab.sessionId] = Date().addingTimeInterval(10)
            return nil
        }
        let d = f.deletingPathExtension()
        dirs[tab.sessionId] = d
        return d
    }

    private struct ScanResult {
        var agents: [Subagent] = []
        var entries: [String: [SubagentEntry]] = [:]
    }

    nonisolated private func scan(_ job: Job) -> ScanResult {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: job.dir.path) else { return ScanResult() }
        var out = ScanResult()
        let now = Date()
        for name in names where name.hasSuffix(".meta.json") {
            let agentId = String(name.dropLast(".meta.json".count))
            let file = job.dir.appendingPathComponent(agentId + ".jsonl")
            guard let attrs = try? fm.attributesOfItem(atPath: file.path),
                  let mtime = attrs[.modificationDate] as? Date else { continue }
            let tracked = logs[file.path]
            // 이번 요청 전에 끝난 지난 서브에이전트는 읽지도 않는다
            if tracked == nil, mtime < job.since { continue }
            let log = tracked ?? AgentLog(meta: job.dir.appendingPathComponent(name), cwd: job.cwd)
            logs[file.path] = log
            log.read(file, size: (attrs[.size] as? NSNumber)?.intValue ?? 0)
            var state = log.state(idle: now.timeIntervalSince(mtime))
            if !job.running, state == .running { state = .stopped }
            // 끝난 것은 이번 요청 뒤에 끝난 것만 보인다
            if state != .running, mtime < job.since { continue }
            out.agents.append(Subagent(id: agentId, title: log.title, kind: log.kind, background: log.background,
                                       started: log.started ?? mtime, updated: mtime, state: state, last: log.last))
            out.entries[agentId] = log.entries
        }
        out.agents.sort { $0.started < $1.started }
        return out
    }
}

/// 서브에이전트 기록 파일 하나를 이어 읽는 상태
private final class AgentLog {
    var title = "서브에이전트"
    var kind = ""
    var background = false
    var started: Date?
    var entries: [SubagentEntry] = []
    var last = ""
    private let cwd: String
    private var offset = 0
    private var nextId = 0
    /// 마지막 대화 줄: 응답이 도구 없이 끝났는지, 결과 보고를 마쳤는지
    private var endedTurn = false
    private var handedBack = false
    private var pendingHandback = false

    init(meta: URL, cwd: String) {
        self.cwd = cwd
        if let d = try? Data(contentsOf: meta), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            title = (o["description"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? title
            kind = o["agentType"] as? String ?? ""
            background = o["requestShape"] as? String == "background"
        }
    }

    func state(idle: TimeInterval) -> Subagent.State {
        if handedBack || endedTurn { return .done }
        // 기록이 20분 넘게 멈춰 있으면 중단된 것으로 본다 (끝 기록 없이 멈춘 경우)
        return idle > 1200 ? .stopped : .running
    }

    func read(_ url: URL, size: Int) {
        if size < offset { offset = 0; entries = []; endedTurn = false; handedBack = false; pendingHandback = false }
        guard size > offset, let h = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? h.close() }
        try? h.seek(toOffset: UInt64(offset))
        let data = h.readData(ofLength: size - offset)
        // 마지막 줄이 아직 덜 쓰였으면 다음에 다시 읽는다
        guard let end = data.lastIndex(of: 0x0A) else { return }
        offset += end + 1
        for line in data[data.startIndex...end].split(separator: 0x0A) { add(Data(line)) }
        if entries.count > 400 { entries.removeFirst(entries.count - 400) }
    }

    private func push(_ kind: SubagentEntry.Kind, _ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        entries.append(SubagentEntry(id: nextId, kind: kind, text: t))
        nextId += 1
    }

    private func add(_ line: Data) {
        // 요청 원문 같은 큰 줄은 대화가 아니라 건너뛴다
        guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = o["type"] as? String, type == "user" || type == "assistant",
              let m = o["message"] as? [String: Any] else { return }
        if started == nil, let ts = o["timestamp"] as? String { started = Self.date(ts) }
        if type == "user" {
            if let s = m["content"] as? String { push(.task, s); endedTurn = false; handedBack = false; return }
            for b in m["content"] as? [[String: Any]] ?? [] {
                switch b["type"] as? String {
                case "text": push(.task, b["text"] as? String ?? ""); endedTurn = false; handedBack = false
                case "tool_result":
                    if pendingHandback { handedBack = true; pendingHandback = false; continue }
                    let text = Self.text(b["content"])
                    push(.result, text.count > 4000 ? String(text.prefix(4000)) + "\n…" : text)
                default: break
                }
            }
            return
        }
        var usedTool = false
        for b in m["content"] as? [[String: Any]] ?? [] {
            switch b["type"] as? String {
            case "text":
                let t = b["text"] as? String ?? ""
                push(.text, t)
                if let first = t.split(separator: "\n").first { last = String(first) }
            case "tool_use":
                usedTool = true
                let name = b["name"] as? String ?? ""
                let input = b["input"] as? [String: Any] ?? [:]
                if name == "SubagentHandback" {
                    push(.report, input["message"] as? String ?? "")
                    pendingHandback = true
                    last = "결과 보고"
                } else {
                    let head = Conversation.header(name, input, cwd: cwd)
                    push(.tool, head)
                    last = head
                }
            default: break
            }
        }
        endedTurn = !usedTool && (m["stop_reason"] as? String) == "end_turn"
        if usedTool { handedBack = false }
    }

    private static func text(_ content: Any?) -> String {
        if let s = content as? String { return s }
        return (content as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
    }

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static func date(_ s: String) -> Date? { iso.date(from: s) }
}

extension SessionTab {
    /// 새로 읽은 서브에이전트 목록을 반영한다. 새 서브에이전트가 시작되면 패널을 연다
    @MainActor func apply(_ agents: [Subagent], entries: [String: [SubagentEntry]]) {
        let fresh = agents.filter { $0.state == .running && !subKnown.contains($0.id) }
        subKnown.formUnion(agents.map(\.id))
        if agents != subagents { subagents = agents }
        if entries != subEntries { subEntries = entries }
        if !fresh.isEmpty {
            subPanel = true
            subSelected = fresh.last?.id
        }
        if let s = subSelected, !agents.contains(where: { $0.id == s }) { subSelected = nil }
        if subSelected == nil {
            subSelected = (agents.filter { $0.state == .running }.max { $0.updated < $1.updated } ?? agents.last)?.id
        }
        if agents.isEmpty { subPanel = false }
    }
}
