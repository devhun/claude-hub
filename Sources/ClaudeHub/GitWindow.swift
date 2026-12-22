import AppKit
import SwiftUI

// 상태 막대의 브랜치를 누르면 여는 git 창: 변경 파일·diff, 브랜치 목록, 커밋 그래프.
// 바꾸는 조작: 파일·코드 블록 단위 스테이지, 변경 버리기, 커밋, fetch · pull · push
// (브랜치 전환·병합·강제 push 등은 터미널·Claude 에게 맡김)

// MARK: - git 실행

enum GitRun {
    struct Result {
        let status: Int32
        let data: Data
        let error: String
        var ok: Bool { status == 0 }
        var text: String { String(decoding: data, as: UTF8.self) }
    }

    private final class Box: @unchecked Sendable { var data = Data() }

    /// 실행 중인 git 을 멈출 때 쓴다 (fetch·push 가 네트워크에서 오래 걸릴 때)
    final class Job: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private(set) var cancelled = false
        func attach(_ p: Process) {
            lock.lock()
            process = p
            lock.unlock()
        }
        func cancel() {
            lock.lock()
            cancelled = true
            if process?.isRunning == true { process?.terminate() }
            lock.unlock()
        }
    }

    /// 저장소 폴더에서 git 을 실행한다. 표준 오류는 따로 읽어 큰 출력에서도 멈추지 않게 한다.
    /// user: 커밋 훅·인증 도우미가 쓰는 PATH 등 사용자 셸 환경으로 실행 (커밋·fetch·pull·push)
    /// input: 표준 입력으로 넘길 내용 (패치·커밋 메시지)
    static func run(_ dir: String, _ args: [String], input: Data? = nil, user: [String: String]? = nil, job: Job? = nil) -> Result {
        guard let git = AppleTools.git else { return Result(status: -1, data: Data(), error: "이 Mac 에 git 이 없어요") }
        let p = Process()
        p.executableURL = git
        p.currentDirectoryURL = URL(fileURLWithPath: dir)
        p.arguments = ["-c", "core.quotepath=off", "-c", "color.ui=false", "-c", "core.pager=cat"] + args
        var env = user ?? ProcessInfo.processInfo.environment
        env["GIT_OPTIONAL_LOCKS"] = "0"
        // 비밀번호·편집기를 물을 터미널이 없으니, 묻는 대신 바로 실패하게 한다
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_EDITOR"] = "true"
        env["GIT_MERGE_AUTOEDIT"] = "no"
        // Claude Code 안에서 앱을 띄웠을 때의 표시가 훅에 섞이지 않게 한다
        env.removeValue(forKey: "CLAUDECODE")
        env.removeValue(forKey: "CLAUDE_CODE_ENTRYPOINT")
        p.environment = env
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        let inPipe = input.map { _ in Pipe() }
        p.standardInput = inPipe ?? FileHandle.nullDevice
        do { try p.run() } catch { return Result(status: -1, data: Data(), error: error.localizedDescription) }
        job?.attach(p)
        if job?.cancelled == true { p.terminate() }
        let box = Box()
        let group = DispatchGroup()
        group.enter()
        Blocking.thread {
            box.data = err.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        if let inPipe, let input {
            // 큰 패치도 막히지 않게 따로 쓴다
            group.enter()
            Blocking.thread {
                try? inPipe.fileHandleForWriting.write(contentsOf: input)
                try? inPipe.fileHandleForWriting.close()
                group.leave()
            }
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        p.waitUntilExit()
        let message = String(decoding: box.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return Result(status: p.terminationStatus, data: data, error: message)
    }

    static func background(_ dir: String, _ args: [String], input: Data? = nil, user: [String: String]? = nil,
                           job: Job? = nil) async -> Result {
        await Blocking.run(alone: job != nil) { run(dir, args, input: input, user: user, job: job) }
    }
}

// MARK: - 모델

struct GitChange: Identifiable, Hashable {
    enum Area: String, CaseIterable { case staged, unstaged, untracked, commit }
    let area: Area
    let path: String
    var orig: String?
    /// M 수정 · A 추가 · D 삭제 · R 이름 변경 · C 복사 · U 충돌 · ? 추적 안 함
    let code: String
    var id: String { area.rawValue + "|" + path }
    var name: String { (path as NSString).lastPathComponent }
    var folder: String { (path as NSString).deletingLastPathComponent }
}

struct GitBranch: Identifiable, Hashable {
    let ref: String
    let name: String
    let hash: String
    let upstream: String
    let ahead: Int
    let behind: Int
    /// 추적하던 원격 브랜치가 지워짐
    let gone: Bool
    let current: Bool
    let remote: Bool
    let date: Date
    let subject: String
    var id: String { ref }
}

struct GitCommit: Identifiable, Hashable {
    let hash: String
    let parents: [String]
    let author: String
    let date: Date
    let refs: [String]
    let subject: String
    var id: String { hash }
    var short: String { String(hash.prefix(7)) }
}

/// 그래프 한 줄의 선분. y 는 줄 안의 위치 (0 위 · 0.5 가운데 점 · 1 아래), x 는 가지(열) 번호
struct GraphSeg: Hashable {
    let x1: Int, y1: Double, x2: Int, y2: Double, color: Int
}

struct GraphRow: Hashable {
    let col: Int
    let segs: [GraphSeg]
}

enum GitGraph {
    /// 커밋(위상 정렬, 새것부터)마다 점의 열과 위·아래로 이어지는 선을 계산한다.
    /// 열마다 "다음에 올 커밋"을 기억해 두고, 그 커밋이 나오면 그 열들을 점으로 모은다
    /// pinned: 현재 브랜치(HEAD)에서 첫 부모만 따라간 커밋들. 이 줄은 항상 0번 열에 두고,
    ///         그 줄이 끝날 때까지 다른 가지는 0번 열을 쓰지 않는다
    static func layout(_ commits: [GitCommit], pinned: Set<String> = []) -> (rows: [GraphRow], width: Int) {
        var lanes: [String?] = pinned.isEmpty ? [] : [nil]
        var rows: [GraphRow] = []
        var width = 1
        var remaining = commits.filter { pinned.contains($0.hash) }.count
        /// 빈 열 (0번 열을 비워 둬야 하면 1번부터)
        func free(_ l: [String?], skipZero: Bool) -> Int {
            let start = skipZero ? 1 : 0
            if start < l.count, let i = (start..<l.count).first(where: { l[$0] == nil }) { return i }
            return max(l.count, start)
        }
        for c in commits {
            let before = lanes
            let col: Int
            if pinned.contains(c.hash) {
                col = 0
                remaining -= 1
            } else if let i = before.firstIndex(of: c.hash), !(remaining > 0 && i == 0) {
                col = i
            } else {
                col = free(before, skipZero: remaining > 0)
            }
            var segs: [GraphSeg] = []
            for (i, h) in before.enumerated() {
                guard let h else { continue }
                if h == c.hash {
                    segs.append(GraphSeg(x1: i, y1: 0, x2: col, y2: 0.5, color: i))
                } else {
                    segs.append(GraphSeg(x1: i, y1: 0, x2: i, y2: 1, color: i))
                }
            }
            var next = before
            while next.count <= col { next.append(nil) }
            for i in next.indices where next[i] == c.hash { next[i] = nil }
            if let first = c.parents.first {
                next[col] = first
                segs.append(GraphSeg(x1: col, y1: 0.5, x2: col, y2: 1, color: col))
                for p in c.parents.dropFirst() {
                    let k: Int
                    if let existing = next.firstIndex(of: p) {
                        k = existing
                    } else {
                        k = free(next, skipZero: remaining > 0)
                        while next.count <= k { next.append(nil) }
                        next[k] = p
                    }
                    segs.append(GraphSeg(x1: col, y1: 0.5, x2: k, y2: 1, color: k))
                }
            }
            while next.count > (remaining > 0 ? 1 : 0), let last = next.last, last == nil { next.removeLast() }
            width = max(width, before.count, next.count, col + 1)
            rows.append(GraphRow(col: col, segs: segs))
            lanes = next
        }
        return (rows, width)
    }

    static let palette: [Color] = [.blue, .green, .orange, .purple, .pink, .teal, .red, .yellow, .indigo, .mint, .cyan, .brown]
    static func color(_ i: Int) -> Color { palette[i % palette.count] }
}

// MARK: - 저장소 상태

/// 끝나지 않은 병합·rebase·cherry-pick·revert
struct GitPending: Equatable {
    enum Kind { case merge, rebase, cherryPick, revert }
    let kind: Kind
    /// git 이 준비해 둔 커밋 메시지 (MERGE_MSG)
    let message: String?

    var title: String {
        switch kind {
        case .merge: return "병합"
        case .rebase: return "rebase"
        case .cherryPick: return "cherry-pick"
        case .revert: return "revert"
        }
    }
    var command: String {
        switch kind {
        case .merge: return "merge"
        case .rebase: return "rebase"
        case .cherryPick: return "cherry-pick"
        case .revert: return "revert"
        }
    }

    static func detect(gitDir: String) -> GitPending? {
        let fm = FileManager.default
        func has(_ name: String) -> Bool { fm.fileExists(atPath: (gitDir as NSString).appendingPathComponent(name)) }
        let kind: Kind
        if has("rebase-merge") || has("rebase-apply") { kind = .rebase }
        else if has("MERGE_HEAD") { kind = .merge }
        else if has("CHERRY_PICK_HEAD") { kind = .cherryPick }
        else if has("REVERT_HEAD") { kind = .revert }
        else { return nil }
        // 주석(#) 줄은 커밋할 때 지워지므로 미리 빼 둔다
        let raw = try? String(contentsOfFile: (gitDir as NSString).appendingPathComponent("MERGE_MSG"), encoding: .utf8)
        let msg = raw?.split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.hasPrefix("#") }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return GitPending(kind: kind, message: kind == .rebase || msg?.isEmpty != false ? nil : msg)
    }
}

/// 로그에 보여 줄 범위
enum GitLogScope: String, CaseIterable {
    case local, current, all
    var title: String {
        switch self {
        case .local: return "로컬"
        case .current: return "현재 브랜치"
        case .all: return "전체"
        }
    }
    var help: String {
        switch self {
        case .local: return "로컬 브랜치 전부와 그 브랜치들이 추적하는 원격 브랜치, 태그"
        case .current: return "현재 브랜치와 그 원격 브랜치에서 닿는 커밋만"
        case .all: return "원격 브랜치까지 모두"
        }
    }
}

@MainActor
final class GitRepo: ObservableObject {
    let dir: String
    @Published private(set) var root: String?
    @Published private(set) var loaded = false
    @Published private(set) var branch = ""
    @Published private(set) var headHash: String?
    @Published private(set) var changes: [GitChange] = []
    @Published private(set) var branches: [GitBranch] = []
    @Published private(set) var commits: [GitCommit] = []
    @Published private(set) var graph: [GraphRow] = []
    @Published private(set) var graphWidth = 1
    /// 다시 읽을 때마다 늘어난다 (보고 있는 diff 를 새로 읽는 신호)
    @Published private(set) var version = 0
    @Published private(set) var busy = false
    @Published var message: String?
    @Published private(set) var scope: GitLogScope = .all
    /// 커밋 메시지 입력 (저장소마다 남겨 두어 탭을 오가도 유지)
    @Published var draft = ""
    /// 오래 걸리는 작업 이름 (가져오는 중… 등). 있으면 멈춤 단추를 보여 준다
    @Published private(set) var operation: String?
    /// 잘 끝난 작업 알림 (잠깐 보였다 사라짐)
    @Published var notice: String?
    /// 병합·rebase 등이 진행 중이면 그 상태
    @Published private(set) var pending: GitPending?
    private var job: GitRun.Job?
    private var noticeTask: Task<Void, Never>?
    private var scopeLoaded = false
    private(set) var logLimit = 400
    private var lastRefresh = Date.distantPast

    init(dir: String) { self.dir = dir }

    var remoteNames: Set<String> { Set(branches.filter(\.remote).map(\.name)) }

    func refresh(force: Bool = true) async {
        if !force, Date().timeIntervalSince(lastRefresh) < 2 { return }
        lastRefresh = Date()
        let top = await GitRun.background(dir, ["rev-parse", "--show-toplevel"])
        guard top.ok else {
            root = nil
            loaded = true
            return
        }
        let r = top.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // 저장소마다 고른 범위를 기억한다
        if !scopeLoaded {
            scopeLoaded = true
            if let v = UserDefaults.standard.string(forKey: "gitLogScope|" + r), let s = GitLogScope(rawValue: v) { scope = s }
        }
        async let st = GitRun.background(r, ["status", "--porcelain=v1", "-z", "--untracked-files=all"])
        async let hd = GitRun.background(r, ["rev-parse", "--abbrev-ref", "HEAD"])
        async let hh = GitRun.background(r, ["rev-parse", "--verify", "-q", "HEAD"])
        async let br = GitRun.background(r, [
            "for-each-ref", "--sort=-committerdate",
            "--format=%(HEAD)%1f%(refname)%1f%(refname:short)%1f%(objectname)%1f%(upstream:short)%1f"
                + "%(upstream:track,nobracket)%1f%(committerdate:unix)%1f%(contents:subject)",
            "refs/heads", "refs/remotes",
        ])
        async let gd = GitRun.background(r, ["rev-parse", "--absolute-git-dir"])
        let (s, h, hash, b, g) = await (st, hd, hh, br, gd)
        let branchList = Self.parseBranches(b.text)
        pending = g.ok ? GitPending.detect(gitDir: g.text.trimmingCharacters(in: .whitespacesAndNewlines)) : nil
        // 병합 충돌을 풀고 커밋할 때 git 이 준비해 둔 메시지를 채워 준다
        if let p = pending, draft.isEmpty, let m = p.message { draft = m }
        let l = await GitRun.background(r, logArgs(branchList))

        root = r
        let head = h.text.trimmingCharacters(in: .whitespacesAndNewlines)
        headHash = hash.ok ? hash.text.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        branch = head == "HEAD" ? "(" + (headHash?.prefix(7) ?? "?") + ")" : head
        changes = Self.parseStatus(s.data)
        branches = branchList
        let list = l.ok ? Self.parseLog(l.text) : []
        if list != commits {
            commits = list
            // 현재 브랜치의 첫 부모 줄을 그래프 맨 왼쪽에 고정한다
            var pinned = Set<String>()
            let byHash = Dictionary(list.map { ($0.hash, $0) }, uniquingKeysWith: { a, _ in a })
            var cur = headHash
            while let h = cur, let c = byHash[h], !pinned.contains(h) {
                pinned.insert(h)
                cur = c.parents.first
            }
            let g = GitGraph.layout(list, pinned: pinned)
            graph = g.rows
            graphWidth = g.width
        }
        loaded = true
        version += 1
    }

    private func logArgs(_ branches: [GitBranch]) -> [String] {
        var a = ["log", "--topo-order", "-n", String(logLimit), "--format=%H%x1f%P%x1f%an%x1f%at%x1f%D%x1f%s%x1e"]
        let remotes = Set(branches.filter(\.remote).map(\.name))
        func upstreams(_ list: [GitBranch]) -> [String] {
            list.filter { !$0.remote && remotes.contains($0.upstream) }.map { "refs/remotes/" + $0.upstream }
        }
        switch scope {
        case .all: a += ["--exclude=refs/stash", "--all"]
        case .local: a += ["--branches", "--tags", "HEAD"] + upstreams(branches)
        case .current: a += ["HEAD"] + upstreams(branches.filter(\.current))
        }
        return a + ["--"]
    }

    func setScope(_ s: GitLogScope) async {
        guard s != scope else { return }
        scope = s
        // 시험 인스턴스는 설치된 앱과 설정을 같이 쓰므로 저장하지 않는다
        if let r = root, !Paths.isTest { UserDefaults.standard.set(s.rawValue, forKey: "gitLogScope|" + r) }
        await refresh()
    }

    func loadMore() async {
        logLimit += 400
        await refresh()
    }

    // MARK: 스테이지

    func stage(_ c: GitChange) async { await stage([c]) }
    func unstage(_ c: GitChange) async { await unstage([c]) }

    /// 고른 파일들만 스테이지한다 (폴더를 통째로 add 하면 그 안의 다른 영역 파일까지 올라가서)
    func stage(_ list: [GitChange]) async {
        guard !list.isEmpty else { return }
        await mutate(["add", "--"] + list.map(\.path))
    }

    func unstage(_ list: [GitChange]) async {
        guard !list.isEmpty else { return }
        let paths = list.flatMap { [$0.path] + ($0.orig.map { [$0] } ?? []) }
        // 첫 커밋 전에는 HEAD 가 없어 restore 를 쓸 수 없다
        await mutate(headHash == nil ? ["rm", "--cached", "-q", "--"] + paths : ["restore", "--staged", "--"] + paths)
    }

    /// git 으로 저장소를 바꾸고 다시 읽는다. 실패하면 git 의 말을 그대로 보여 준다.
    /// label: 오래 걸릴 수 있는 작업이면 그 이름 (멈춤 단추를 보여 줌), done: 잘 끝났을 때 알림
    @discardableResult
    private func mutate(_ args: [String], input: Data? = nil, user: Bool = false, label: String? = nil,
                        done: String? = nil, fail: ((GitRun.Result) -> String?)? = nil) async -> Bool {
        guard let r = root, !busy else { return false }
        busy = true
        operation = label
        let j = GitRun.Job()
        job = j
        let res = await GitRun.background(r, args, input: input, user: user ? AppModel.shared.toolEnvironment : nil, job: j)
        job = nil
        operation = nil
        if j.cancelled {
            message = "멈췄어요"
        } else if !res.ok {
            notice = nil
            let text = [res.error, res.text.trimmingCharacters(in: .whitespacesAndNewlines)].filter { !$0.isEmpty }.joined(separator: "\n")
            message = fail?(res) ?? (text.isEmpty ? "git \(args.first ?? "") 실패" : text)
        } else if let done {
            show(done)
        }
        busy = false
        await refresh()
        // 상태 막대의 변경 수도 바로 맞춘다
        AppModel.shared.refreshGit(dir: dir, force: true)
        return res.ok && !j.cancelled
    }

    /// 진행 중인 fetch·push 등을 멈춘다
    func cancel() { job?.cancel() }

    private func show(_ text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if !Task.isCancelled { self?.notice = nil }
        }
    }

    // MARK: 코드 블록 단위 스테이지

    enum HunkAction { case stage, unstage, discard }

    /// diff 의 코드 블록 하나만 스테이지·스테이지 취소·되돌리기 한다.
    /// 고른 블록만으로 패치를 다시 만들어 git apply 로 넣는다 (Sourcetree 와 같은 방식)
    /// lines: 블록 안에서 고른 줄만 (Sourcetree 의 줄 단위 스테이지)
    func apply(_ d: ParsedDiff, hunk: Int, lines: Set<Int>? = nil, _ action: HunkAction) async {
        let patch: Data?
        do {
            patch = try d.patch(hunk: hunk, lines: lines, reverse: action != .stage)
        } catch {
            message = "파일 끝에 줄바꿈이 없는 줄이 섞여 있어 고른 줄만 따로 적용할 수 없어요. 마지막 줄을 함께 고르거나 블록 전체로 하세요."
            return
        }
        guard let patch else { return }
        let args: [String]
        switch action {
        case .stage: args = ["apply", "--cached", "--whitespace=nowarn", "-"]
        case .unstage: args = ["apply", "--cached", "-R", "--whitespace=nowarn", "-"]
        case .discard: args = ["apply", "-R", "--whitespace=nowarn", "-"]
        }
        await mutate(args, input: patch) { res in
            // 보고 있던 diff 와 파일이 그새 달라졌으면 패치가 맞지 않는다
            res.error.contains("does not apply") || res.error.contains("patch failed")
                ? "파일이 그사이 바뀌어 이 블록을 적용하지 못했어요. 다시 읽은 diff 로 해 보세요.\n" + res.error : nil
        }
    }

    // MARK: 변경 버리기

    /// 작업 폴더의 변경을 버린다 (스테이지한 내용은 그대로). 추적하지 않는 파일은 휴지통으로 옮긴다
    func discard(_ list: [GitChange]) async {
        guard let r = root else { return }
        let tracked = list.filter { $0.area == .unstaged && $0.code != "U" }
        let untracked = list.filter { $0.area == .untracked }
        var failed: [String] = []
        for c in untracked {
            let url = URL(fileURLWithPath: r).appendingPathComponent(c.path)
            do { try FileManager.default.trashItem(at: url, resultingItemURL: nil) } catch { failed.append(c.path) }
        }
        if !tracked.isEmpty {
            await mutate(["checkout", "--"] + tracked.map(\.path))
        } else {
            await refresh()
            AppModel.shared.refreshGit(dir: dir, force: true)
        }
        if !failed.isEmpty { message = "휴지통으로 옮기지 못했어요: " + failed.joined(separator: ", ") }
    }

    // MARK: 커밋

    var stagedCount: Int { changes.filter { $0.area == .staged }.count }
    var conflictCount: Int { changes.filter { $0.code == "U" }.count }

    /// 스테이지한 변경을 draft 메시지로 커밋한다 (커밋 훅도 사용자 셸 환경으로 돈다)
    func commit() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let ok = await mutate(["commit", "--cleanup=strip", "-F", "-"], input: Data((text + "\n").utf8), user: true,
                              label: "커밋하는 중…") { res in
            let all = res.error + res.text
            if all.contains("Please tell me who you are") || all.contains("user.email") {
                return "커밋에 쓸 이름·이메일이 없어요. 터미널에서 git config --global user.name / user.email 을 설정하세요.\n" + res.error
            }
            return nil
        }
        if ok {
            draft = ""
            show("커밋했어요")
        }
    }

    // MARK: 원격

    var current: GitBranch? { branches.first { $0.current && !$0.remote } }
    var remotes: [String] { Array(Set(branches.filter(\.remote).compactMap { $0.name.split(separator: "/").first.map(String.init) })).sorted() }

    func fetch() async {
        await mutate(["fetch", "--all", "--prune"], user: true, label: "가져오는 중…", done: "가져왔어요")
    }

    enum PullMode: String { case config, merge, rebase, ffOnly }

    func pull(_ mode: PullMode = .config) async {
        var args = ["pull"]
        switch mode {
        case .config: break
        case .merge: args.append("--no-rebase")
        // 커밋하지 않은 변경은 잠시 치워 두었다가 받은 뒤 되돌려 놓는다 (rebase 는 깨끗한 작업 폴더가 필요해서)
        case .rebase: args += ["--rebase", "--autostash"]
        case .ffOnly: args.append("--ff-only")
        }
        await mutate(args, user: true, label: "받는 중…", done: "받아 왔어요") { res in
            let all = res.error + "\n" + res.text
            if all.contains("divergent branches") || all.contains("Need to specify how to reconcile") {
                return "로컬과 원격에 서로 다른 커밋이 있어요. Pull 메뉴에서 병합 또는 rebase 를 골라 받으세요."
            }
            if all.contains("would be overwritten") {
                return "받아 올 내용이 커밋하지 않은 변경과 겹쳐요. 먼저 커밋하거나 변경을 정리하세요.\n" + res.error
            }
            if all.contains("CONFLICT") {
                return "충돌이 났어요. 충돌(U) 파일을 고쳐 스테이지한 뒤 커밋하세요 (rebase 중이면 '계속'). 그만두려면 '취소'를 누르세요."
            }
            return nil
        }
    }

    /// 현재 브랜치를 올린다. 추적하는 원격 브랜치가 없으면 같은 이름으로 만들고 추적한다
    func push(remote: String? = nil) async {
        guard let b = current else { return }
        var args = ["push"]
        if b.upstream.isEmpty || b.gone {
            guard let r = remote ?? remotes.first else { message = "원격 저장소(remote)가 없어요"; return }
            args += ["-u", r, "HEAD:refs/heads/" + b.name]
        }
        await mutate(args, user: true, label: "올리는 중…", done: "올렸어요") { res in
            let all = res.error + res.text
            if all.contains("[rejected]") || all.contains("non-fast-forward") || all.contains("fetch first") {
                return "원격에 내 쪽에 없는 커밋이 있어 올리지 못했어요. 먼저 Pull 하세요."
            }
            return nil
        }
    }

    /// 진행 중인 병합·rebase 등을 그만두거나 이어 간다
    func resolvePending(continue go: Bool) async {
        guard let p = pending else { return }
        let ok = await mutate([p.command, go ? "--continue" : "--abort"], user: true, label: go ? "이어서 하는 중…" : "취소하는 중…",
                              done: go ? "\(p.title) 작업을 마쳤어요" : "\(p.title) 작업을 취소했어요") { res in
            (res.error + res.text).contains("CONFLICT")
                ? "다음 커밋에서 또 충돌이 났어요. 충돌(U) 파일을 고쳐 스테이지한 뒤 다시 '계속'을 누르세요." : nil
        }
        if ok, !go { draft = "" }
    }

    // MARK: diff

    func diff(_ c: GitChange, commit: String? = nil) async -> String {
        String(decoding: await rawDiff(c, commit: commit), as: UTF8.self)
    }

    /// 패치로 다시 쓸 수 있게 사용자 설정(외부 diff·textconv·접두어·문맥 줄 수)에 흔들리지 않는 diff 를 받는다
    func rawDiff(_ c: GitChange, commit: String? = nil) async -> Data {
        guard let r = root else { return Data() }
        let paths = (c.orig.map { [$0] } ?? []) + [c.path]
        let common = ["--no-ext-diff", "--no-textconv", "-U3", "--src-prefix=a/", "--dst-prefix=b/"]
        let args: [String]
        switch c.area {
        case .staged: args = ["diff", "--cached", "-M"] + common + ["--"] + paths
        case .unstaged: args = ["diff"] + common + ["--"] + paths
        case .untracked: args = ["diff", "--no-index"] + common + ["--", "/dev/null", c.path]
        case .commit:
            guard let commit else { return Data() }
            args = ["show", "--format=", "-m", "--first-parent", "-M"] + common + [commit, "--"] + paths
        }
        return await GitRun.background(r, args).data
    }

    func files(of hash: String) async -> [GitChange] {
        guard let r = root else { return [] }
        let res = await GitRun.background(r, ["show", "--format=", "--name-status", "-z", "-m", "--first-parent", "-M", hash])
        let t = res.text.components(separatedBy: "\0")
        var out: [GitChange] = []
        var i = 0
        while i < t.count {
            let code = t[i].trimmingCharacters(in: .whitespacesAndNewlines)
            i += 1
            guard let f = code.first, "ACDMRTUX".contains(f) else { continue }
            if f == "R" || f == "C" {
                guard i + 1 < t.count else { break }
                out.append(GitChange(area: .commit, path: t[i + 1], orig: t[i], code: String(f)))
                i += 2
            } else {
                guard i < t.count else { break }
                out.append(GitChange(area: .commit, path: t[i], code: String(f)))
                i += 1
            }
        }
        return out
    }

    func message(of hash: String) async -> String {
        guard let r = root else { return "" }
        return await GitRun.background(r, ["show", "-s", "--format=%B", hash]).text
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: 출력 해석

    static func parseStatus(_ data: Data) -> [GitChange] {
        let parts = String(decoding: data, as: UTF8.self).components(separatedBy: "\0")
        var staged: [GitChange] = [], unstaged: [GitChange] = [], untracked: [GitChange] = []
        var i = 0
        while i < parts.count {
            let e = parts[i]
            i += 1
            guard e.count >= 4 else { continue }
            let x = e[e.startIndex], y = e[e.index(after: e.startIndex)]
            let path = String(e.dropFirst(3))
            var orig: String?
            // 이름이 바뀐 항목은 다음 칸에 원래 이름이 온다
            if "RC".contains(x) || "RC".contains(y) {
                orig = i < parts.count ? parts[i] : nil
                i += 1
            }
            if x == "?" { untracked.append(GitChange(area: .untracked, path: path, code: "?")); continue }
            if x == "!" { continue }
            if x == "U" || y == "U" || (x == y && (x == "A" || x == "D")) {
                unstaged.append(GitChange(area: .unstaged, path: path, code: "U"))
                continue
            }
            if x != " " { staged.append(GitChange(area: .staged, path: path, orig: orig, code: String(x))) }
            if y != " " { unstaged.append(GitChange(area: .unstaged, path: path, code: String(y))) }
        }
        let byPath: (GitChange, GitChange) -> Bool = { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return staged.sorted(by: byPath) + unstaged.sorted(by: byPath) + untracked.sorted(by: byPath)
    }

    static func parseBranches(_ text: String) -> [GitBranch] {
        var out: [GitBranch] = []
        for line in text.split(separator: "\n") {
            let f = line.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 8, !f[1].hasSuffix("/HEAD") else { continue }
            let track = f[5]
            func count(_ word: String) -> Int {
                guard let r = track.range(of: word + " ") else { return 0 }
                return Int(track[r.upperBound...].prefix { $0.isNumber }) ?? 0
            }
            out.append(GitBranch(
                ref: f[1], name: f[2], hash: f[3], upstream: f[4],
                ahead: count("ahead"), behind: count("behind"), gone: track == "gone",
                current: f[0] == "*", remote: f[1].hasPrefix("refs/remotes/"),
                date: Date(timeIntervalSince1970: Double(f[6]) ?? 0),
                subject: f[7...].joined(separator: " ")))
        }
        return out
    }

    static func parseLog(_ text: String) -> [GitCommit] {
        text.split(separator: "\u{1e}").compactMap { rec in
            let f = rec.trimmingCharacters(in: .newlines).split(separator: "\u{1f}", omittingEmptySubsequences: false)
                .map(String.init)
            guard f.count >= 6, !f[0].isEmpty else { return nil }
            return GitCommit(
                hash: f[0], parents: f[1].split(separator: " ").map(String.init), author: f[2],
                date: Date(timeIntervalSince1970: Double(f[3]) ?? 0),
                refs: f[4].isEmpty ? [] : f[4].components(separatedBy: ", "),
                subject: f[5...].joined(separator: " "))
        }
    }
}

// MARK: - diff 표시

struct DiffLine: Identifiable {
    enum Kind { case meta, hunk, add, del, ctx }
    let id: Int
    let kind: Kind
    let old: Int?
    let new: Int?
    let text: String
    /// 속한 코드 블록 번호 (머리글 줄은 nil)
    var hunk: Int?
    /// 블록 안에서 몇 번째 줄인지 (블록 머리 다음 줄이 0). 줄 단위 스테이지에 쓴다
    var pos: Int?
    /// 고를 수 있는 줄 (추가·삭제)
    var isChange: Bool { kind == .add || kind == .del }
}

struct ParsedDiff {
    var lines: [DiffLine] = []
    var truncated = false
    /// 가장 긴 줄의 표시 폭 (한글 등은 두 칸으로 센다)
    var columns = 0
    /// 패치를 다시 만들 때 쓰는 원본 바이트: 파일 머리글과 코드 블록들 (줄 끝 \n 포함)
    private var header = Data()
    private var hunks: [Data] = []
    /// 블록마다 머리 줄을 뺀 본문 줄들 (줄 끝 \n 포함)과 시작 줄 번호
    private var bodies: [[Data]] = []
    private var starts: [(old: Int, new: Int)] = []
    /// 새로 읽을 때마다 바뀐다 (고른 줄을 비우는 신호)
    let stamp = UUID()
    private var files = 0
    /// 블록 단위로 나눠 적용할 수 없는 diff (새 파일·삭제·이름 변경·권한 변경·바이너리·충돌)
    private var whole = false

    static let maxLines = 20000

    init() {}

    init(_ text: String) { self.init(Data(text.utf8)) }

    /// 바이트 그대로 줄을 나눈다 (CRLF·UTF-8 이 아닌 파일도 패치를 깨뜨리지 않게)
    init(_ data: Data) {
        var raws = data.split(separator: 0x0A, omittingEmptySubsequences: false)
        if raws.last?.isEmpty == true { raws.removeLast() }
        var old = 0, new = 0, inHunk = false
        let markers = ["new file mode", "deleted file mode", "rename from", "copy from", "old mode", "Binary files",
                       "GIT binary patch", "similarity index"]
        for raw in raws {
            var s = String(decoding: raw, as: UTF8.self)
            if s.hasSuffix("\r") { s.removeLast() }
            let bytes = Data(raw) + Data([0x0A])
            if s.hasPrefix("diff --git") || s.hasPrefix("diff --cc") || s.hasPrefix("diff --combined") {
                inHunk = false
                files += 1
                if !s.hasPrefix("diff --git") { whole = true }
                header = bytes
                continue
            }
            if s.hasPrefix("@@") {
                inHunk = true
                if s.hasPrefix("@@@") { whole = true }
                hunks.append(bytes)
                bodies.append([])
                // @@ -12,5 +12,7 @@ 함수 이름
                let parts = s.split(separator: " ")
                if parts.count > 2 {
                    old = Int(parts[1].dropFirst().split(separator: ",").first ?? "") ?? 0
                    new = Int(parts[2].dropFirst().split(separator: ",").first ?? "") ?? 0
                }
                starts.append((old, new))
                if lines.count < Self.maxLines { append(.hunk, nil, nil, s) }
                continue
            }
            guard inHunk else {
                if markers.contains(where: { s.hasPrefix($0) }) { whole = true }
                // 패치 머리글은 파일 이름 줄만 쓴다 (index 줄의 해시는 필요 없음)
                if s.hasPrefix("--- ") || s.hasPrefix("+++ ") { header += bytes }
                // 파일 머리글 중 알아 둘 만한 것만 보여 준다 (새 파일·삭제·이름 변경·바이너리)
                let skip = ["index ", "--- ", "+++ "]
                if !s.isEmpty, !skip.contains(where: { s.hasPrefix($0) }), lines.count < Self.maxLines {
                    append(.meta, nil, nil, s)
                }
                continue
            }
            hunks[hunks.count - 1] += bytes
            bodies[bodies.count - 1].append(bytes)
            guard lines.count < Self.maxLines else { truncated = true; continue }
            let shown = s.replacingOccurrences(of: "\t", with: "    ")
            switch s.first {
            case "+": append(.add, nil, new, shown); new += 1
            case "-": append(.del, old, nil, shown); old += 1
            case "\\": append(.meta, nil, nil, shown)
            default: append(.ctx, old, new, shown); old += 1; new += 1
            }
        }
    }

    private mutating func append(_ kind: DiffLine.Kind, _ old: Int?, _ new: Int?, _ text: String) {
        let h = kind == .hunk || !hunks.isEmpty ? hunks.count - 1 : nil
        let pos = kind == .hunk || h == nil ? nil : bodies[h!].count - 1
        lines.append(DiffLine(id: lines.count, kind: kind, old: old, new: new, text: text,
                              hunk: kind == .meta && h == nil ? nil : h, pos: pos))
        let w = text.unicodeScalars.reduce(0) { $0 + ($1.value >= 0x1100 ? 2 : 1) }
        columns = max(columns, w)
    }

    /// 코드 블록마다 따로 스테이지할 수 있는지
    var splittable: Bool { files == 1 && !whole && !truncated && !hunks.isEmpty }

    /// 블록 하나만 담은 패치 (git apply 로 넣을 수 있는 형태).
    /// lines 를 주면 그 줄(블록 안 위치)만 반영한 패치를 만든다. 고르지 않은 줄은
    ///  - 그대로 적용(스테이지): 추가 줄은 빼고, 삭제 줄은 문맥 줄로 바꾼다
    ///  - 거꾸로 적용(reverse: 스테이지 취소·되돌리기): 추가 줄은 문맥 줄로 바꾸고, 삭제 줄은 뺀다
    /// 그리고 블록 머리의 줄 수를 다시 센다
    struct NoNewlineError: Error {}

    func patch(hunk i: Int, lines sel: Set<Int>? = nil, reverse: Bool = false) throws -> Data? {
        guard splittable, hunks.indices.contains(i) else { return nil }
        guard let sel else { return header + hunks[i] }
        var body = Data()
        var oldN = 0, newN = 0, changed = false
        func context(_ raw: Data) -> Data { Data([0x20]) + raw.dropFirst() }
        // 줄과 그 뒤에 붙은 "\ No newline at end of file" 표시를 한 덩어리로 다룬다
        var units: [(raw: Data, marker: Data?, pos: Int)] = []
        for (k, raw) in bodies[i].enumerated() {
            if raw.first == UInt8(ascii: "\\"), !units.isEmpty { units[units.count - 1].marker = raw } else { units.append((raw, nil, k)) }
        }
        func emit(_ u: (raw: Data, marker: Data?, pos: Int), as line: Data, old: Bool, new: Bool) {
            body += line + (u.marker ?? Data())
            if old { oldN += 1 }
            if new { newN += 1 }
        }
        // 삭제 줄 묶음 + 추가 줄 묶음을 하나의 바뀐 덩어리로 보고 처리한다
        var k = 0
        while k < units.count {
            let first = units[k].raw.first
            guard first == UInt8(ascii: "-") || first == UInt8(ascii: "+") else {
                emit(units[k], as: units[k].raw, old: true, new: true)
                k += 1
                continue
            }
            var dels: [(raw: Data, marker: Data?, pos: Int)] = [], adds: [(raw: Data, marker: Data?, pos: Int)] = []
            while k < units.count, units[k].raw.first == UInt8(ascii: "-") { dels.append(units[k]); k += 1 }
            while k < units.count, units[k].raw.first == UInt8(ascii: "+") { adds.append(units[k]); k += 1 }
            if !reverse {
                // 스테이지: 고르지 않은 삭제 줄은 남기고(문맥), 고르지 않은 추가 줄은 뺀다.
                // 고른 추가 줄은 마지막으로 고른 삭제 줄 바로 뒤에 둔다 (줄 4 를 A 로 바꾸면 A 가 줄 4 자리에 오게)
                let cut = (dels.lastIndex { sel.contains($0.pos) }).map { $0 + 1 } ?? 0
                for d in dels[..<cut] {
                    if sel.contains(d.pos) { emit(d, as: d.raw, old: true, new: false); changed = true }
                    else { emit(d, as: context(d.raw), old: true, new: true) }
                }
                for a in adds where sel.contains(a.pos) { emit(a, as: a.raw, old: false, new: true); changed = true }
                for d in dels[cut...] { emit(d, as: context(d.raw), old: true, new: true) }
            } else {
                // 스테이지 취소·되돌리기: 고르지 않은 추가 줄은 남기고(문맥), 고르지 않은 삭제 줄은 뺀다
                for d in dels where sel.contains(d.pos) { emit(d, as: d.raw, old: true, new: false); changed = true }
                for a in adds {
                    if sel.contains(a.pos) { emit(a, as: a.raw, old: false, new: true); changed = true }
                    else { emit(a, as: context(a.raw), old: true, new: true) }
                }
            }
        }
        guard changed else { return nil }
        // "파일 끝 줄바꿈 없음" 표시는 옛 파일(삭제·문맥 줄) 또는 새 파일(추가·문맥 줄)의 마지막 줄에만 붙을 수 있다.
        // 그 뒤에 같은 쪽 줄이 또 오면 git 이 줄을 이어 붙여 내용이 깨지므로 막는다
        let kinds = body.split(separator: 0x0A).map { $0.first ?? 0x20 }
        let minus = UInt8(ascii: "-"), plus = UInt8(ascii: "+"), mark = UInt8(ascii: "\\")
        for (m, k) in kinds.enumerated() where k == mark && m > 0 {
            let t = kinds[m - 1]
            let rest = kinds[(m + 1)...].filter { $0 != mark }
            let broken = t == minus ? rest.contains { $0 != plus } : t == plus ? rest.contains { $0 != minus } : !rest.isEmpty
            if broken { throw NoNewlineError() }
        }
        let head = "@@ -\(starts[i].old),\(oldN) +\(starts[i].new),\(newN) @@\n"
        return header + Data(head.utf8) + body
    }
}

/// diff 의 코드 블록 머리 줄에 붙는 단추 (스테이지·스테이지 취소·되돌리기).
/// run(블록 번호, 할 일, 고른 줄의 블록 안 위치 — 없으면 블록 전체)
struct HunkActions {
    let area: GitChange.Area
    let run: (Int, GitRepo.HunkAction, Set<Int>?) -> Void
}

struct DiffView: View {
    let diff: ParsedDiff
    let placeholder: String
    var actions: HunkActions? = nil
    /// 고른 줄 (DiffLine.id). 한 블록 안에서만 고른다
    @State private var selected: Set<Int> = []
    /// ⇧클릭·끌기의 기준 줄
    @State private var anchor: Int?
    @State private var dragStart: Int?

    private static let charWidth: CGFloat = 7.3
    private static let gutter: CGFloat = 44

    /// 줄을 골라 스테이지할 수 있는 화면인지 (변경 탭의 블록으로 나눌 수 있는 diff)
    private var selectable: Bool { actions != nil && diff.splittable && actions?.area != .untracked }

    private func height(_ l: DiffLine) -> CGFloat { l.kind == .hunk && selectable ? 24 : 18 }

    var body: some View {
        if diff.lines.isEmpty {
            Text(placeholder)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            GeometryReader { geo in
                let width = max(geo.size.width, Self.gutter * 2 + 16 + CGFloat(diff.columns) * Self.charWidth)
                ScrollView([.vertical, .horizontal]) {
                    content(width)
                        // 내용이 짧아도 위에서부터 보이게 (두 방향 스크롤은 작은 내용을 가운데 둔다)
                        .frame(minWidth: geo.size.width, minHeight: geo.size.height, alignment: .topLeading)
                }
            }
            .font(.system(size: 12, design: .monospaced))
            .onChange(of: diff.stamp) { _ in
                selected = []
                anchor = nil
            }
        }
    }

    @ViewBuilder
    private func content(_ width: CGFloat) -> some View {
        let stack = LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(diff.lines) { line in
                row(line).frame(width: width, alignment: .leading)
            }
            if diff.truncated {
                Text("너무 길어서 앞 \(ParsedDiff.maxLines)줄만 보여요")
                    .foregroundStyle(.secondary)
                    .padding(8)
            }
        }
        if selectable {
            // 줄 단위로 고른다 (글자 선택 대신). 끌면 그 사이의 추가·삭제 줄을 고른다
            stack
                .coordinateSpace(name: "diff")
                .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("diff"))
                    .onChanged { v in drag(from: v.startLocation.y, to: v.location.y) }
                    .onEnded { _ in dragStart = nil })
        } else {
            stack.textSelection(.enabled)
        }
    }

    // MARK: 줄 고르기

    /// 세로 위치의 줄 (줄 높이가 정해져 있어 위에서부터 더해 찾는다)
    private func line(at y: CGFloat) -> DiffLine? {
        var top: CGFloat = 0
        for l in diff.lines {
            let h = height(l)
            if y < top + h { return l }
            top += h
        }
        return nil
    }

    private func drag(from y0: CGFloat, to y1: CGFloat) {
        guard let start = dragStart.flatMap({ id in diff.lines.first { $0.id == id } }) ?? line(at: y0) else { return }
        if dragStart == nil {
            dragStart = start.id
            anchor = start.id
        }
        guard let h = start.hunk, let end = line(at: y1) ?? diff.lines.last else { return }
        let range = min(start.id, end.id)...max(start.id, end.id)
        selected = Set(diff.lines[range].filter { $0.isChange && $0.hunk == h }.map(\.id))
    }

    /// 클릭: 한 줄 고르기 (다시 누르면 해제) · ⌘클릭: 더하거나 빼기 · ⇧클릭: 기준 줄부터 범위
    private func click(_ l: DiffLine) {
        guard l.isChange else {
            selected = []
            return
        }
        let mods = NSEvent.modifierFlags
        let sameHunk = selected.allSatisfy { id in diff.lines[id].hunk == l.hunk }
        if mods.contains(.shift), let a = anchor, diff.lines[a].hunk == l.hunk {
            let range = min(a, l.id)...max(a, l.id)
            selected = Set(diff.lines[range].filter { $0.isChange && $0.hunk == l.hunk }.map(\.id))
            return
        }
        if mods.contains(.command), sameHunk {
            if selected.contains(l.id) { selected.remove(l.id) } else { selected.insert(l.id) }
        } else {
            selected = selected == [l.id] ? [] : [l.id]
        }
        anchor = l.id
    }

    /// 이 블록에서 고른 줄의 블록 안 위치 (고른 게 없으면 nil = 블록 전체)
    private func picked(_ h: Int) -> Set<Int>? {
        let p = Set(selected.compactMap { id in diff.lines[id].hunk == h ? diff.lines[id].pos : nil })
        return p.isEmpty ? nil : p
    }

    private func copySelected() {
        let text = diff.lines.filter { selected.contains($0.id) }.map(\.text).joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func row(_ l: DiffLine) -> some View {
        let on = selected.contains(l.id)
        return HStack(spacing: 0) {
            if l.kind == .hunk, let a = actions, selectable, let h = l.hunk {
                // 블록 머리 줄의 줄 번호 칸에 단추를 둔다 (가로로 길게 스크롤해도 왼쪽에 보이게)
                hunkButtons(a, h).fixedSize().frame(minWidth: Self.gutter * 2, alignment: .leading)
            } else {
                Text(l.old.map(String.init) ?? "")
                    .frame(width: Self.gutter, alignment: .trailing)
                    .foregroundStyle(.secondary.opacity(0.7))
                Text(l.new.map(String.init) ?? "")
                    .frame(width: Self.gutter, alignment: .trailing)
                    .foregroundStyle(.secondary.opacity(0.7))
            }
            Text(l.text)
                .foregroundStyle(l.kind == .hunk || l.kind == .meta ? Color.secondary : Color.primary)
                .lineLimit(1)
                .fixedSize()
                .padding(.leading, 10)
            Spacer(minLength: 0)
        }
        .frame(height: height(l))
        .background(background(l.kind))
        .background(alignment: .leading) {
            if on {
                // 고른 줄: 진하게 칠하고 왼쪽에 막대
                ZStack(alignment: .leading) {
                    Color.accentColor.opacity(0.28)
                    Color.accentColor.frame(width: 3)
                }
            }
        }
        .contentShape(Rectangle())
        .modifier(SelectableRow(enabled: selectable && l.kind != .hunk) { click(l) })
        .contextMenu {
            if selectable, on, let h = l.hunk, let a = actions {
                let p = picked(h)
                if a.area == .staged {
                    Button("고른 줄 \(selected.count)개 스테이지 취소") { a.run(h, .unstage, p) }
                } else {
                    Button("고른 줄 \(selected.count)개 스테이지") { a.run(h, .stage, p) }
                    Button("고른 줄 \(selected.count)개 되돌리기…") { a.run(h, .discard, p) }
                }
                Divider()
                Button("고른 줄 복사") { copySelected() }
            }
        }
    }

    @ViewBuilder
    private func hunkButtons(_ a: HunkActions, _ h: Int) -> some View {
        let p = picked(h)
        let n = p.map { "줄 \($0.count)개 " } ?? ""
        HStack(spacing: 4) {
            if a.area == .staged {
                hunkButton("minus", p == nil ? "블록 내리기" : n + "내리기",
                           p == nil ? "이 코드 블록만 스테이지 취소" : "고른 줄만 스테이지 취소") { a.run(h, .unstage, p) }
            } else if a.area == .unstaged {
                hunkButton("plus", n + "스테이지", p == nil ? "이 코드 블록만 스테이지" : "고른 줄만 스테이지") { a.run(h, .stage, p) }
                hunkButton("arrow.uturn.backward", nil, p == nil ? "이 코드 블록의 변경 버리기" : "고른 줄의 변경 버리기") {
                    a.run(h, .discard, p)
                }
            }
        }
        .padding(.leading, 4)
    }

    private func hunkButton(_ icon: String, _ title: String?, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 9, weight: .bold))
                if let title { Text(title).font(.system(size: 11)) }
            }
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func background(_ k: DiffLine.Kind) -> Color {
        switch k {
        case .add: return Color.green.opacity(0.16)
        case .del: return Color.red.opacity(0.16)
        case .hunk: return Color.blue.opacity(0.10)
        case .meta: return Color.gray.opacity(0.10)
        case .ctx: return .clear
        }
    }
}

