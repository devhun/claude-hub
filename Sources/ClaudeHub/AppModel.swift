import AppKit
import ServiceManagement
import SwiftTerm
import SwiftUI

/// 탭 하나 = claude 세션 하나. 터미널 뷰는 탭이 살아 있는 동안 계속 유지된다
final class SessionTab: ObservableObject, Identifiable {
    let id: String
    @Published var sessionId: String
    @Published var cwd: String
    @Published var terminalTitle: String?
    /// Claude 가 붙인 세션 이름 (~/.claude/sessions)
    @Published var liveName: String?
    @Published var running = false
    @Published var activity: Activity = .idle
    @Published var waitingMessage: String?
    /// 종료된 경우 사유
    @Published var ended: SessionState?
    @Published var remote = false
    /// 마지막으로 실행 중일 때 Remote Control 이 켜져 있었는지 (종료 후에도 유지)
    var wantRemote = false
    var launchedAt = Date()
    @Published var startError: String?
    let terminal: LocalProcessTerminalView

    init(id: String = UUID().uuidString, sessionId: String, cwd: String) {
        self.id = id
        self.sessionId = sessionId
        self.cwd = cwd
        terminal = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        Theme.apply(terminal)
    }

    var displayName: String {
        if let n = liveName, !n.isEmpty { return n }
        // Claude 는 터미널 제목 앞에 진행 표시 기호를 붙인다 → 글자부터 자른다
        if let t = terminalTitle?.drop(while: { !$0.isLetter && !$0.isNumber }), !t.isEmpty { return String(t) }
        return (cwd as NSString).lastPathComponent
    }
}

enum Theme {
    static let background = NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1)
    static let foreground = NSColor(srgbRed: 0.90, green: 0.90, blue: 0.91, alpha: 1)

    static func apply(_ t: LocalProcessTerminalView) {
        t.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        t.nativeBackgroundColor = background
        t.nativeForegroundColor = foreground
        t.optionAsMetaKey = false
    }
}

final class AppModel: NSObject, ObservableObject, LocalProcessTerminalViewDelegate {
    static let shared = AppModel()

    @Published private(set) var tabs: [SessionTab] = []
    @Published var selectedId: String? {
        didSet { if selectedId != oldValue { save(); focusSelected() } }
    }
    @Published private(set) var recentDirs: [String] = []
    @Published private(set) var hookStatus = "확인 중…"
    @Published private(set) var ready = false
    /// claude 설치 중이면 설치 터미널
    @Published private(set) var installer: LocalProcessTerminalView?
    /// 설치 실패 시 메시지
    @Published private(set) var installError: String?
    /// 앱 밖(iTerm 등)에서 실행 중인 세션
    @Published private(set) var external: [LiveSession] = []
    /// 최근 대화 기록 중 열려 있지 않은 것
    @Published private(set) var recent: [PastSession] = []
    /// 앱 밖 세션의 대화 제목 (sessionId → 제목)
    @Published private(set) var externalTitles: [String: String] = [:]
    /// 창 아래에 잠깐 띄우는 안내
    @Published private(set) var toast: Toast?

    @Published var notifyDone: Bool { didSet { defaults.set(notifyDone, forKey: "notifyDone") } }
    @Published var notifyWaiting: Bool { didSet { defaults.set(notifyWaiting, forKey: "notifyWaiting") } }
    /// 새 세션을 Remote Control 을 켠 채로 시작할지
    @Published var remoteForNew: Bool { didSet { defaults.set(remoteForNew, forKey: "remoteForNew") } }
    @Published var launchAtLogin: Bool {
        didSet {
            guard launchAtLogin != (SMAppService.mainApp.status == .enabled) else { return }
            do {
                if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                NSLog("[ClaudeHub] 로그인 항목 설정 실패: \(error)")
                launchAtLogin = SMAppService.mainApp.status == .enabled
            }
        }
    }