/// 줄 고르기용 클릭 (고를 수 없는 화면에서는 아무것도 붙이지 않아 글자 선택을 막지 않는다)
private struct SelectableRow: ViewModifier {
    let enabled: Bool
    let action: () -> Void
    func body(content: Content) -> some View {
        // 버튼으로 받아야 끌기(범위 선택) 제스처와 겹쳐도 클릭이 바로 들어온다
        if enabled { Button(action: action) { content }.buttonStyle(.plain) } else { content }
    }
}

// MARK: - 창

extension Notification.Name {
    /// UI 확인 도구가 git 창의 탭을 바꿀 때 쓴다 (object: 탭 이름 changes·branches·log)
    static let gitWindowTab = Notification.Name("ClaudeHubGitWindowTab")
}

/// git 창 (상태 막대의 브랜치를 누르면 열림). 본문은 세션 화면의 Git 탭과 같이 쓰는 GitRepoBody
struct GitWindowView: View {
    let dir: String
    @StateObject private var repo: GitRepo
    @State private var tab: GitTab = .changes

    init(dir: String) {
        self.dir = dir
        _repo = StateObject(wrappedValue: GitRepo(dir: dir))
    }

    var body: some View {
        GitRepoBody(repo: repo, dir: dir, tab: $tab)
            .frame(minWidth: 640, minHeight: 480)
            .background(GitWindowPlacement())
            .toolbar {
                ToolbarItem(placement: .principal) { GitTabPicker(repo: repo, tab: $tab) }
                    .hideSharedBackground()
                ToolbarItem(placement: .primaryAction) { GitRemoteBar(repo: repo) }
                ToolbarItem(placement: .primaryAction) { GitRefreshButton(repo: repo) }
            }
            .navigationTitle(((repo.root ?? dir) as NSString).lastPathComponent)
            .navigationSubtitle(repo.branch)
            .onReceive(NotificationCenter.default.publisher(for: .gitWindowTab)) { n in
                if let name = n.object as? String, let t = GitTab(rawValue: name) { tab = t }
            }
    }
}

enum GitTab: String, CaseIterable {
    case changes, branches, log
    var title: String {
        switch self {
        case .changes: return "변경"
        case .branches: return "브랜치"
        case .log: return "로그"
        }
    }
}

/// 변경 / 브랜치 / 로그 선택 (변경 수 표시)
struct GitTabPicker: View {
    @ObservedObject var repo: GitRepo
    @Binding var tab: GitTab
    /// 캡슐 모양 (세션 화면 Git 탭과 팝업 창이 같은 모양을 쓴다)
    var capsule = true

    private func title(_ t: GitTab) -> String {
        t == .changes && !repo.changes.isEmpty ? "변경 \(repo.changes.count)" : t.title
    }

    var body: some View {
        if capsule {
            HStack(spacing: 2) {
                ForEach(Array(GitTab.allCases.enumerated()), id: \.element) { i, t in
                    // 선택되지 않은 칸 사이에만 구분선
                    if i > 0 {
                        let prev = GitTab.allCases[i - 1]
                        Rectangle().fill(.separator).frame(width: 1, height: 12)
                            .opacity(prev == tab || t == tab ? 0 : 1)
                    }
                    Button { tab = t } label: {
                        Text(title(t))
                            .foregroundStyle(t == tab ? .primary : .secondary)
                            .padding(.horizontal, 12).padding(.vertical, 4)
                            .background(t == tab ? SwiftUI.Color.primary.opacity(0.14) : .clear, in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(SwiftUI.Color.primary.opacity(0.05), in: Capsule())
        } else {
            Picker("", selection: $tab) {
                ForEach(GitTab.allCases, id: \.self) { t in Text(title(t)).tag(t) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 260)
        }
    }
}

/// fetch · pull · push 단추. 진행 중이면 작업 이름과 멈춤 단추를 보여 준다
struct GitRemoteBar: View {
    @ObservedObject var repo: GitRepo
    @State private var askPush = false

    var body: some View {
        let b = repo.current
        HStack(spacing: 6) {
            if let op = repo.operation {
                ProgressView().controlSize(.small)
                Text(op).font(.caption).foregroundStyle(.secondary)
                Button { repo.cancel() } label: { Image(systemName: "stop.fill") }
                    .help("멈추기")
            }
            Button { Task { await repo.fetch() } } label: {
                Label("Fetch", systemImage: "arrow.triangle.2.circlepath")
            }
            .help("원격의 새 커밋·브랜치를 가져와요 (작업 폴더는 그대로)")
            .disabled(repo.busy || repo.remotes.isEmpty)
            Menu {
                Button("설정대로 받기") { Task { await repo.pull(.config) } }
                Button("병합으로 받기 (merge)") { Task { await repo.pull(.merge) } }
                Button("rebase 로 받기") { Task { await repo.pull(.rebase) } }
                Button("빨리 감기만 (fast-forward)") { Task { await repo.pull(.ffOnly) } }
            } label: {
                Label(b.map { $0.behind > 0 ? "Pull \($0.behind)" : "Pull" } ?? "Pull", systemImage: "arrow.down")
            } primaryAction: {
                Task { await repo.pull(.config) }
            }
            .help(pullHelp(b))
            .disabled(repo.busy || b == nil || b?.upstream.isEmpty != false || b?.gone == true)
            Button {
                if b?.upstream.isEmpty != false || b?.gone == true { askPush = true } else { Task { await repo.push() } }
            } label: {
                Label(b.map { $0.ahead > 0 ? "Push \($0.ahead)" : "Push" } ?? "Push", systemImage: "arrow.up")
            }
            .help(pushHelp(b))
            .disabled(repo.busy || b == nil || repo.remotes.isEmpty)
        }
        .labelStyle(.titleAndIcon)
        .fixedSize()
        .confirmationDialog("원격에 새 브랜치를 만들어 올릴까요?", isPresented: $askPush) {
            ForEach(repo.remotes, id: \.self) { r in
                Button("\(r)/\(b?.name ?? "") 로 올리기") { Task { await repo.push(remote: r) } }
            }
            Button("취소", role: .cancel) {}
        } message: {
            Text("\(b?.name ?? "") 브랜치가 추적하는 원격 브랜치가 없어요. 같은 이름으로 만들고 앞으로 그 브랜치를 추적해요.")
        }
    }

    private func pullHelp(_ b: GitBranch?) -> String {
        guard let b else { return "브랜치에 있지 않아요 (HEAD 분리)" }
        if b.upstream.isEmpty || b.gone { return "추적하는 원격 브랜치가 없어요" }
        return "\(b.upstream) 의 새 커밋을 받아 합쳐요" + (b.behind > 0 ? " (\(b.behind)개)" : "") + " · ▾ 에서 방식 선택"
    }

    private func pushHelp(_ b: GitBranch?) -> String {
        guard let b else { return "브랜치에 있지 않아요 (HEAD 분리)" }
        if b.upstream.isEmpty || b.gone { return "원격에 같은 이름의 브랜치를 만들어 올려요" }
        return "\(b.upstream) 로 올려요" + (b.ahead > 0 ? " (\(b.ahead)개)" : "")
    }
}

struct GitRefreshButton: View {
    @ObservedObject var repo: GitRepo

    var body: some View {
        Button { Task { await repo.refresh() } } label: { Image(systemName: "arrow.clockwise") }
            .keyboardShortcut("r")
            .help("다시 읽기 (⌘R)")
    }
}

/// 저장소 하나의 변경 / 브랜치 / 로그 화면 (git 창과 세션 화면 Git 탭에서 같이 씀)
struct GitRepoBody: View {
    @ObservedObject var repo: GitRepo
    let dir: String
    @Binding var tab: GitTab
    @State private var logSelection: String?
    @State private var logJump: String?

    var body: some View {
        VStack(spacing: 0) {
            if let m = repo.message {
                // 오류는 화면 위에 띠로 보여 준다 (아래 커밋 칸을 가리지 않게). 훅·원격의 긴 출력도 스크롤해서 읽는다
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    ScrollView {
                        Text(m).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 120)
                    .fixedSize(horizontal: false, vertical: true)
                    Button("닫기") { repo.message = nil }.controlSize(.small)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.orange.opacity(0.12))
                Divider()
            }
            content
        }
        .overlay(alignment: .bottomTrailing) {
            if let n = repo.notice {
                Label(n, systemImage: "checkmark.circle.fill")
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.regularMaterial, in: Capsule())
                    .padding(12)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: repo.notice)
        .task { await repo.refresh() }
        // 터미널·Claude 가 바꾼 것을 반영: 앱으로 돌아오거나 창이 앞으로 올 때 다시 읽는다
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await repo.refresh(force: false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            Task { await repo.refresh(force: false) }
        }
    }

    private var content: some View {
        Group {
            if !repo.loaded {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if repo.root == nil, AppleTools.git == nil {
                GitMissingView { Task { await repo.refresh() } }
            } else if repo.root == nil {
                Text("git 저장소가 아니에요\n\(dir)")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                switch tab {
                case .changes: GitChangesView(repo: repo)
                case .branches:
                    GitBranchesView(repo: repo) { b in
                        Task {
                            // 지금 범위(로컬·현재 브랜치)에 없는 브랜치면 전체로 넓혀서 찾는다
                            if !repo.commits.contains(where: { $0.hash == b.hash }), repo.scope != .all {
                                await repo.setScope(.all)
                            }
                            tab = .log
                            if repo.commits.contains(where: { $0.hash == b.hash }) {
                                logJump = b.hash
                            } else {
                                repo.message = "\(b.name) 의 커밋이 불러온 로그(\(repo.logLimit)개) 안에 없어요"
                            }
                        }
                    }
                case .log: GitLogView(repo: repo, selection: $logSelection, jump: $logJump)
                }
            }
        }
    }
}

// MARK: 변경 탭

/// 변경 목록의 트리 한 칸: 폴더 또는 파일
struct ChangeNode: Identifiable {
    let id: String
    let name: String
    /// 폴더면 그 아래 모든 파일, 파일이면 자기 하나
    let files: [GitChange]
    let isFolder: Bool
    var children: [ChangeNode] = []

    /// 폴더 > 파일 트리. 파일 없이 폴더 하나만 든 폴더는 합쳐서 a/b 로 보여 준다
    static func tree(_ items: [GitChange], area: GitChange.Area) -> [ChangeNode] {
        final class Dir {
            var dirs: [String: Dir] = [:]
            var files: [GitChange] = []
            var all: [GitChange] { files + dirs.values.flatMap(\.all) }
        }
        let root = Dir()
        for c in items {
            var d = root
            for part in c.path.split(separator: "/").dropLast().map(String.init) {
                if let next = d.dirs[part] { d = next } else { let n = Dir(); d.dirs[part] = n; d = n }
            }
            d.files.append(c)
        }
        let order: (String, String) -> Bool = { $0.localizedStandardCompare($1) == .orderedAscending }
        func nodes(_ d: Dir, prefix: String) -> [ChangeNode] {
            var out: [ChangeNode] = []
            for name in d.dirs.keys.sorted(by: order) {
                var sub = d.dirs[name]!
                var label = name
                var path = prefix + name
                while sub.files.isEmpty, sub.dirs.count == 1, let only = sub.dirs.first {
                    label += "/" + only.key
                    path += "/" + only.key
                    sub = only.value
                }
                out.append(ChangeNode(id: "\(area.rawValue)|dir|\(path)", name: label, files: sub.all, isFolder: true,
                                      children: nodes(sub, prefix: path + "/")))
            }
            for f in d.files.sorted(by: { order($0.name, $1.name) }) {
                out.append(ChangeNode(id: f.id, name: f.name, files: [f], isFolder: false))
            }
            return out
        }
        return nodes(root, prefix: "")
    }
}

extension Notification.Name {
    /// 시험 명령(git-select)으로 변경 목록의 줄을 고른다
    static let gitChangesSelect = Notification.Name("gitChangesSelect")
}

private struct GitChangesView: View {
    @ObservedObject var repo: GitRepo
    @State private var selection: String?
    @State private var diff = ParsedDiff()
    /// 접은 폴더 (기본은 모두 펼침)
    @State private var collapsed: Set<String> = []

    /// 변경을 버리기 전에 묻는다 (되돌릴 수 없어서)
    @State private var confirm: DiscardRequest?

    private var selected: GitChange? { repo.changes.first { $0.id == selection } }

    var body: some View {
        // 파일 목록 : diff = 3 : 7
        RatioSplit(fraction: 0.3, minLeft: 220, minRight: 360) {
            VStack(spacing: 0) {
                List(selection: $selection) {
                    section("스테이지됨", .staged)
                    section("변경됨", .unstaged)
                    section("추적 안 함", .untracked)
                    if repo.changes.isEmpty {
                        Text("커밋하지 않은 변경이 없어요").foregroundStyle(.secondary)
                    }
                }
                // 영역이 통째로 생기거나 사라질 때 .id 로 목록을 새로 만들면 AppKit 표가 예외를 내고 이 화면이 굳는다 (그래서 쓰지 않는다)
                Divider()
                GitCommitBox(repo: repo)
            }
        } right: {
            DiffView(diff: diff, placeholder: repo.changes.isEmpty ? "" : "왼쪽에서 파일을 고르면 변경 내용을 보여 줘요",
                     actions: selected.map { c in
                         HunkActions(area: c.area) { h, action, lines in
                             let d = diff
                             if action == .discard {
                                 let what = lines.map { "고른 줄 \($0.count)개의" } ?? "이 코드 블록의"
                                 confirm = DiscardRequest(title: "\(what) 변경을 버릴까요?", detail: c.path) {
                                     Task { await repo.apply(d, hunk: h, lines: lines, .discard) }
                                 }
                             } else {
                                 Task { await repo.apply(d, hunk: h, lines: lines, action) }
                             }
                         }
                     })
        }
        .disabled(repo.busy)
        .task(id: "\(selection ?? "")#\(repo.version)") {
            guard let c = selected else { diff = ParsedDiff(); return }
            let data = await repo.rawDiff(c)
            diff = await Task.detached { ParsedDiff(data) }.value
        }
        .onAppear { if selection == nil { selection = firstInTree } }
        .onReceive(NotificationCenter.default.publisher(for: .gitChangesSelect)) { n in selection = n.object as? String }
        // 블록을 다 옮겨 이 영역에서 파일이 사라지면 반대쪽의 같은 파일을 고른다
        // 목록이 줄을 지우는 중에 선택을 바꾸면 AppKit 표가 꼬여 이 화면이 더는 갱신되지 않을 수 있어 다음 차례로 미룬다
        .onChange(of: repo.version) { _ in
            guard let id = selection, !repo.changes.contains(where: { $0.id == id }) else { return }
            let path = String(id.split(separator: "|", maxSplits: 1).last ?? "")
            selection = repo.changes.first { $0.path == path }?.id ?? firstInTree
        }
        .alert(confirm?.title ?? "", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } })) {
            Button("버리기", role: .destructive) { confirm?.run(); confirm = nil }
            Button("취소", role: .cancel) { confirm = nil }
        } message: {
            Text((confirm?.detail ?? "") + "\n버린 변경은 되돌릴 수 없어요.")
        }
    }

    /// 트리에서 맨 위에 보이는 파일 (폴더가 파일보다 먼저 나온다)
    private var firstInTree: String? {
        for area in [GitChange.Area.staged, .unstaged, .untracked] {
            var nodes = ChangeNode.tree(repo.changes.filter { $0.area == area }, area: area)
            while let n = nodes.first {
                if !n.isFolder { return n.files.first?.id }
                nodes = n.children
            }
        }
        return nil
    }

    @ViewBuilder
    private func section(_ title: String, _ area: GitChange.Area) -> some View {
        let items = repo.changes.filter { $0.area == area }
        if !items.isEmpty {
            Section {
                rows(ChangeNode.tree(items, area: area))
            } header: {
                HStack {
                    Text("\(title) \(items.count)")
                    Spacer()
                    Button(area == .staged ? "모두 내리기" : "모두 스테이지") { toggle(items, from: area) }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
            }
        }
    }

    private func rows(_ nodes: [ChangeNode]) -> AnyView {
        AnyView(ForEach(nodes) { n in
            if n.isFolder {
                DisclosureGroup(isExpanded: Binding(
                    get: { !collapsed.contains(n.id) },
                    set: { if $0 { collapsed.remove(n.id) } else { collapsed.insert(n.id) } }
                )) {
                    rows(n.children)
                } label: {
                    folderRow(n)
                }
            } else if let c = n.files.first {
                GitChangeRow(change: c, showFolder: false) { toggle(c) }
                    .tag(c.id)
                    .contextMenu { menu(c) }
            }
        })
    }

    private func folderRow(_ n: ChangeNode) -> some View {
        let area = n.files.first?.area ?? .unstaged
        return HStack(spacing: 6) {
            Image(systemName: "folder.fill").foregroundStyle(.secondary)
            Text(n.name).lineLimit(1).truncationMode(.middle)
            Text("\(n.files.count)").foregroundStyle(.secondary).font(.caption)
            Spacer(minLength: 4)
            Button { toggle(n.files, from: area) } label: {
                Image(systemName: area == .staged ? "minus.circle" : "plus.circle")
            }
            .buttonStyle(.borderless)
            .help(area == .staged ? "이 폴더 스테이지 취소" : "이 폴더 스테이지")
        }
    }

    @ViewBuilder
    private func menu(_ c: GitChange) -> some View {
        Button(c.area == .staged ? "스테이지 취소" : "스테이지") { toggle(c) }
        if c.area == .unstaged, c.code != "U" {
            Button("변경 버리기…") {
                confirm = DiscardRequest(title: "이 파일의 변경을 버릴까요?", detail: c.path) { Task { await repo.discard([c]) } }
            }
        } else if c.area == .untracked {
            Button("휴지통으로 옮기기…") {
                confirm = DiscardRequest(title: "이 파일을 휴지통으로 옮길까요?", detail: c.path) { Task { await repo.discard([c]) } }
            }
        }
        Divider()
        if let root = repo.root {
            Button("Finder 에서 보기") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: root).appendingPathComponent(c.path)])
            }
            Button("경로 복사") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(c.path, forType: .string)
            }
        }
    }

    /// 여러 파일(폴더·영역 전체)을 한꺼번에 스테이지하거나 내린다
    private func toggle(_ list: [GitChange], from area: GitChange.Area) {
        Task { if area == .staged { await repo.unstage(list) } else { await repo.stage(list) } }
    }

    /// 스테이지 상태를 바꾸고, 옮겨 간 쪽의 같은 파일을 계속 선택한다
    private func toggle(_ c: GitChange) {
        let target: GitChange.Area = c.area == .staged ? .unstaged : .staged
        Task {
            if c.area == .staged { await repo.unstage(c) } else { await repo.stage(c) }
            let moved = repo.changes.first { $0.path == c.path && $0.area == target }
                ?? repo.changes.first { $0.path == c.path }
            selection = moved?.id
        }
    }
}