    var selected: SessionTab? { tabs.first { $0.id == selectedId } }
    var selectedExternal: LiveSession? { external.first { Self.externalTag($0.sessionId) == selectedId } }
    var selectedRecent: PastSession? { recent.first { Self.recentTag($0.sessionId) == selectedId } }
    static func externalTag(_ sid: String) -> String { "ext:" + sid }
    static func recentTag(_ sid: String) -> String { "past:" + sid }
    var waitingCount: Int { tabs.filter { $0.running && $0.activity == .waiting }.count }
    var hasRunning: Bool { tabs.contains { $0.running } }

    private let defaults = UserDefaults.standard
    private var claude = ClaudeEnv.Resolved(claudePath: "claude", environment: ProcessInfo.processInfo.environment)
    private var quitting = false
    private var timer: Timer?
    private var lastWaitingNotice: [String: Date] = [:]
    private var adopting: Set<String> = []
    private var lastRecentScan = Date.distantPast

    private override init() {
        defaults.register(defaults: ["notifyDone": true, "notifyWaiting": true])
        notifyDone = defaults.bool(forKey: "notifyDone")
        notifyWaiting = defaults.bool(forKey: "notifyWaiting")
        remoteForNew = defaults.bool(forKey: "remoteForNew")
        launchAtLogin = SMAppService.mainApp.status == .enabled
        super.init()
    }

    // MARK: - 시작