/// 되돌릴 수 없는 작업을 하기 전에 묻는 내용
private struct DiscardRequest {
    let title: String
    let detail: String
    let run: () -> Void
}

/// 변경 목록 아래 커밋 입력 칸
private struct GitCommitBox: View {
    @ObservedObject var repo: GitRepo
    @FocusState private var focused: Bool
    @State private var askAbort = false

    private var rebasing: Bool { repo.pending?.kind == .rebase }
    private var canCommit: Bool {
        !repo.busy && repo.stagedCount > 0 && repo.conflictCount == 0 && !rebasing
            && !repo.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var hint: String {
        if rebasing { return "rebase 중이에요. 충돌을 고쳐 스테이지한 뒤 '계속'을 누르세요" }
        if repo.conflictCount > 0 { return "충돌 파일 \(repo.conflictCount)개를 고쳐 스테이지하세요" }
        if repo.stagedCount == 0 { return "스테이지한 변경이 없어요" }
        return "스테이지한 파일 \(repo.stagedCount)개"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let p = repo.pending {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("\(p.title) 진행 중").font(.callout)
                    Spacer()
                    if p.kind != .merge {
                        Button("계속") { Task { await repo.resolvePending(continue: true) } }
                            .disabled(repo.busy || repo.conflictCount > 0)
                    }
                    Button("취소") { askAbort = true }
                        .disabled(repo.busy)
                        .help("\(p.title) 전으로 되돌려요")
                }
                .controlSize(.small)
                .alert("\(p.title) 작업을 취소할까요?", isPresented: $askAbort) {
                    Button("취소하기", role: .destructive) { Task { await repo.resolvePending(continue: false) } }
                    Button("계속 작업", role: .cancel) {}
                } message: {
                    Text("\(p.title) 전 상태로 되돌려요. 충돌을 고친 내용은 사라져요.")
                }
            }
            ZStack(alignment: .topLeading) {
                TextEditor(text: $repo.draft)
                    .font(.system(size: 12))
                    .scrollContentBackground(.hidden)
                    .focused($focused)
                if repo.draft.isEmpty {
                    Text("커밋 메시지").foregroundStyle(.tertiary).padding(.leading, 5).allowsHitTesting(false)
                }
            }
            .frame(height: 64)
            .padding(4)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(focused ? Color.accentColor.opacity(0.6) : .clear))
            HStack {
                Text(hint).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                Button("커밋") { Task { await repo.commit() } }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(!canCommit)
                    .help("스테이지한 변경을 커밋 (⌘↩)")
            }
        }
        .padding(8)
    }
}

private struct GitChangeRow: View {
    let change: GitChange
    var showFolder = true
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text(change.code)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(Self.color(change.code))
                .frame(width: 14)
            Text(change.name).lineLimit(1)
            if showFolder {
                Text(change.folder)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 4)
            Button(action: toggle) {
                Image(systemName: change.area == .staged ? "minus.circle" : "plus.circle")
            }
            .buttonStyle(.borderless)
            .help(change.area == .staged ? "스테이지 취소" : "스테이지")
        }
        .help(change.orig.map { "\($0) → \(change.path)" } ?? change.path)
    }

    static func color(_ code: String) -> Color {
        switch code {
        case "A", "?": return .green
        case "D": return .red
        case "R", "C": return .blue
        case "U": return .orange
        default: return .yellow
        }
    }
}

// MARK: 브랜치 탭

private struct GitBranchesView: View {
    @ObservedObject var repo: GitRepo
    let onPick: (GitBranch) -> Void

    var body: some View {
        List {
            group("로컬", repo.branches.filter { !$0.remote })
            group("원격", repo.branches.filter(\.remote))
        }
    }

    @ViewBuilder
    private func group(_ title: String, _ items: [GitBranch]) -> some View {
        if !items.isEmpty {
            Section("\(title) \(items.count)") {
                ForEach(items) { b in
                    HStack(spacing: 10) {
                        Image(systemName: b.current ? "checkmark.circle.fill" : "arrow.triangle.branch")
                            .foregroundStyle(b.current ? Color.green : Color.secondary)
                            .frame(width: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 8) {
                                Text(b.name).bold(b.current)
                                if !b.upstream.isEmpty {
                                    Text("→ " + b.upstream).foregroundStyle(.secondary)
                                }
                                if b.ahead > 0 { Text("↑\(b.ahead)").foregroundStyle(.secondary) }
                                if b.behind > 0 { Text("↓\(b.behind)").foregroundStyle(.secondary) }
                                if b.gone { Text("원격 삭제됨").foregroundStyle(.orange) }
                            }
                            Text(b.subject).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Text(GitDate.relative(b.date)).foregroundStyle(.secondary)
                        Text(String(b.hash.prefix(7)))
                            .font(.system(.callout, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                    .onTapGesture { onPick(b) }
                    .help("누르면 로그에서 이 브랜치의 커밋을 보여 줘요")
                }
            }
        }
    }
}

enum GitDate {
    private static let full: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    private static let rel: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "ko_KR")
        f.unitsStyle = .short
        return f
    }()

    static func text(_ d: Date) -> String { full.string(from: d) }
    static func relative(_ d: Date) -> String { rel.localizedString(for: d, relativeTo: Date()) }
}

// MARK: 로그 탭

private struct GitLogView: View {
    @ObservedObject var repo: GitRepo
    @Binding var selection: String?
    /// 브랜치 탭에서 고른 커밋: 그 줄로 스크롤하고 선택한다
    @Binding var jump: String?
    @State private var files: [GitChange] = []
    @State private var fileSelection: String?
    @State private var body_ = ""
    @State private var diff = ParsedDiff()