    func bootstrap() {
        Control.start(self)
        Notifier.shared.setup { [weak self] tabId in
            if tabId == UpdateController.notificationTarget {
                UpdateController.shared.promptInstall()
                return
            }
            self?.selectedId = tabId
            NSApp.activate(ignoringOtherApps: true)
        }
        UpdateController.shared.start()
        DistributedNotificationCenter.default().addObserver(
            forName: Const.eventNotification, object: nil, queue: .main
        ) { [weak self] note in
            let info = note.userInfo as? [String: String] ?? [:]
            MainActor.assumeIsolated { self?.handleEvent(info) }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshLive() }
        }
        resolveClaude(askToInstall: true)
    }

    /// 셸에서 PATH 와 claude 위치를 알아낸 뒤, 있으면 훅 등록·세션 복원. 없으면 설치를 묻는다
    private func resolveClaude(askToInstall: Bool) {
        DispatchQueue.global(qos: .userInitiated).async {
            let resolved = ClaudeEnv.resolve()
            DispatchQueue.main.async {
                self.claude = resolved
                if resolved.installed {
                    self.installer = nil
                    self.installError = nil
                    self.ensureHooks()
                    self.restoreWorkspace()
                } else if askToInstall {
                    self.askToInstallClaude()
                } else {
                    self.installError = "설치가 끝났지만 claude 실행 파일을 찾지 못했어요."
                }
            }
        }
    }

    private func askToInstallClaude() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Claude Code 가 설치되어 있지 않아요"
        alert.informativeText = "Claude Hub 는 Claude Code(claude 명령)가 있어야 동작합니다.\n공식 설치 방법으로 지금 설치할까요?\n\n\(ClaudeEnv.installCommand)"
        alert.addButton(withTitle: "설치")
        alert.addButton(withTitle: "종료")
        if alert.runModal() == .alertFirstButtonReturn {
            installClaude()
        } else {
            quitApp()
        }
    }

    /// 공식 설치 스크립트를 앱 안 터미널에서 실행한다 (진행 상황이 보이도록)
    func installClaude() {
        installError = nil
        let term = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        Theme.apply(term)
        term.processDelegate = self
        installer = term
        var env = claude.environment
        if let sim = Paths.simulatedHome { env["HOME"] = sim }
        term.startProcess(
            executable: "/bin/bash", args: ["-c", ClaudeEnv.installCommand],
            environment: env.map { "\($0.key)=\($0.value)" },
            execName: "bash", currentDirectory: NSHomeDirectory())
    }

    private func restoreWorkspace() {
        let ws = Workspace.load()
        recentDirs = ws.recentDirs
        for s in ws.tabs where s.open {
            let tab = SessionTab(id: s.id, sessionId: s.sessionId, cwd: s.cwd)
            tab.wantRemote = s.remote ?? false
            tabs.append(tab)
            start(tab)
        }
        // 복원이 끝나기 전에는 저장하지 않는다 (빈 목록으로 덮어쓰지 않도록)
        ready = true
        refreshLive()
        selectedId = tabs.contains { $0.id == ws.selectedId } ? ws.selectedId : tabs.first?.id
        save()
    }

    // MARK: - 훅

    /// 앱 번들에서 실행될 때만 훅을 등록한다 (swift run 같은 개발 실행은 제외)
    private var hookCommand: String? {
        guard Bundle.main.bundlePath.hasSuffix(".app"), let exe = Bundle.main.executablePath else { return nil }
        return HookInstaller.command(executable: exe)
    }

    func ensureHooks() {
        guard let cmd = hookCommand else {
            hookStatus = "개발 실행 중: 훅을 등록하지 않음"
            return
        }
        switch HookInstaller.sync(command: cmd, events: Const.hookEvents) {
        case .unchanged: hookStatus = "훅 연결됨"
        case .updated: hookStatus = "훅 등록함 (새로 여는 세션부터 적용)"
        case .failed(let msg): hookStatus = "훅 등록 실패: \(msg)"
        }
    }

    func uninstallHooksAndQuit() {
        if let cmd = hookCommand { _ = HookInstaller.sync(command: cmd, events: []) }
        quitApp()
    }

    // MARK: - 세션 열기·닫기

    func newSession(in dir: String) {
        let tab = SessionTab(sessionId: UUID().uuidString.lowercased(), cwd: dir)
        tab.wantRemote = remoteForNew
        tabs.append(tab)
        addRecent(dir)
        start(tab)
        selectedId = tab.id
        save()
    }

    func chooseFolderAndCreate() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "여기서 세션 시작"
        panel.message = "Claude 세션을 시작할 폴더를 고르세요"
        if let last = recentDirs.first { panel.directoryURL = URL(fileURLWithPath: last) }
        if panel.runModal() == .OK, let url = panel.url { newSession(in: url.path) }
    }

    /// 대화 기록이 있으면 --resume, 없으면 같은 ID 로 새로 시작
    func start(_ tab: SessionTab) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: tab.cwd, isDirectory: &isDir), isDir.boolValue else {
            tab.startError = "폴더가 없습니다: \(tab.cwd)"
            tab.ended = .killed
            return
        }
        let resume = Transcript.exists(sessionId: tab.sessionId)
        var args = resume ? ["--resume", tab.sessionId] : ["--session-id", tab.sessionId]
        if tab.wantRemote { args.append("--remote-control") }
        var env = claude.environment
        env["CLAUDE_HUB_TAB"] = tab.id

        tab.startError = nil
        tab.ended = nil
        tab.activity = .idle
        tab.waitingMessage = nil
        tab.running = true
        tab.launchedAt = Date()
        tab.terminal.processDelegate = self
        tab.terminal.startProcess(
            executable: claude.claudePath, args: args,
            environment: env.map { "\($0.key)=\($0.value)" },
            execName: "claude", currentDirectory: tab.cwd)
    }

    /// 지난 대화를 새 탭에서 이어서 연다
    func resume(sessionId: String, cwd: String, remote: Bool = false) {
        if let t = tabs.first(where: { $0.sessionId == sessionId }) {
            selectedId = t.id
            return
        }
        let tab = SessionTab(sessionId: sessionId, cwd: cwd)
        tab.wantRemote = remote
        tabs.append(tab)
        addRecent(cwd)
        start(tab)
        recent.removeAll { $0.sessionId == sessionId }
        selectedId = tab.id
        save()
    }

    func resume(_ past: PastSession) { resume(sessionId: past.sessionId, cwd: past.cwd) }

    /// 다른 터미널에서 실행 중인 세션을 끝내고 앱에서 이어서 연다
    func adopt(_ sessions: [LiveSession]) {
        let list = sessions.filter { !adopting.contains($0.sessionId) }
        guard !list.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = list.count == 1
            ? "‘\(name(list[0]))’ 세션을 앱으로 가져올까요?"
            : "세션 \(list.count)개를 앱으로 가져올까요?"
        var info = "지금 실행 중인 터미널의 Claude 를 종료하고, 같은 대화를 앱에서 이어서 엽니다."
        let busy = list.filter { $0.status == "busy" }
        if !busy.isEmpty {
            info += "\n\n작업 중인 세션이 있어요 (\(busy.map(name).joined(separator: ", "))). 진행 중인 작업은 중단됩니다."
        }
        alert.informativeText = info
        alert.addButton(withTitle: "가져오기")
        alert.addButton(withTitle: "취소")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        for s in list {
            adopting.insert(s.sessionId)
            kill(pid_t(s.pid), SIGTERM)
        }
        let deadline = Date().addingTimeInterval(5)
        func wait() {
            let alive = list.filter { kill(pid_t($0.pid), 0) == 0 }
            if !alive.isEmpty && Date() < deadline {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: wait)
                return
            }
            alive.forEach { kill(pid_t($0.pid), SIGKILL) }
            for s in list {
                adopting.remove(s.sessionId)
                external.removeAll { $0.sessionId == s.sessionId }
                resume(sessionId: s.sessionId, cwd: s.cwd ?? NSHomeDirectory(), remote: s.isRemote)
            }
        }
        wait()
    }

    func name(_ s: LiveSession) -> String {
        if let n = s.userName, !n.isEmpty { return n }
        if let t = externalTitles[s.sessionId] { return t }
        return ((s.cwd ?? "") as NSString).lastPathComponent
    }

    func reopen(_ tab: SessionTab) {
        guard !tab.running else { return }
        tab.terminal.feed(text: "\r\n")
        start(tab)
        save()
    }

    func close(_ tab: SessionTab) {
        if tab.running {
            let alert = NSAlert()
            alert.messageText = "‘\(tab.displayName)’ 세션을 닫을까요?"
            alert.informativeText = "실행 중인 Claude 를 종료합니다. 닫은 세션은 다음 실행 때 다시 열지 않습니다."
            alert.addButton(withTitle: "닫기")
            alert.addButton(withTitle: "취소")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            tab.terminal.terminate()
        }
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        tabs.remove(at: index)
        if selectedId == tab.id {
            selectedId = tabs.isEmpty ? nil : tabs[min(index, tabs.count - 1)].id
        }
        save()
        updateBadge()
        refreshRecent()
    }

    func closeSelected() { if let t = selected { close(t) } }
    func reopenSelected() { if let t = selected { reopen(t) } }

    func selectOffset(_ offset: Int) {
        guard !tabs.isEmpty else { return }
        let i = tabs.firstIndex { $0.id == selectedId } ?? 0
        selectedId = tabs[(i + offset + tabs.count) % tabs.count].id
    }

    func select(index: Int) {
        if tabs.indices.contains(index) { selectedId = tabs[index].id }
    }

    private func focusSelected() {
        guard let t = selected?.terminal else { return }
        DispatchQueue.main.async { t.window?.makeFirstResponder(t) }
    }

    private func addRecent(_ dir: String) {
        recentDirs.removeAll { $0 == dir }
        recentDirs.insert(dir, at: 0)
        recentDirs = Array(recentDirs.prefix(10))
    }

    // MARK: - 종료

    /// 열린 탭 목록을 저장한 뒤 세션을 모두 끈다. 다음 실행 때 --resume 으로 다시 연다
    func prepareQuit(completion: @escaping () -> Void) {
        save()
        quitting = true
        let running = tabs.filter { $0.terminal.process.running }
        running.forEach { $0.terminal.terminate() }
        let deadline = Date().addingTimeInterval(3)
        func wait() {
            let left = running.filter { $0.terminal.process.running }
            if left.isEmpty || Date() > deadline {
                left.forEach { kill($0.terminal.process.shellPid, SIGKILL) }
                completion()
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: wait)
            }
        }
        wait()
    }

    private func save() {
        guard ready, !quitting else { return }
        Workspace.save(WorkspaceData(
            tabs: tabs.map {
                TabState(id: $0.id, sessionId: $0.sessionId, cwd: $0.cwd, open: $0.ended == nil,
                         remote: $0.wantRemote ? true : nil)
            },
            selectedId: selectedId,
            recentDirs: recentDirs))
    }

    // MARK: - 터미널 이벤트

    private func tab(for source: TerminalView) -> SessionTab? {
        tabs.first { $0.terminal === source }
    }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        DispatchQueue.main.async { self.tab(for: source)?.terminalTitle = title }
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        DispatchQueue.main.async {
            if let inst = self.installer, inst === source {
                if exitCode == 0 {
                    self.resolveClaude(askToInstall: false)
                } else {
                    self.installError = "설치에 실패했어요 (종료 코드 \(exitCode.map(String.init) ?? "?"))."
                }
                return
            }
            guard let tab = self.tab(for: source) else { return }
            tab.running = false
            guard !self.quitting else { return }
            let state = Registry.load().sessions[tab.sessionId]?.state
            tab.ended = (state == nil || state == .open) ? .killed : state
            tab.activity = .idle
            tab.waitingMessage = nil
            // /exit·Ctrl+C 두 번처럼 직접 끝낸 세션은 탭을 닫고 잠깐 안내만 한다 (최근 세션에 남음).
            // 비정상 종료는 탭을 남겨 화면의 오류를 볼 수 있게 한다
            if tab.ended == .exited || exitCode == 0 {
                self.showToast(Toast(
                    message: "‘\(tab.displayName)’ 세션을 종료했어요",
                    sessionId: tab.sessionId, cwd: tab.cwd))
                self.remove(tab)
                return
            }
            self.save()
            self.updateBadge()
            self.refreshRecent()
        }
    }

    /// 확인 없이 탭을 목록에서 뺀다
    private func remove(_ tab: SessionTab) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        tabs.remove(at: index)
        if selectedId == tab.id {
            selectedId = tabs.isEmpty ? nil : tabs[min(index, tabs.count - 1)].id
        }
        save()
        updateBadge()
        refreshRecent()
    }

    private var toastTimer: Timer?

    func showToast(_ t: Toast) {
        toast = t
        toastTimer?.invalidate()
        toastTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.toast = nil }
        }
    }

    func dismissToast() {
        toastTimer?.invalidate()
        toast = nil
    }

    // MARK: - 훅 이벤트 → 상태·알림

    private func handleEvent(_ info: [String: String]) {
        guard let tabId = info["tabId"], let tab = tabs.first(where: { $0.id == tabId }),
              let event = info["event"], let sid = info["sessionId"]
        else { return }

        // /clear 등으로 세션 ID 가 바뀌면 탭이 새 ID 를 따라간다
        if event == "SessionStart", sid != tab.sessionId {
            tab.sessionId = sid
            save()
        }
        if let r = Registry.load().sessions[sid] {
            tab.activity = r.activity
            tab.waitingMessage = r.waitingMessage
        }
        updateBadge()

        // 지금 보고 있는 탭이면 알리지 않는다
        let watching = NSApp.isActive && selectedId == tab.id
        guard !watching else { return }
        switch event {
        case "Stop" where notifyDone:
            Notifier.shared.post(title: "작업 완료", subtitle: tab.displayName, body: shortPath(tab.cwd), tabId: tab.id)
        case "StopFailure" where notifyDone:
            Notifier.shared.post(title: "작업 실패", subtitle: tab.displayName, body: shortPath(tab.cwd), tabId: tab.id)
        case "PermissionRequest" where notifyWaiting,
             "Notification" where notifyWaiting && info["notificationType"] != "idle_prompt":
            // PermissionRequest 와 Notification(permission_prompt) 이 연달아 오므로 한 번만 알린다
            if let last = lastWaitingNotice[tab.id], Date().timeIntervalSince(last) < 10 { return }
            lastWaitingNotice[tab.id] = Date()
            Notifier.shared.post(
                title: "입력 필요", subtitle: tab.displayName,
                body: info["message"] ?? "응답을 기다리고 있어요", tabId: tab.id)
        default:
            break
        }
    }

    /// 세션 이름과 Remote Control 연결 여부는 ~/.claude/sessions 에서 읽는다
    /// 앱 밖에서 실행 중인 세션도 같이 찾는다
    private func refreshLive() {
        guard ready else { return }
        let live = LiveSessions.scan()
        var remoteChanged = false
        for tab in tabs {
            let l = live[tab.sessionId]
            if tab.remote != (l?.isRemote ?? false) { tab.remote = l?.isRemote ?? false }
            // 실행 중일 때만 기억한다 (종료되면 세션 파일이 사라져 항상 false 로 보이므로)
            // 시작 직후에는 원격 연결이 아직 안 붙었을 수 있으니 꺼짐으로 바꾸지 않는다
            let settling = tab.wantRemote && Date().timeIntervalSince(tab.launchedAt) < 60
            if tab.running, let l, tab.wantRemote != l.isRemote, !settling {
                tab.wantRemote = l.isRemote
                remoteChanged = true
            }
            if let n = l?.userName, tab.liveName != n { tab.liveName = n }
        }
        if remoteChanged { save() }
        let mine = Set(tabs.map(\.sessionId))
        let ext = live.values
            .filter { !mine.contains($0.sessionId) && !adopting.contains($0.sessionId) && ($0.kind ?? "interactive") == "interactive" }
            .sorted { ($0.startedAt ?? .distantPast) > ($1.startedAt ?? .distantPast) }
        if ext.map(\.sessionId) != external.map(\.sessionId)
            || zip(ext, external).contains(where: { $0.status != $1.status || $0.name != $1.name || $0.isRemote != $1.isRemote }) {
            external = ext
            refreshRecent()
        } else if Date().timeIntervalSince(lastRecentScan) > 60 {
            refreshRecent()
        }
    }

    /// 최근 대화 기록 목록 (파일을 읽으므로 백그라운드에서)
    func refreshRecent() {
        guard ready else { return }
        lastRecentScan = Date()
        let exclude = Set(tabs.map(\.sessionId)).union(external.map(\.sessionId)).union(adopting)
        let extIds = external.map(\.sessionId)
        DispatchQueue.global(qos: .utility).async {
            let list = History.recent(excluding: exclude)
            var titles: [String: String] = [:]
            for sid in extIds { titles[sid] = History.title(sessionId: sid) }
            DispatchQueue.main.async {
                if titles != self.externalTitles { self.externalTitles = titles }
                let mine = Set(self.tabs.map(\.sessionId)).union(self.external.map(\.sessionId))
                let filtered = list.filter { !mine.contains($0.sessionId) }
                if filtered != self.recent { self.recent = filtered }
            }
        }
    }

    private func updateBadge() {
        let n = waitingCount
        NSApp.dockTile.badgeLabel = n > 0 ? "\(n)" : nil
        objectWillChange.send()
    }
}

/// 잠깐 띄우는 안내. 세션 정보가 있으면 "다시 열기" 를 보여 준다
struct Toast: Equatable {
    let id = UUID()
    let message: String
    var sessionId: String?
    var cwd: String?
}

/// 앱 종료 요청.
/// GCD 메인 큐 블록 안에서 NSApp.terminate 를 부르면, 종료 처리(.terminateLater)가 그 블록 안에서
/// 런루프를 돌며 기다리는 동안 메인 큐의 다른 블록(세션 종료 확인)이 실행되지 못해 멈춘다.
/// 그래서 큐가 아닌 런루프에서 실행되도록 넘긴다
func quitApp() {
    RunLoop.main.perform(inModes: [.common]) { NSApp.terminate(nil) }
}

func shortPath(_ path: String) -> String {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
}