    private var commit: GitCommit? { repo.commits.first { $0.hash == selection } }

    var body: some View {
        VSplitView {
            VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("", selection: Binding(get: { repo.scope }, set: { s in Task { await repo.setScope(s) } })) {
                    ForEach(GitLogScope.allCases, id: \.self) { Text($0.title).help($0.help).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 240)
                .help(repo.scope.help)
                Text(repo.scope.help).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Text("커밋 \(repo.commits.count)개").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(repo.commits.enumerated()), id: \.element.hash) { i, c in
                            GitCommitRow(
                                commit: c, row: i < repo.graph.count ? repo.graph[i] : GraphRow(col: 0, segs: []),
                                lanes: repo.graphWidth, selected: selection == c.hash, head: repo.headHash == c.hash,
                                remotes: repo.remoteNames)
                                .id(c.hash)
                                .onTapGesture { selection = c.hash }
                        }
                        if repo.commits.count >= repo.logLimit {
                            Button("더 불러오기") { Task { await repo.loadMore() } }.padding(10)
                        }
                    }
                }
                .onAppear { take(jump, proxy) }
                .onChange(of: jump) { take($0, proxy) }
            }
            }
            .frame(minHeight: 180, idealHeight: 360)

            detail.frame(minHeight: 200, idealHeight: 320)
        }
        .task(id: selection) {
            fileSelection = nil
            guard let h = selection else { files = []; body_ = ""; diff = ParsedDiff(); return }
            async let f = repo.files(of: h)
            async let m = repo.message(of: h)
            files = await f
            body_ = await m
            fileSelection = files.first?.id
        }
        .task(id: "\(selection ?? "")|\(fileSelection ?? "")") {
            guard let h = selection, let c = files.first(where: { $0.id == fileSelection }) else {
                diff = ParsedDiff()
                return
            }
            diff = ParsedDiff(await repo.diff(c, commit: h))
        }
        .onAppear { if selection == nil, jump == nil { selection = repo.headHash ?? repo.commits.first?.hash } }
    }

    private func take(_ hash: String?, _ proxy: ScrollViewProxy) {
        guard let hash else { return }
        selection = hash
        jump = nil
        DispatchQueue.main.async { proxy.scrollTo(hash, anchor: .center) }
    }

    private var detail: some View {
        RatioSplit(fraction: 0.3, minLeft: 220, minRight: 360) {
            List(files, selection: $fileSelection) { f in
                HStack(spacing: 6) {
                    Text(f.code)
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(GitChangeRow.color(f.code))
                        .frame(width: 14)
                    Text(f.name).lineLimit(1)
                    Text(f.folder).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
                .help(f.orig.map { "\($0) → \(f.path)" } ?? f.path)
                .tag(f.id)
            }
        } right: {
            VStack(alignment: .leading, spacing: 0) {
                if let c = commit {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(c.short).font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary)
                            Text(c.author).foregroundStyle(.secondary)
                            Text(GitDate.text(c.date)).foregroundStyle(.secondary)
                            if c.parents.count > 1 { Text("병합 커밋 · 첫 부모와 비교").foregroundStyle(.orange) }
                        }
                        .font(.callout)
                        ScrollView {
                            Text(body_.isEmpty ? c.subject : body_)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .frame(maxHeight: 80)
                    }
                    .padding(10)
                    Divider()
                }
                DiffView(diff: diff, placeholder: commit == nil ? "위에서 커밋을 고르세요" : "왼쪽에서 파일을 고르세요")
            }
        }
    }
}

private struct GitCommitRow: View {
    let commit: GitCommit
    let row: GraphRow
    let lanes: Int
    let selected: Bool
    let head: Bool
    let remotes: Set<String>

    static let lane: CGFloat = 14
    static let height: CGFloat = 24
    /// 그래프가 너무 넓어지지 않게 이 열까지만 그린다
    static let maxLanes = 12

    var body: some View {
        HStack(spacing: 8) {
            Canvas { ctx, size in draw(ctx, size) }
                .frame(width: CGFloat(min(lanes, Self.maxLanes)) * Self.lane + 6, height: Self.height)
            // origin/HEAD 같은 원격 기본 브랜치 표시는 정보가 없어 뺀다
            ForEach(commit.refs.filter { !$0.hasSuffix("/HEAD") }, id: \.self) { badge($0) }
            Text(commit.subject).lineLimit(1).fontWeight(head ? .semibold : .regular)
            Spacer(minLength: 8)
            Text(commit.author).foregroundStyle(.secondary).lineLimit(1).frame(width: 110, alignment: .leading)
            Text(GitDate.text(commit.date)).foregroundStyle(.secondary).monospacedDigit()
                .frame(width: 120, alignment: .leading)
            Text(commit.short).font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
                .frame(width: 64, alignment: .leading)
        }
        .padding(.trailing, 8)
        .frame(height: Self.height)
        .background(selected ? Color.accentColor.opacity(0.25) : Color.clear)
        .contentShape(Rectangle())
    }

    private func x(_ col: Int) -> CGFloat { 4 + Self.lane / 2 + CGFloat(col) * Self.lane }

    private func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        for s in row.segs where s.x1 < Self.maxLanes && s.x2 < Self.maxLanes {
            let a = CGPoint(x: x(s.x1), y: s.y1 * size.height)
            let b = CGPoint(x: x(s.x2), y: s.y2 * size.height)
            var p = Path()
            p.move(to: a)
            if s.x1 == s.x2 {
                p.addLine(to: b)
            } else {
                let midY = (a.y + b.y) / 2
                p.addCurve(to: b, control1: CGPoint(x: a.x, y: midY), control2: CGPoint(x: b.x, y: midY))
            }
            ctx.stroke(p, with: .color(GitGraph.color(s.color)), lineWidth: 2)
        }
        guard row.col < Self.maxLanes else { return }
        let c = CGPoint(x: x(row.col), y: size.height / 2)
        let r: CGFloat = head ? 5 : 4
        let dot = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        ctx.fill(dot, with: .color(GitGraph.color(row.col)))
        if head { ctx.stroke(dot, with: .color(.primary), lineWidth: 1.5) }
    }

    @ViewBuilder
    private func badge(_ ref: String) -> some View {
        let (name, color, bold): (String, Color, Bool) = {
            if ref.hasPrefix("HEAD -> ") { return (String(ref.dropFirst(8)), .green, true) }
            if ref == "HEAD" { return ("HEAD", .green, true) }
            if ref.hasPrefix("tag: ") { return (String(ref.dropFirst(5)), .yellow, false) }
            if remotes.contains(ref) { return (ref, .blue, false) }
            return (ref, .green, false)
        }()
        HStack(spacing: 3) {
            if ref.hasPrefix("tag: ") { Image(systemName: "tag.fill").imageScale(.small) }
            Text(name).fontWeight(bold ? .bold : .regular)
        }
        .font(.caption)
        .lineLimit(1)
        .padding(.horizontal, 5)
        .padding(.vertical, 1)
        .foregroundStyle(color)
        .background(color.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
    }
}

// MARK: - 창 크기·위치

/// git 창을 마지막에 둔 자리·크기로 연다. 처음이거나 그 모니터가 없으면
/// 창이 뜬 모니터의 80% 크기로 가운데에 둔다 (세로 모니터도 비율대로)
private struct GitWindowPlacement: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Tracker() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class Tracker: NSView {
        private static let key = "gitWindowFrame"
        private var placed = false
        private var tokens: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let w = window, !placed else { return }
            placed = true
            // SwiftUI 가 기본 크기를 잡은 다음에 옮긴다
            DispatchQueue.main.async {
                w.setFrame(Self.frame(for: w), display: true)
                let save: (Notification) -> Void = { _ in
                    guard !Paths.isTest else { return }
                    UserDefaults.standard.set(NSStringFromRect(w.frame), forKey: Self.key)
                }
                let nc = NotificationCenter.default
                self.tokens = [
                    nc.addObserver(forName: NSWindow.didMoveNotification, object: w, queue: .main, using: save),
                    nc.addObserver(forName: NSWindow.didEndLiveResizeNotification, object: w, queue: .main, using: save),
                ]
            }
        }

        deinit { tokens.forEach(NotificationCenter.default.removeObserver) }

        private static func frame(for w: NSWindow) -> NSRect {
            if let s = UserDefaults.standard.string(forKey: key) {
                var r = NSRectFromString(s)
                // 그 자리가 아직 있는 모니터 안에 충분히 보일 때만 쓴다
                if let screen = NSScreen.screens.first(where: {
                    let i = $0.visibleFrame.intersection(r)
                    return i.width > 300 && i.height > 200
                }) {
                    // 다른 git 창이 같은 자리에 있으면 살짝 비켜 연다
                    while NSApp.windows.contains(where: { $0 !== w && $0.isVisible && $0.frame.origin == r.origin }) {
                        r.origin.x += 28
                        r.origin.y -= 28
                    }
                    return r.intersection(screen.visibleFrame).width > 300 ? r : screen.visibleFrame.insetBy(
                        dx: screen.visibleFrame.width * 0.1, dy: screen.visibleFrame.height * 0.1)
                }
            }
            let vf = (w.screen ?? NSScreen.main ?? NSScreen.screens[0]).visibleFrame
            return vf.insetBy(dx: vf.width * 0.1, dy: vf.height * 0.1)
        }
    }
}

// MARK: - 비율 분할

/// 좌우 분할. 처음 비율(fraction)로 열고, 가운데 경계선을 끌어 조절한다
/// (HSplitView 는 처음 비율을 지정할 수 없어 직접 만든다)
struct RatioSplit<Left: View, Right: View>: View {
    @State var fraction: CGFloat
    let minLeft: CGFloat
    let minRight: CGFloat
    @ViewBuilder let left: () -> Left
    @ViewBuilder let right: () -> Right
    @State private var dragStart: CGFloat?

    init(fraction: CGFloat, minLeft: CGFloat, minRight: CGFloat,
         @ViewBuilder left: @escaping () -> Left, @ViewBuilder right: @escaping () -> Right) {
        _fraction = State(initialValue: fraction)
        self.minLeft = minLeft
        self.minRight = minRight
        self.left = left
        self.right = right
    }

    var body: some View {
        GeometryReader { geo in
            let total = geo.size.width
            let upper = max(minLeft, total - minRight)
            let w = min(max(total * fraction, minLeft), upper)
            HStack(spacing: 0) {
                left().frame(width: w)
                Divider()
                    .overlay(
                        // 끌기 쉽게 보이지 않는 넓은 손잡이를 둔다
                        Color.clear.frame(width: 8).contentShape(Rectangle())
                            .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                            .gesture(DragGesture(minimumDistance: 1)
                                .onChanged { v in
                                    let start = dragStart ?? w
                                    if dragStart == nil { dragStart = w }
                                    let nw = min(max(start + v.translation.width, minLeft), upper)
                                    fraction = total > 0 ? nw / total : fraction
                                }
                                .onEnded { _ in dragStart = nil })
                    )
                right().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

extension ToolbarContent {
    /// macOS 26 이 도구막대 항목에 씌우는 유리 배경(바깥 여백)을 끈다
    @ToolbarContentBuilder func hideSharedBackground() -> some ToolbarContent {
        if #available(macOS 26.0, *) {
            self.sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }
}
