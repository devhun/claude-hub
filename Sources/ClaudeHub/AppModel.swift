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
    @Published var running = false { didSet { updateLock() } }
    @Published var activity: Activity = .idle { didSet { updateLock() } }
    @Published var waitingMessage: String?
    /// 마지막으로 보낸 요청 (알림 문구용)
    var lastPrompt: String?
    /// 보고 있지 않을 때 작업을 마치고 입력을 기다림 (탭을 보면 지워짐)
    @Published var unread = false
    /// 종료된 경우 사유
    @Published var ended: SessionState?
    @Published var remote = false
    /// 이 세션이 올린 아티팩트 수 (사이드바 아이콘)
    @Published var artifactCount = 0
    /// 올린 아티팩트 목록 (원격 접속 웹의 상태 막대용)
    var artifacts: [Artifacts.Item] = []
    /// 마지막으로 실행 중일 때 Remote Control 이 켜져 있었는지 (종료 후에도 유지)
    var wantRemote = false
    var launchedAt = Date()
    /// 이 세션이 쓰는 프로필
    let profileId: String
    @Published var startError: String?
    /// 원격 기기가 터미널을 맞춰 둔 동안 그 기기의 화면 모드 (true 다크). 이 세션 터미널만 바꾼다
    @Published var remoteDark: Bool? {
        didSet { if remoteDark != oldValue { (terminal as? HubTerminalView)?.modeOverride = remoteDark } }
    }
    let terminal: LocalProcessTerminalView
    /// 세션 화면에서 보고 있는 탭
    enum Pane: String { case terminal, shell, conversation, git, files }
    @Published var pane = Pane.terminal
    /// 파일 탭의 트리·고른 파일 (탭을 오가도 남는다)
    @MainActor private(set) lazy var files = FileBrowser(root: cwd)
    /// 셸 탭의 셸들 (처음 열 때 만든다)
    private var shellPanel: ShellPanel?
    @MainActor var shells: ShellPanel {
        if let p = shellPanel { return p }
        let p = ShellPanel(); shellPanel = p; return p
    }
    @MainActor func closeShells() { shellPanel?.closeAll() }
    // MARK: 오케스트레이션
    /// 지휘 세션: 실행할 때 Claude Hub 지휘 도구(MCP)를 붙인다
    @Published var conductor = false
    /// 지휘 세션을 띄울 때마다 새로 만드는 토큰 (MCP 서버가 앱에 요청할 때 확인)
    var conductorToken: String?
    /// 이 세션을 연 지휘 세션의 탭 id. 연주 세션은 터미널이 읽기 전용이다
    @Published var parentId: String? { didSet { updateLock() } }
    /// 연주 세션에서 사용자가 '직접 조작' 을 눌러 입력을 연 상태
    @Published var manual = false { didSet { updateLock() } }
    /// 지휘 세션이 붙인 이름
    @Published var assignedName: String?
    /// 처음 띄울 때 넣을 지시 (실행 인자로 넘기고 지운다)
    var initialTask: String?
    /// 마지막 답변 (Stop 훅)과 실패 여부
    var lastReply: String?
    var lastStopFailed = false
    /// 작업을 마친 횟수·입력 필요가 된 횟수와 지휘 세션에 알린 횟수
    var doneSeq = 0, reportedDone = 0, waitSeq = 0, reportedWait = 0
    var reportedEnd = false
    /// 작업 중에 받은 지시 (끝나면 하나씩 넣는다)
    @Published var taskQueue: [String] = []
    /// 프로세스가 끝나면 다시 띄운다 (지휘 켜기·끄기)
    var restartPending = false
    /// 폴더 신뢰 확인 창이 떠 있다 (훅이 돌기 전이라 화면 글자로 알아챈다)
    var trustPrompt = false
    /// 연주 세션 터미널을 읽기 전용으로 둘지. 입력이 필요할 때는 사용자가 답할 수 있게 연다
    @Published private(set) var locked = false
    private func updateLock() {
        // 확인 창도 지휘 세션이 사용자에게 물어 답하니 연주 세션은 늘 잠가 둔다 (직접 조작으로만 연다)
        let v = parentId != nil && !manual && running
        if v != locked { locked = v }
    }

    /// 이 세션이 띄운 서브에이전트 (이번 요청 뒤 것과 아직 진행 중인 것). SubagentWatcher 가 채운다
    @Published var subagents: [Subagent] = []
    /// 서브에이전트별 기록 (패널 아래쪽)
    @Published var subEntries: [String: [SubagentEntry]] = [:]
    /// 서브에이전트 패널을 보이는지 (새 서브에이전트가 시작되면 켜진다)
    @Published var subPanel = false
    /// 패널에서 고른 서브에이전트
    @Published var subSelected: String?
    /// 이미 본 서브에이전트 (패널을 다시 자동으로 열지 않게)
    var subKnown: Set<String> = []
    /// 마지막 요청을 보낸 시각. 이보다 먼저 끝난 서브에이전트는 목록에서 뺀다
    var subSince: Date?
    /// Git 탭에서 고른 저장소
    @Published var gitRepo: String?
    /// Git 탭 저장소 목록 (탭을 오갈 때 바로 보이도록 남겨 둠)
    @Published var gitRepos: [FoundRepo] = []
    @Published var gitScannedAt: Date?
    /// 저장소별 변경·로그 화면 상태 (다시 들어오면 이전 내용을 먼저 보여 주고 뒤에서 새로 읽음)
    private var gitModels: [String: GitRepo] = [:]
    @MainActor func gitModel(_ path: String) -> GitRepo {
        if let m = gitModels[path] { return m }
        let m = GitRepo(dir: path)
        gitModels[path] = m
        return m
    }

    init(id: String = UUID().uuidString, sessionId: String, cwd: String, profileId: String = Profile.defaultId) {
        self.id = id
        self.sessionId = sessionId
        self.cwd = cwd
        self.profileId = profileId
        terminal = HubTerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        Theme.apply(terminal)
    }

    var displayName: String {
        if let n = assignedName, !n.isEmpty { return n }
        if let n = liveName, !n.isEmpty { return n }
        // Claude 는 터미널 제목 앞에 진행 표시 기호를 붙인다 → 글자부터 자른다
        if let t = terminalTitle?.drop(while: { !$0.isLetter && !$0.isNumber }), !t.isEmpty { return String(t) }
        return (cwd as NSString).lastPathComponent
    }
}

enum Theme {
    static let background = NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1)
    static let foreground = NSColor(srgbRed: 0.90, green: 0.90, blue: 0.91, alpha: 1)
    /// 라이트 모드의 Claude·셸 터미널 색
    static let lightBackground = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    static let lightForeground = NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1)
    /// 터미널 둘레 여백 색 (화면 모드를 따른다)
    static let terminalBackground = NSColor(name: nil) { $0.isDark ? background : lightBackground }

    static func apply(_ t: LocalProcessTerminalView) {
        t.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        t.nativeBackgroundColor = background
        t.nativeForegroundColor = foreground
        t.optionAsMetaKey = false
        (t as? HubTerminalView)?.followAppearance()
    }
}

extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
}

final class AppModel: NSObject, ObservableObject, LocalProcessTerminalViewDelegate {
    static let shared = AppModel()

    @Published private(set) var tabs: [SessionTab] = []
    @Published var selectedId: String? {
        didSet {
            guard selectedId != oldValue else { return }
            // 세션을 고르면 그 세션 프로필의 마지막 선택으로 기억한다
            if let s = selectedId, !s.hasPrefix("profile:"), let pid = profileId(of: s) { selectionByProfile[pid] = s }
            markSelectedRead()
            save(); focusSelected()
        }
    }
    /// 프로필 탭마다 마지막으로 고른 항목
    private var selectionByProfile: [String: String] = [:]
    /// 프로필별 최근 폴더
    @Published private(set) var recentDirsByProfile: [String: [String]] = [:]
    /// 새 세션을 만들 프로필의 최근 폴더
    var recentDirs: [String] { recentDirs(for: newSessionProfile.id) }
    func recentDirs(for profileId: String) -> [String] { recentDirsByProfile[profileId] ?? [] }
    @Published private(set) var hookStatus = "확인 중…"
    @Published private(set) var ready = false
    /// claude 설치 중이면 설치 터미널
    @Published private(set) var installer: LocalProcessTerminalView?
    /// 설치 실패 시 메시지
    @Published private(set) var installError: String?
    /// 앱 밖(iTerm 등)에서 실행 중인 세션
    @Published private(set) var external: [LiveSession] = []
    /// 지난 대화 기록 중 열려 있지 않은 것 (앱·다른 터미널에서 실행 중인 세션 제외, 새것부터)
    @Published private(set) var past: [PastSession] = []
    /// 앱이나 다른 터미널에서 열려 있는 세션의 기록. 목록에는 없지만 검색에서는 함께 찾는다
    @Published private(set) var openSessions: [PastSession] = []
    /// 지난 대화 기록을 처음 다 읽었는지 (그 전에는 사이드바 개수 자리에 스피너)
    @Published private(set) var pastLoaded = false
    /// 최근·전체 세션 화면의 검색어 (두 화면을 오가도 남는다)
    @Published var historyQuery = ""
    /// 기록을 읽는 중이면 겹쳐 읽지 않고, 끝난 뒤 한 번 더 읽는다
    private var pastScanning = false
    private var pastScanAgain = false
    /// 지난 세션이 올린 아티팩트 수 (기록 파일 경로 → 수, 없으면 값 없음)
    @Published private(set) var artifactCounts: [String: Int] = [:]
    /// 아티팩트를 찾아 본 기록 (기록 파일 경로 → 그때의 수정 시각)
    private var artifactChecked: [String: Date] = [:]
    private var artifactScanning = false
    /// 열린 세션의 아티팩트 찾기: 탭 ID → (세션 ID, 기록 파일, 읽은 크기, 이어 읽는 Scanner)
    private var tabArtifacts: [String: (sessionId: String, file: URL, size: Int, scanner: Artifacts.Scanner)] = [:]
    private var tabArtifactsBusy = false
    /// 최근 세션: 지난 기록 중 최근 7일 이내
    static let recentDays: Double = 7
    var recent: [PastSession] {
        let since = Date().addingTimeInterval(-Self.recentDays * 86400)
        return past.filter { $0.modified > since }
    }
    /// 앱 밖 세션의 대화 제목 (sessionId → 제목)
    @Published private(set) var externalTitles: [String: String] = [:]
    /// 창 아래에 잠깐 띄우는 안내
    @Published private(set) var toast: Toast?
    /// 프로필 목록 (Default 가 항상 맨 앞)
    @Published private(set) var profiles: [Profile] = ProfileStore.load()
    /// 세션별 상태줄 정보 (sessionId → 상태)
    @Published private(set) var sessionStatus: [String: SessionStatus] = [:]
    /// 작업 폴더별 git 상태 (폴더 → 상태, 저장소가 아니면 값 없음)
    @Published private(set) var gitInfo: [String: GitInfo] = [:]
    /// git 창을 열어 달라는 요청 (폴더). 메인 창이 받아 창을 열고 지운다
    @Published var gitWindowRequest: String?

    /// 상태 막대 브랜치를 눌렀을 때: dir 의 저장소가 세션 Git 탭 목록에 들어가는 곳(세션을 연 폴더 아래,
    /// 또는 세션을 연 폴더를 품은 저장소)이면 Git 탭에서 그 저장소를 고르고, 아니면 git 창을 띄운다
    func openGit(dir: String, tab: SessionTab) {
        let top = GitRun.run(dir, ["rev-parse", "--show-toplevel"])
        let root = realPath(top.text.trimmingCharacters(in: .whitespacesAndNewlines))
        let base = realPath(tab.cwd)
        let inTab = top.ok && (root == base || root.hasPrefix(base + "/") || base.hasPrefix(root + "/"))
        guard inTab else {
            gitWindowRequest = dir
            return
        }
        tab.gitRepo = root
        tab.pane = .git
        // Git 을 보는 동안 숨은 터미널이 키 입력을 가져가지 않게
        let t = tab.terminal
        if t.window?.firstResponder === t { t.window?.makeFirstResponder(nil) }
    }
    private var gitChecking: Set<String> = []
    private var gitCheckedAt: [String: Date] = [:]
    /// 프로필별 5시간·1주일 사용량 (프로필 id → 사용량)
    @Published private(set) var usage: [String: Usage] = [:]
    /// 프로필별 로그인 상태 (확인 전이면 값 없음)
    @Published private(set) var authStatus: [String: AuthStatus] = [:]
    /// 사이드바에서 보는 프로필 (nil = 전체)
    @Published var profileFilter: String? {
        didSet {
            guard profileFilter != oldValue else { return }
            switchSelection(from: oldValue, to: profileFilter)
            save()
        }
    }

    /// 프로필 탭을 바꿀 때 화면 유지·복원
    /// - 프로필 탭: 그 프로필에서 마지막으로 고른 세션. 없으면 그 프로필의 빈 화면
    /// - 전체 탭: 방금 보던 프로필의 화면을 그대로 둔다 (빈 화면이었으면 트리의 그 프로필 줄)
    private func switchSelection(from old: String?, to new: String?) {
        guard let new else {
            if selectedId == nil, let old { selectedId = Self.profileTag(old) }
            return
        }
        if let s = selectedId, !s.hasPrefix("profile:"), profileId(of: s) == new { return }
        if let saved = selectionByProfile[new], profileId(of: saved) == new {
            selectedId = saved
        } else {
            selectedId = nil
        }
    }

    /// 선택 항목(탭·다른 터미널 세션·최근 세션·트리의 프로필 줄)이 속한 프로필. 없어진 항목이면 nil
    func profileId(of selection: String) -> String? {
        if let t = tabs.first(where: { $0.id == selection }) { return t.profileId }
        if let e = external.first(where: { Self.externalTag($0.sessionId) == selection }) { return e.profileId }
        if selection.hasPrefix("history:") {
            let id = selection.split(separator: ":", maxSplits: 2).dropFirst(2).first.map(String.init) ?? ""
            return profiles.contains { $0.id == id } ? id : nil
        }
        if selection.hasPrefix("profile:") {
            let id = selection.dropFirst("profile:".count).split(separator: "#").first.map(String.init) ?? ""
            return profiles.contains { $0.id == id } ? id : nil
        }
        return nil
    }

    @Published var notifyDone: Bool { didSet { defaults.set(notifyDone, forKey: "notifyDone") } }
    @Published var notifyWaiting: Bool { didSet { defaults.set(notifyWaiting, forKey: "notifyWaiting") } }
    /// 새 세션을 Remote Control 을 켠 채로 시작할지
    @Published var remoteForNew: Bool { didSet { defaults.set(remoteForNew, forKey: "remoteForNew") } }
    /// 설정 창 실험실의 "저장할 때 prettier 적용". 시험 인스턴스는 저장하지 않는다 (CLAUDE_HUB_PRETTIER=1 이면 켠 채로 시작)
    @Published var prettierOnSave: Bool {
        didSet { if !Paths.isTest { defaults.set(prettierOnSave, forKey: "prettierOnSave") } }
    }
    /// 사이드바 사용량을 남은 양으로 보여 줄지 (기본: 사용한 양)
    @Published var usageShowsRemaining: Bool {
        didSet { defaults.set(usageShowsRemaining, forKey: "usageShowsRemaining") }
    }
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

    /// 트리의 프로필·그룹 줄 선택 표식 ("profile:<id>" 또는 "profile:<id>#<그룹>")
    nonisolated static func profileTag(_ id: String, _ part: String? = nil) -> String {
        "profile:" + id + (part.map { "#" + $0 } ?? "")
    }
    /// 트리에서 프로필(또는 그 그룹) 줄을 골랐을 때 그 프로필
    var selectedProfilePage: Profile? {
        guard let s = selectedId, s.hasPrefix("profile:") else { return nil }
        let id = s.dropFirst("profile:".count).split(separator: "#").first.map(String.init) ?? ""
        return profiles.first { $0.id == id }
    }
    func external(for profileId: String) -> [LiveSession] { external.filter { $0.profileId == profileId } }

    /// 사이드바 "최근 세션"·"전체 세션" 줄 선택 표식 ("history:recent:<프로필 id>" / "history:all:<프로필 id>")
    nonisolated static func historyTag(all: Bool, _ profileId: String) -> String {
        "history:" + (all ? "all" : "recent") + ":" + profileId
    }
    /// 최근 / 전체 세션 화면을 보고 있으면 그 종류와 프로필
    var selectedHistory: (all: Bool, profile: Profile)? {
        guard let s = selectedId, s.hasPrefix("history:") else { return nil }
        let parts = s.split(separator: ":", maxSplits: 2).map(String.init)
        guard parts.count == 3, let p = profiles.first(where: { $0.id == parts[2] }) else { return nil }
        return (parts[1] == "all", p)
    }
    /// 프로필의 지난 세션 (all 이 아니면 최근 7일만)
    func pastSessions(all: Bool, profileId: String) -> [PastSession] {
        (all ? past : recent).filter { $0.profileId == profileId }
    }

    // MARK: 프로필별로 거른 목록
    var visibleTabs: [SessionTab] { tabs.filter { profileFilter == nil || $0.profileId == profileFilter } }
    var visibleExternal: [LiveSession] { external.filter { profileFilter == nil || $0.profileId == profileFilter } }
    /// 새 세션을 만들 프로필: 특정 프로필을 보고 있으면 그 프로필, 전체 보기면 Default
    var targetProfile: Profile { profile(profileFilter ?? Profile.defaultId) }
    /// 툴바 프로필 선택상자에서 고른 프로필. ＋·⌘T 로 만드는 새 세션은 이 프로필로 연다 (기본 Default)
    @Published var newSessionProfileId: String = Profile.defaultId {
        didSet { defaults.set(newSessionProfileId, forKey: "newSessionProfile") }
    }
    var newSessionProfile: Profile { profile(newSessionProfileId) }

    func profile(_ id: String) -> Profile { profiles.first { $0.id == id } ?? profiles[0] }
    var selectedExternal: LiveSession? { external.first { Self.externalTag($0.sessionId) == selectedId } }
    nonisolated static func externalTag(_ sid: String) -> String { "ext:" + sid }
    var waitingCount: Int { tabs.filter { $0.running && $0.activity == .waiting }.count }
    /// 독 배지 숫자: 권한 요청 등으로 멈춘 세션 + 보지 않는 사이 작업을 마치고 입력을 기다리는 세션
    var attentionCount: Int { tabs.filter { $0.running && ($0.activity == .waiting || $0.unread) }.count }
    var hasRunning: Bool { tabs.contains { $0.running } }

    private let defaults = UserDefaults.standard
    /// 설정 창 실험실의 "원격 접속". 켜면 툴바에 버튼이 생긴다.
    /// CLAUDE_HUB_REMOTE=1 로 실행하면 켠 채로 시작한다 (개발·시험용).
    /// 시험 인스턴스는 실제 앱과 UserDefaults 를 같이 쓰므로, 켠 상태를 읽지도 저장하지도 않는다
    @Published private(set) var remoteLab = false
    private static let remoteKey = "remoteWebRevealed"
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
        usageShowsRemaining = defaults.bool(forKey: "usageShowsRemaining")
        prettierOnSave = ProcessInfo.processInfo.environment["CLAUDE_HUB_PRETTIER"] == "1"
            || (!Paths.isTest && defaults.bool(forKey: "prettierOnSave"))
        launchAtLogin = SMAppService.mainApp.status == .enabled
        remoteLab = ProcessInfo.processInfo.environment["CLAUDE_HUB_REMOTE"] == "1"
            || (!Paths.isTest && defaults.bool(forKey: Self.remoteKey))
        super.init()
        if let id = defaults.string(forKey: "newSessionProfile"), profiles.contains(where: { $0.id == id }) {
            newSessionProfileId = id
        }
    }

    /// 끄면 서버와 터널도 같이 끊고 원격 접속 창을 닫는다
    func setRemoteLab(_ on: Bool) {
        remoteLab = on
        if !on {
            RemoteHub.shared.setEnabled(false)
            NSApp.windows.filter { $0.isVisible && $0.title == "원격 접속" }.forEach { $0.close() }
        }
        if !Paths.isTest { defaults.set(on, forKey: Self.remoteKey) }
    }

    // MARK: - 시작

    func bootstrap() {
        // 실행 중인 번들을 Launch Services 에 등록해 둔다. zip·DMG 로 받아 옮겨 설치했을 때도
        // 알림·독 아이콘이 지금 이 번들(아이콘 포함)을 가리키게 한다
        if Bundle.main.bundlePath.hasSuffix(".app"), !Paths.isTest {
            LSRegisterURL(Bundle.main.bundleURL as CFURL, true)
        }
        if !Paths.isTest { Notifier.shared.clearStaleIfBuildChanged() }
        Control.start(self)
        Notifier.shared.setup { [weak self] tabId in
            if tabId == UpdateController.notificationTarget {
                UpdateController.shared.promptInstall()
                return
            }
            self?.focus(tabId: tabId)
        }
        UpdateController.shared.start()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.markSelectedRead()
                // 터미널에서 따로 로그인·로그아웃했을 수 있으니 앱으로 돌아올 때 다시 확인한다
                self?.refreshAuth()
            }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: Const.eventNotification, object: nil, queue: .main
        ) { [weak self] note in
            let info = note.userInfo as? [String: String] ?? [:]
            MainActor.assumeIsolated { self?.handleEvent(info) }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: Const.usageNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.loadUsage() }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: Const.statusNotification, object: nil, queue: .main
        ) { [weak self] note in
            let sid = (note.userInfo as? [String: String])?["sessionId"]
            MainActor.assumeIsolated { if let sid { self?.loadStatus(sessionId: sid) } }
        }
        DispatchQueue.global(qos: .utility).async { SessionStatusStore.prune() }
        loadUsage()
        startUsagePolling()
        SubagentWatcher.shared.start()
        Orchestra.shared.start()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshLive()
                self?.refreshSelectedGit()
                self?.scanTabArtifacts()
            }
        }
        resolveClaude(askToInstall: true)
        // 원격 접속을 켜 둔 채로 앱을 껐으면 터널까지 다시 연다
        if remoteLab { RemoteHub.shared.resumeIfEnabled() }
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
                    self.refreshAuth()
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
        recentDirsByProfile = ws.recentDirsByProfile ?? [:]
        recentDirsByProfile[Profile.defaultId] = ws.recentDirs
        selectionByProfile = ws.selectionByProfile ?? [:]
        if let f = ws.profileFilter, profiles.contains(where: { $0.id == f }) { profileFilter = f }
        for s in ws.tabs where s.open {
            // 지워진 프로필의 세션은 복원하지 않는다
            let pid = s.profileId ?? Profile.defaultId
            guard profiles.contains(where: { $0.id == pid }) else { continue }
            let tab = SessionTab(id: s.id, sessionId: s.sessionId, cwd: s.cwd, profileId: pid)
            tab.wantRemote = s.remote ?? false
            tab.conductor = s.conductor ?? false
            tab.parentId = s.parentId
            tab.assignedName = s.name
            tabs.append(tab)
            start(tab)
        }
        // 지휘 세션이 없어진 연주 세션은 보통 세션으로 푼다
        for t in tabs where t.parentId != nil && !tabs.contains(where: { $0.id == t.parentId && $0.conductor }) { t.parentId = nil }
        // 복원이 끝나기 전에는 저장하지 않는다 (빈 목록으로 덮어쓰지 않도록)
        ready = true
        refreshLive()
        // 복원한 세션의 마지막 상태줄 정보·git 상태를 미리 읽어 둔다
        for t in tabs { loadStatus(sessionId: t.sessionId) }
        if let s = ws.selectedId, tabs.contains(where: { $0.id == s }),
           profileFilter == nil || profileId(of: s) == profileFilter {
            selectedId = s
        } else {
            selectedId = visibleTabs.first?.id
        }
        save()
        restored = true
        // 꺼져 있을 때 알림을 눌러 켜졌으면, 세션을 다 복원한 뒤 그 세션으로 간다
        if let id = pendingFocus {
            pendingFocus = nil
            focus(tabId: id)
        }
    }

    // MARK: - 훅

    /// 앱 번들에서 실행될 때만 훅을 등록한다 (swift run 같은 개발 실행은 제외)
    private var hookCommand: String? {
        guard Bundle.main.bundlePath.hasSuffix(".app"), let exe = Bundle.main.executablePath else { return nil }
        return HookInstaller.command(executable: exe)
    }

    /// 모든 프로필의 settings.json 에 훅과 상태줄 중계를 등록한다
    func ensureHooks() {
        guard let cmd = hookCommand, let exe = Bundle.main.executablePath else {
            hookStatus = "개발 실행 중: 훅을 등록하지 않음"
            return
        }
        var failed: [String] = []
        var updated = false
        for p in profiles {
            for result in [
                HookInstaller.sync(command: cmd, events: Const.hookEvents, settings: p.settingsURL),
                StatusLineInstaller.sync(executable: exe, enable: true, settings: p.settingsURL),
            ] {
                switch result {
                case .unchanged: break
                case .updated: updated = true
                case .failed(let msg): failed.append("\(p.name): \(msg)")
                }
            }
        }
        if !failed.isEmpty {
            hookStatus = "훅 등록 실패: " + failed.joined(separator: ", ")
        } else {
            hookStatus = updated ? "훅 등록함 (새로 여는 세션부터 적용)" : "훅 연결됨"
        }
        loadUsage()
    }

    func uninstallHooksAndQuit() {
        for p in profiles { removeHooks(from: p) }
        quitApp()
    }

    /// 이 앱의 훅을 빼고 statusLine 을 원래대로 되돌린다
    private func removeHooks(from profile: Profile) {
        guard let cmd = hookCommand, let exe = Bundle.main.executablePath else { return }
        _ = HookInstaller.sync(command: cmd, events: [], settings: profile.settingsURL)
        _ = StatusLineInstaller.sync(executable: exe, enable: false, settings: profile.settingsURL)
    }

    // MARK: - 사용량

    /// 프로필별 API 조회를 다시 해도 되는 시각 (요청 제한·실패 시 미룸)
    private var usageNextFetch: [String: Date] = [:]
    private var usageTimer: Timer?

    /// 10분마다 사용량 API 를 조회한다. 상태줄로 최근에 받은 값이 있으면 그 프로필은 건너뛴다
    private func startUsagePolling() {
        fetchUsage()
        usageTimer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.fetchUsage() }
        }
    }

    func fetchUsage() {
        let now = Date()
        for p in profiles {
            if let u = usage[p.id], now.timeIntervalSince(u.updatedAt) < 540 { continue }
            if let next = usageNextFetch[p.id], next > now { continue }
            usageNextFetch[p.id] = now.addingTimeInterval(540)
            let (dir, isDefault, id) = (p.configDir, p.isDefault, p.id)
            Task.detached(priority: .utility) {
                let outcome = await UsageAPI.fetch(configDir: dir, isDefault: isDefault)
                await MainActor.run {
                    switch outcome {
                    case .ok(let u):
                        UsageStore.save(u, configDir: dir)
                        self.loadUsage()
                    case .retryAfter(let t):
                        self.usageNextFetch[id] = Date().addingTimeInterval(t)
                    case .unavailable:
                        self.usageNextFetch[id] = Date().addingTimeInterval(900)
                    }
                }
            }
        }
    }

    /// 앱 탭 세션의 상태줄 정보를 읽는다 (다른 세션 것은 무시)
    func loadStatus(sessionId: String) {
        guard tabs.contains(where: { $0.sessionId == sessionId }) else { return }
        let s = SessionStatusStore.load(sessionId: sessionId)
        if sessionStatus[sessionId] != s { sessionStatus[sessionId] = s }
        if let dir = s?.currentDir ?? tabs.first(where: { $0.sessionId == sessionId })?.cwd { refreshGit(dir: dir) }
    }

    /// 보고 있는 세션의 git 상태를 주기적으로 다시 읽는다 (터미널에서 직접 커밋·브랜치 전환한 것도 반영)
    private func refreshSelectedGit() {
        guard NSApp.isActive, let t = selected else { return }
        refreshGit(dir: sessionStatus[t.sessionId]?.currentDir ?? t.cwd)
    }

    /// 작업 폴더의 git 상태를 백그라운드에서 읽는다 (같은 폴더는 5초에 한 번까지)
    func refreshGit(dir: String, force: Bool = false) {
        guard !gitChecking.contains(dir) else { return }
        if !force, let t = gitCheckedAt[dir], Date().timeIntervalSince(t) < 5 { return }
        gitChecking.insert(dir)
        gitCheckedAt[dir] = Date()
        DispatchQueue.global(qos: .utility).async {
            let info = GitInfo.read(dir: dir)
            DispatchQueue.main.async {
                self.gitChecking.remove(dir)
                if self.gitInfo[dir] != info { self.gitInfo[dir] = info }
            }
        }
    }

    /// 상태줄 중계·API 조회가 저장해 둔 프로필별 사용량을 읽는다
    func loadUsage() {
        var next: [String: Usage] = [:]
        for p in profiles {
            if let u = UsageStore.load(configDir: p.configDir) { next[p.id] = u }
        }
        if next != usage { usage = next }
    }

    // MARK: - 프로필

    /// 새 프로필을 만든다. copyFrom 이 있으면 고른 항목을 복사하고 경로를 치환한다.
    /// 실패한 항목 목록을 돌려준다
    @discardableResult
    func createProfile(name: String, copyFrom source: Profile?, options: [CopyOption], login: Bool) -> [String] {
        let folder = ProfileStore.folderName(for: name, existing: profiles)
        let dir = ProfileStore.root.appendingPathComponent(folder)
        let profile = Profile(id: UUID().uuidString.lowercased(), name: name, configDir: dir.path)
        var errors: [String] = []
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            return ["폴더를 만들지 못했어요: \(error.localizedDescription)"]
        }
        if let source { errors = ProfileCopier.copy(options, from: source, to: profile) }
        profiles.append(profile)
        ProfileStore.save(profiles)
        ensureHooks()
        profileFilter = profile.id
        refreshAuth(profile)
        if login { self.login(profile) }
        return errors
    }

    /// 프로필 이름을 바꾼다 (Default 포함, 폴더는 그대로). 안 되면 이유를 돌려준다
    func renameProfile(_ id: String, to newName: String) -> String? {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { return "프로필을 찾지 못했어요" }
        guard !name.isEmpty else { return "이름을 입력하세요" }
        if profiles.contains(where: { $0.id != id && $0.name == name }) { return "같은 이름의 프로필이 있어요" }
        guard profiles[i].name != name else { return nil }
        profiles[i].name = name
        ProfileStore.save(profiles)
        return nil
    }

    /// 프로필 순서를 바꾼다: id 프로필을 target 자리로 옮긴다 (Default 는 맨 앞 고정)
    func moveProfile(_ id: String, to target: String) {
        guard id != Profile.defaultId, id != target,
              let from = profiles.firstIndex(where: { $0.id == id }),
              let to = profiles.firstIndex(where: { $0.id == target })
        else { return }
        var list = profiles
        let p = list.remove(at: from)
        list.insert(p, at: max(1, to))
        profiles = list
        ProfileStore.save(profiles)
    }

    /// 열린 세션 순서를 바꾼다. order 는 일부 탭(보이는 탭·한 프로필의 탭)의 새 순서이고,
    /// 그 탭들이 차지하던 자리에 새 순서대로 다시 채운다 (다른 탭의 위치는 그대로)
    func reorderTabs(_ order: [String]) {
        let ids = Set(order)
        guard ids.count == order.count else { return }
        let slots = tabs.indices.filter { ids.contains(tabs[$0].id) }
        guard slots.count == order.count else { return }
        let byId = Dictionary(uniqueKeysWithValues: tabs.map { ($0.id, $0) })
        var list = tabs
        for (slot, id) in zip(slots, order) { list[slot] = byId[id]! }
        guard list.map(\.id) != tabs.map(\.id) else { return }
        tabs = list
        save()
    }

    /// 이미 있는 설정 폴더를 프로필로 등록한다 (삭제했던 프로필 되살리기 등). 실패하면 이유를 돌려준다
    func registerProfile(name: String, folder: URL, login: Bool) -> String? {
        let path = folder.standardizedFileURL.path
        if path == Paths.defaultClaudeDir.standardizedFileURL.path { return "Default 프로필 폴더예요" }
        if profiles.contains(where: { URL(fileURLWithPath: $0.configDir).standardizedFileURL.path == path }) {
            return "이미 등록된 폴더예요"
        }
        let profile = Profile(id: UUID().uuidString.lowercased(), name: name, configDir: path)
        profiles.append(profile)
        ProfileStore.save(profiles)
        ensureHooks()
        profileFilter = profile.id
        refreshLive()
        refreshRecent()
        refreshAuth(profile)
        if login { self.login(profile) }
        return nil
    }

    /// 로그인 창 (claude auth login 실행 중)
    @Published private(set) var loginSession: LoginSession?

    /// 프로필에 로그인한다. 세션을 열지 않는 claude auth login 을 써서 폴더 신뢰 확인이 나오지 않는다
    func login(_ profile: Profile) {
        let term = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 760, height: 420))
        Theme.apply(term)
        term.processDelegate = self
        loginSession = LoginSession(profile: profile, terminal: term)
        var env = claude.environment
        env.merge(profile.environment) { _, new in new }
        term.startProcess(
            executable: claude.claudePath, args: ["auth", "login"],
            environment: env.map { "\($0.key)=\($0.value)" },
            execName: "claude", currentDirectory: NSHomeDirectory())
    }

    /// 프로필 로그인 상태를 백그라운드에서 확인한다 (profile 이 nil 이면 전부)
    func refreshAuth(_ profile: Profile? = nil) {
        guard claude.installed else { return }
        let targets = profile.map { [$0] } ?? profiles
        let base = claude
        for p in targets {
            var env = base.environment
            env.merge(p.environment) { _, new in new }
            let id = p.id
            DispatchQueue.global(qos: .utility).async {
                let status = AuthStatus.check(claudePath: base.claudePath, environment: env)
                if status == nil { NSLog("[ClaudeHub] 로그인 상태 확인 실패: \(p.name) (\(base.claudePath))") }
                DispatchQueue.main.async {
                    if let status, self.authStatus[id] != status { self.authStatus[id] = status }
                }
            }
        }
    }

    func closeLogin() {
        if let t = loginSession?.terminal, t.process.running { t.terminate() }
        loginSession = nil
    }

    /// 프로필을 목록에서 지운다 (Default 는 불가). 설정 폴더는 그대로 남긴다
    func deleteProfile(_ profile: Profile) {
        guard !profile.isDefault else { return }
        let mine = tabs.filter { $0.profileId == profile.id }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "‘\(profile.name)’ 프로필을 삭제할까요?"
        let folder = URL(fileURLWithPath: profile.configDir).standardizedFileURL
        // 다른 프로필 폴더를 품고 있는 폴더면 지우지 않는다
        let others = profiles.filter { $0.id != profile.id }
            .map { URL(fileURLWithPath: $0.configDir).standardizedFileURL.path }
        let canTrash = Self.canTrashProfileFolder(folder)
            && !others.contains { $0 == folder.path || $0.hasPrefix(folder.path + "/") }
        var info = "Claude Hub 목록에서 지워요. 체크하지 않으면 설정 폴더 \(shortPath(profile.configDir)) 는 그대로 남아요."
        if canTrash { info += "\n폴더를 함께 지우면 휴지통으로 옮겨요 (대화 기록·설정 포함, 휴지통에서 되살릴 수 있음)." }
        let running = mine.filter(\.running)
        if !running.isEmpty { info += "\n\n실행 중인 세션 \(running.count)개를 종료합니다." }
        alert.informativeText = info
        if canTrash {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "설정 폴더도 함께 삭제 (휴지통으로)"
            alert.suppressionButton?.state = .off
        }
        alert.addButton(withTitle: "삭제")
        alert.addButton(withTitle: "취소")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let trashFolder = canTrash && alert.suppressionButton?.state == .on

        for t in mine {
            if t.running { t.terminal.terminate() }
            tabs.removeAll { $0.id == t.id }
        }
        if let sel = selectedId, !tabs.contains(where: { $0.id == sel }) { selectedId = visibleTabs.first?.id }
        profiles.removeAll { $0.id == profile.id }
        if newSessionProfileId == profile.id { newSessionProfileId = Profile.defaultId }
        ProfileStore.save(profiles)
        if profileFilter == profile.id { profileFilter = nil }
        external.removeAll { $0.profileId == profile.id }
        past.removeAll { $0.profileId == profile.id }
        if trashFolder {
            // 세션이 다 끝난 뒤에 옮긴다 (끝나는 중에 폴더에 다시 쓰지 않도록)
            trashWhenStopped(folder, sessions: running, name: profile.name, deadline: Date().addingTimeInterval(3))
        } else {
            // 남겨 둔 폴더의 settings.json 에서 이 앱의 훅을 빼고 statusLine 을 되돌린다 (앱이 더 이상 그 세션을 보지 않으므로)
            removeHooks(from: profile)
        }
        save()
        updateBadge()
    }

    /// 프로필 폴더를 휴지통으로 옮겨도 되는지: 실제 폴더이고, Default·홈·그 위 폴더가 아니어야 한다
    static func canTrashProfileFolder(_ folder: URL) -> Bool {
        let path = folder.resolvingSymlinksInPath().path
        let home = Paths.userHome.resolvingSymlinksInPath().path
        let protected = [Paths.defaultClaudeDir.resolvingSymlinksInPath().path, home, "/"]
        guard !protected.contains(path), !home.hasPrefix(path + "/") else { return false }
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue
    }

    private func trashWhenStopped(_ folder: URL, sessions: [SessionTab], name: String, deadline: Date) {
        if sessions.contains(where: { $0.terminal.process.running }) && Date() < deadline {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                self.trashWhenStopped(folder, sessions: sessions, name: name, deadline: deadline)
            }
            return
        }
        do {
            try FileManager.default.trashItem(at: folder, resultingItemURL: nil)
            showToast(Toast(message: "‘\(name)’ 프로필 폴더를 휴지통으로 옮겼어요"))
        } catch {
            showToast(Toast(message: "폴더를 휴지통으로 옮기지 못했어요: \(error.localizedDescription)"))
        }
    }

    // MARK: - 세션 열기·닫기

    /// 로그인 안 된 것으로 확인된 프로필 (확인 전이면 false)
    func needsLogin(_ profile: Profile) -> Bool { authStatus[profile.id]?.loggedIn == false }

    /// 로그인 안 된 프로필이면 새 세션 대신 로그인 창을 띄우고 true
    private func redirectToLogin(_ p: Profile) -> Bool {
        guard needsLogin(p) else { return false }
        showToast(Toast(message: "‘\(p.name)’ 프로필은 로그인한 뒤에 세션을 만들 수 있어요"))
        login(p)
        return true
    }

    func newSession(in dir: String, profile: Profile? = nil) {
        let p = profile ?? newSessionProfile
        if redirectToLogin(p) { return }
        let tab = SessionTab(sessionId: UUID().uuidString.lowercased(), cwd: dir, profileId: p.id)
        tab.wantRemote = remoteForNew
        tabs.append(tab)
        addRecent(dir, profileId: p.id)
        start(tab)
        selectedId = tab.id
        save()
    }

    func chooseFolderAndCreate(profile: Profile? = nil) {
        if redirectToLogin(profile ?? newSessionProfile) { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "여기서 세션 시작"
        let p = profile ?? newSessionProfile
        panel.message = profiles.count > 1
            ? "Claude 세션을 시작할 폴더를 고르세요 (프로필: \(p.name))"
            : "Claude 세션을 시작할 폴더를 고르세요"
        if let last = recentDirs(for: p.id).first { panel.directoryURL = URL(fileURLWithPath: last) }
        if panel.runModal() == .OK, let url = panel.url { newSession(in: url.path, profile: p) }
    }

    /// 대화 기록이 있으면 --resume, 없으면 같은 ID 로 새로 시작
    func start(_ tab: SessionTab) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: tab.cwd, isDirectory: &isDir), isDir.boolValue else {
            tab.startError = "폴더가 없습니다: \(tab.cwd)"
            tab.ended = .killed
            return
        }
        let profile = profile(tab.profileId)
        let resume = Transcript.exists(sessionId: tab.sessionId, in: profile.projectsDir)
        var args = resume ? ["--resume", tab.sessionId] : ["--session-id", tab.sessionId]
        if tab.wantRemote { args.append("--remote-control") }
        if tab.conductor {
            // 지휘 도구: 앱 실행 파일을 MCP 서버로 띄운다. 토큰은 띄울 때마다 새로
            let token = UUID().uuidString
            tab.conductorToken = token
            let config: [String: Any] = ["mcpServers": [OrchestraMCP.server: [
                "type": "stdio",
                "command": Bundle.main.executablePath ?? CommandLine.arguments[0],
                "args": [OrchestraMCP.flag],
                "env": ["CLAUDE_HUB_SOCKET": Orchestra.socketPath, "CLAUDE_HUB_CONDUCTOR": token],
            ]]]
            if let d = try? JSONSerialization.data(withJSONObject: config), let json = String(data: d, encoding: .utf8) {
                // 폴더 신뢰(trust_folder)만 빼고 미리 허락한다. 그 도구는 지휘 세션에서 사용자가 권한 확인 창으로 허락해야 실행된다
                let allowed = OrchestraMCP.tools.compactMap { $0["name"] as? String }
                    .filter { !OrchestraMCP.needsApproval.contains($0) }
                    .map { "mcp__\(OrchestraMCP.server)__\($0)" }
                args += ["--mcp-config", json, "--allowedTools", allowed.joined(separator: ",")]
            }
        }
        // 연주 세션의 첫 지시는 실행 인자로 넘긴다 (막 뜬 터미널에 입력하면 꼬일 수 있다)
        if !resume, let task = tab.initialTask { args += ["--", task] }
        tab.initialTask = nil
        var env = claude.environment
        env.merge(profile.environment) { _, new in new }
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
    func resume(sessionId: String, cwd: String, profileId: String = Profile.defaultId, remote: Bool = false) {
        if let t = tabs.first(where: { $0.sessionId == sessionId }) {
            selectedId = t.id
            return
        }
        let tab = SessionTab(sessionId: sessionId, cwd: cwd, profileId: profileId)
        tab.wantRemote = remote
        tabs.append(tab)
        addRecent(cwd, profileId: profileId)
        start(tab)
        past.removeAll { $0.sessionId == sessionId }
        selectedId = tab.id
        save()
    }

    func resume(_ past: PastSession) { resume(sessionId: past.sessionId, cwd: past.cwd, profileId: past.profileId) }

    /// 검색으로 찾은 세션이 지금 어디에 열려 있는지
    enum OpenPlace { case tab(String), terminal(LiveSession) }
    func openPlace(_ p: PastSession) -> OpenPlace? {
        if let t = tabs.first(where: { $0.sessionId == p.sessionId }) { return .tab(t.id) }
        return external.first { $0.sessionId == p.sessionId }.map { .terminal($0) }
    }

    /// 열려 있으면 그 세션으로 가고(다른 터미널이면 물어보고 가져온다), 아니면 이어서 연다. 같은 세션을 두 번 실행하지 않게
    func open(_ p: PastSession) {
        switch openPlace(p) {
        case .tab(let id): focus(tabId: id)
        case .terminal(let s): adopt([s])
        case nil: resume(p)
        }
    }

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
                resume(sessionId: s.sessionId, cwd: s.cwd ?? NSHomeDirectory(), profileId: s.profileId, remote: s.isRemote)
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
        // 이 세션의 파일 탭에 저장하지 않은 파일이 있으면 먼저 묻는다
        if CodeViewer.available, tab.files.tabs.contains(where: { CodeViewer.shared.dirty.contains($0.path) }) {
            Task {
                guard await CodeViewer.shared.confirmClose(tab.files.tabs.map(\.path), what: "세션 닫기") else { return }
                close(tab)
            }
            return
        }
        let kids = children(of: tab)
        if !kids.isEmpty {
            // 지휘 세션을 닫으면 연주 세션도 함께 닫는다 (지휘 없이 남은 연주 세션이 생기지 않게)
            let alert = NSAlert()
            alert.messageText = "‘\(tab.displayName)’ 지휘 세션을 닫을까요?"
            alert.informativeText = "이 세션이 연 연주 세션 \(kids.count)개도 함께 닫혀요."
            alert.addButton(withTitle: "함께 닫기")
            alert.addButton(withTitle: "취소")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            kids.forEach(closeChild)
            if tab.running { tab.terminal.terminate() }
        } else if tab.running {
            let alert = NSAlert()
            alert.messageText = "‘\(tab.displayName)’ 세션을 닫을까요?"
            alert.informativeText = "실행 중인 Claude 를 종료합니다. 닫은 세션은 다음 실행 때 다시 열지 않습니다."
            alert.addButton(withTitle: "닫기")
            alert.addButton(withTitle: "취소")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            tab.terminal.terminate()
        }
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        Task { @MainActor in tab.closeShells() }
        // 같은 프로필 탭 안에서 옆 세션을 고른다
        let list = visibleTabs
        let i = list.firstIndex { $0.id == tab.id } ?? 0
        tabs.remove(at: index)
        if selectedId == tab.id {
            let rest = visibleTabs
            selectedId = rest.isEmpty ? nil : rest[min(i, rest.count - 1)].id
        }
        save()
        updateBadge()
        refreshRecent()
    }

    func closeSelected() { if let t = selected { close(t) } }
    func reopenSelected() { if let t = selected { reopen(t) } }

    func selectOffset(_ offset: Int) {
        let list = visibleTabs
        guard !list.isEmpty else { return }
        let i = list.firstIndex { $0.id == selectedId } ?? 0
        selectedId = list[(i + offset + list.count) % list.count].id
    }

    /// ⌘1~9 로 고를 세션: 연주 세션은 지휘 세션을 따라다니니 번호에서 뺀다
    var numberedTabs: [SessionTab] { visibleTabs.filter { $0.parentId == nil } }

    func select(index: Int) {
        let list = numberedTabs
        if list.indices.contains(index) { selectedId = list[index].id }
    }

    private func focusSelected() {
        // Git 탭을 보고 있으면 숨은 터미널이 키 입력을 가져가지 않게 둔다
        guard let tab = selected, tab.pane == .terminal, !tab.locked else { return }
        let t = tab.terminal
        DispatchQueue.main.async { t.window?.makeFirstResponder(t) }
    }

    private func addRecent(_ dir: String, profileId: String) {
        var list = recentDirs(for: profileId)
        list.removeAll { $0 == dir }
        list.insert(dir, at: 0)
        recentDirsByProfile[profileId] = Array(list.prefix(10))
    }

    // MARK: - 종료

    /// 열린 탭 목록을 저장한 뒤 세션을 모두 끈다. 다음 실행 때 --resume 으로 다시 연다
    /// 셸에서 알아낸 PATH 등이 담긴 실행 환경 (언어 서버 설치·실행용)
    var toolEnvironment: [String: String] { claude.environment }
    /// 프로필의 계정으로 Claude 에 한 번 묻기 (지난 대화 자연어 검색)
    func claudeAsk(profileId: String) -> ClaudeAsk {
        var env = claude.environment
        env.merge(profile(profileId).environment) { _, new in new }
        return ClaudeAsk(path: claude.claudePath, environment: env)
    }

    func prepareQuit(completion: @escaping () -> Void) {
        save()
        quitting = true
        // 원격 접속(터널·접속한 기기)을 먼저 끊고 세션을 끝낸다
        RemoteHub.shared.shutdown()
        LanguageServers.shared.stopAll()
        let running = tabs.filter { $0.terminal.process.running }
        running.forEach { $0.terminal.terminate() }
        let deadline = Date().addingTimeInterval(3)
        func wait() {
            let left = running.filter { $0.terminal.process.running }
            if (left.isEmpty && !RemoteHub.shared.closing) || Date() > deadline {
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
                         remote: $0.wantRemote ? true : nil,
                         profileId: $0.profileId == Profile.defaultId ? nil : $0.profileId,
                         conductor: $0.conductor ? true : nil, parentId: $0.parentId, name: $0.assignedName)
            },
            selectedId: selectedId,
            recentDirs: recentDirs(for: Profile.defaultId),
            recentDirsByProfile: recentDirsByProfile.filter { $0.key != Profile.defaultId && !$0.value.isEmpty },
            profileFilter: profileFilter,
            selectionByProfile: selectionByProfile.filter { tabs.map(\.id).contains($0.value) }))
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
            if let login = self.loginSession, login.terminal === source {
                if exitCode == 0 {
                    self.loginSession = nil
                    self.showToast(Toast(message: "‘\(login.profile.name)’ 프로필에 로그인했어요"))
                    self.fetchUsage()
                } else {
                    login.failed = true
                }
                self.refreshAuth(login.profile)
                return
            }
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
            // 지휘 켜기·끄기로 다시 띄우는 중
            if tab.restartPending {
                tab.restartPending = false
                tab.terminal.feed(text: "\r\n")
                self.start(tab)
                self.save()
                return
            }
            let state = Registry.load().sessions[tab.sessionId]?.state
            tab.ended = (state == nil || state == .open) ? .killed : state
            tab.activity = .idle
            tab.waitingMessage = nil
            // /exit·Ctrl+C 두 번처럼 직접 끝낸 세션은 탭을 닫고 잠깐 안내만 한다 (최근 세션에 남음).
            // 비정상 종료는 탭을 남겨 화면의 오류를 볼 수 있게 한다
            if tab.ended == .exited || exitCode == 0 {
                self.showToast(Toast(
                    message: "‘\(tab.displayName)’ 세션을 종료했어요",
                    sessionId: tab.sessionId, cwd: tab.cwd, profileId: tab.profileId))
                self.remove(tab)
                return
            }
            self.save()
            self.updateBadge()
            self.refreshRecent()
        }
    }

    // MARK: - 오케스트레이션

    /// 이 지휘 세션이 연 연주 세션
    func children(of tab: SessionTab) -> [SessionTab] { tabs.filter { $0.parentId == tab.id } }

    /// 사이드바에서 세션이 속할 프로필: 연주 세션은 프로필이 달라도 지휘 세션 쪽에 붙는다
    func sidebarProfile(_ t: SessionTab) -> String {
        t.parentId.flatMap { id in tabs.first { $0.id == id }?.profileId } ?? t.profileId
    }

    /// 사이드바에 보일 세션 (nil = 전체). 프로필로 걸러 보면 그 프로필 세션과, 그 프로필 지휘 세션의 연주 세션
    func sidebarTabs(profileId: String?) -> [SessionTab] {
        ordered(tabs.filter { profileId == nil || sidebarProfile($0) == profileId || $0.profileId == profileId })
    }

    /// 사이드바 순서: 연주 세션을 지휘 세션 바로 아래로 모은다 (지휘 세션이 목록에 없으면 제자리)
    func ordered(_ list: [SessionTab]) -> [SessionTab] {
        let ids = Set(list.map(\.id))
        var out: [SessionTab] = []
        for t in list where t.parentId == nil || !ids.contains(t.parentId!) {
            out.append(t)
            out += list.filter { $0.parentId == t.id }
        }
        return out
    }

    /// 지휘 세션으로 새로 연다
    func newConductorSession(in dir: String, profile: Profile? = nil) {
        let p = profile ?? newSessionProfile
        if redirectToLogin(p) { return }
        let tab = SessionTab(sessionId: UUID().uuidString.lowercased(), cwd: dir, profileId: p.id)
        tab.conductor = true
        tabs.append(tab)
        addRecent(dir, profileId: p.id)
        start(tab)
        selectedId = tab.id
        save()
    }

    func chooseFolderAndCreateConductor() {
        let p = newSessionProfile
        if redirectToLogin(p) { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "여기서 지휘 세션 시작"
        panel.message = "지휘 세션을 시작할 폴더를 고르세요. 지휘 세션은 연주 세션을 열어 일을 맡길 수 있어요"
        if let last = recentDirs(for: p.id).first { panel.directoryURL = URL(fileURLWithPath: last) }
        if panel.runModal() == .OK, let url = panel.url { newConductorSession(in: url.path, profile: p) }
    }

    /// 지휘 켜기·끄기. 실행 중이면 --resume 으로 다시 띄워 도구를 붙이거나 뗀다 (대화는 이어진다)
    func setConductor(_ tab: SessionTab, _ on: Bool) {
        guard tab.conductor != on, tab.parentId == nil else { return }
        // 연주 세션이 남아 있으면 지휘를 끌 수 없다 (지휘 없이 남은 연주 세션이 생기지 않게)
        if !on, !children(of: tab).isEmpty { return }
        tab.conductor = on
        if tab.running {
            tab.restartPending = true
            tab.terminal.terminate()
        } else {
            reopen(tab)
        }
        save()
    }

    /// 지휘 세션이 연주 세션을 연다. 지휘 세션 아래(마지막 연주 세션 뒤)에 붙인다
    @discardableResult
    func openChild(of parent: SessionTab, folder: String, profile: Profile, task: String?, name: String?) -> SessionTab {
        let tab = SessionTab(sessionId: UUID().uuidString.lowercased(), cwd: folder, profileId: profile.id)
        tab.parentId = parent.id
        tab.initialTask = task
        tab.assignedName = name
        let anchor = tabs.lastIndex { $0.parentId == parent.id } ?? tabs.firstIndex { $0 === parent } ?? tabs.count - 1
        tabs.insert(tab, at: min(anchor + 1, tabs.count))
        start(tab)
        // 첫 지시가 실행 인자로 들어가 바로 일을 시작한다
        if tab.running, task != nil { tab.activity = .working }
        save()
        return tab
    }

    /// 열려 있는 일반 세션을 지휘 세션 아래 연주 세션으로 넣을 수 있는지. 안 되면 이유
    func attachBlock(_ tab: SessionTab, to parent: SessionTab) -> String? {
        guard parent.conductor, parent.id != tab.id, tab.parentId == nil, !tab.conductor else { return "넣을 수 없는 세션" }
        if tab.running, children(of: parent).filter(\.running).count >= Orchestra.maxChildren {
            return "연주 세션 \(Orchestra.maxChildren)개가 다 찼어요"
        }
        return nil
    }

    /// 사용자가 고른 일반 세션을 지휘 세션 아래로 넣는다. 다시 띄우지 않고 묶기만 한다
    func attach(_ tab: SessionTab, to parent: SessionTab) {
        guard attachBlock(tab, to: parent) == nil, let from = tabs.firstIndex(where: { $0 === tab }) else { return }
        // 넣기 전 일은 지휘 세션 소식으로 알리지 않는다 (지금 입력을 기다리는 중이면 알린다)
        tab.reportedDone = tab.doneSeq
        if !(tab.running && tab.activity == .waiting) { tab.reportedWait = tab.waitSeq }
        tab.reportedEnd = !tab.running
        tabs.remove(at: from)
        let anchor = tabs.lastIndex { $0.parentId == parent.id } ?? tabs.firstIndex { $0 === parent } ?? tabs.count - 1
        tabs.insert(tab, at: min(anchor + 1, tabs.count))
        tab.manual = false
        tab.parentId = parent.id
        save()
        updateBadge()
    }

    /// 묻지 않고 연주 세션을 끝내고 닫는다
    func closeChild(_ tab: SessionTab) {
        if tab.running { tab.terminal.terminate() }
        remove(tab)
    }

    /// 확인 없이 탭을 목록에서 뺀다
    private func remove(_ tab: SessionTab) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        tabs.remove(at: index)
        if selectedId == tab.id { selectedId = visibleTabs.first?.id }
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
        let before = tab.activity
        if let r = Registry.load().sessions[sid] {
            tab.activity = r.activity
            tab.waitingMessage = r.waitingMessage
        }
        // 오케스트레이션: 지휘 세션의 wait 가 알아채도록 센다
        if tab.activity == .waiting, before != .waiting { tab.waitSeq += 1 }
        if event == "Stop" || event == "StopFailure" {
            if event == "Stop" { tab.lastReply = info["reply"] }
            tab.lastStopFailed = event == "StopFailure"
            tab.doneSeq += 1
            Orchestra.shared.childStopped(tab)
        }
        updateBadge()

        if event == "UserPromptSubmit", let p = info["prompt"] { tab.lastPrompt = p }
        if event == "UserPromptSubmit" { tab.subSince = Date() }

        // 지금 보고 있는 탭이면 알리지 않는다. 앱이 앞에 있어도 Mac 을 한동안 쓰지 않았거나 화면이 잠겼으면 자리에 없는 것으로 본다
        // (폰으로 보는 동안 Mac 에 이 탭이 띄워져 있다고 푸시가 빠지지 않게)
        let watching = NSApp.isActive && selectedId == tab.id && !Self.macAway
        // 보지 않는 사이 작업을 마쳤으면 독 배지에 센다. 다시 일을 시작하면 지운다
        switch event {
        case "Stop" where !watching: tab.unread = true
        case "UserPromptSubmit", "SessionStart", "SessionEnd": tab.unread = false
        default: break
        }
        updateBadge()
        guard !watching else { return }
        // 연주 세션의 완료·실패는 지휘 세션이 받아 정리하므로 알리지 않는다. 지휘 세션이 끝날 때 한 번만 알린다
        // (직접 조작 중이면 사용자가 맡은 것이니 알린다)
        let quiet = tab.parentId != nil && !tab.manual
        switch event {
        case "Stop" where notifyDone && !quiet:
            Notifier.shared.post(title: "✅ 작업 완료 · \(tab.displayName)", subtitle: promptLine(tab),
                                 body: info["reply"].flatMap(replyPreview).map { "🤖 " + $0 } ?? "📁 " + shortPath(tab.cwd), tabId: tab.id)
            // 웹 푸시는 잠금 화면에 보이므로 요청·답변 내용은 넣지 않는다
            RemoteHub.shared.notify("done", tab: tab, title: "✅ 작업 완료 · \(tab.displayName)", body: "작업을 마쳤어요.")
        case "StopFailure" where notifyDone && !quiet:
            Notifier.shared.post(title: "❌ 작업 실패 · \(tab.displayName)", subtitle: promptLine(tab),
                                 body: "📁 " + shortPath(tab.cwd), tabId: tab.id)
            RemoteHub.shared.notify("failed", tab: tab, title: "❌ 작업 실패 · \(tab.displayName)", body: "작업이 실패했어요.")
        case "PermissionRequest" where notifyWaiting,
             "Notification" where notifyWaiting && info["notificationType"] != "idle_prompt":
            // PermissionRequest 와 Notification(permission_prompt) 이 연달아 오므로 한 번만 알린다
            if let last = lastWaitingNotice[tab.id], Date().timeIntervalSince(last) < 10 { return }
            lastWaitingNotice[tab.id] = Date()
            Notifier.shared.post(
                title: "✋ 입력 필요 · \(tab.displayName)", subtitle: promptLine(tab),
                body: "🔐 " + (info["message"] ?? "응답을 기다리고 있어요"), tabId: tab.id)
            RemoteHub.shared.notify("waiting", tab: tab, title: "✋ 입력 필요 · \(tab.displayName)", body: "🔐 " + (info["message"] ?? "응답을 기다리고 있어요"))
        default:
            break
        }
    }

    /// 알림 부제목: 마지막으로 보낸 요청을 한 줄로. 앱을 다시 켠 뒤라 모르면 기록 파일에서 읽는다
    private func promptLine(_ tab: SessionTab) -> String? {
        if tab.lastPrompt == nil {
            tab.lastPrompt = Transcript.lastPrompt(sessionId: tab.sessionId, in: profile(tab.profileId).projectsDir)
        }
        guard let p = tab.lastPrompt else { return nil }
        let line = oneLine(p)
        return line.isEmpty ? nil : "💬 " + line
    }

    /// 알림 본문: Claude 답변 앞부분. 마크다운 기호·코드 블록·표를 걷어내 읽을 수 있는 글만 남긴다
    private func replyPreview(_ reply: String) -> String? {
        var lines: [String] = []
        var inCode = false
        for raw in reply.split(separator: "\n", omittingEmptySubsequences: true) {
            var l = raw.trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("```") { inCode.toggle(); continue }
            if inCode || l.hasPrefix("|") || l.allSatisfy({ "-*_=".contains($0) }) { continue }
            while let f = l.first, "#>-*+".contains(f) { l = String(l.dropFirst()).trimmingCharacters(in: .whitespaces) }
            l = l.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            if !l.isEmpty { lines.append(l) }
            if lines.joined().count > 200 { break }
        }
        let text = lines.joined(separator: " ")
        return text.isEmpty ? nil : String(text.prefix(200))
    }

    private func oneLine(_ s: String) -> String {
        let t = s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        return t.count > 80 ? String(t.prefix(80)) + "…" : t
    }

    /// 세션 이름과 Remote Control 연결 여부는 ~/.claude/sessions 에서 읽는다
    /// 앱 밖에서 실행 중인 세션도 같이 찾는다
    private func refreshLive() {
        guard ready else { return }
        var live: [String: LiveSession] = [:]
        for p in profiles {
            for (sid, var l) in LiveSessions.scan(p.sessionsDir) {
                l.profileId = p.id
                live[sid] = l
            }
        }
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

    /// 지난 대화 기록 목록 (파일을 읽으므로 백그라운드에서. 한 번 읽은 파일은 바뀌지 않았으면 다시 읽지 않는다)
    func refreshRecent() {
        guard ready else { return }
        guard !pastScanning else { pastScanAgain = true; return }
        pastScanning = true
        lastRecentScan = Date()
        let exclude = adopting
        let ext = external.map { ($0.sessionId, profile($0.profileId).projectsDir) }
        let roots = profiles.map { ($0.id, $0.projectsDir) }
        DispatchQueue.global(qos: .utility).async {
            var list: [PastSession] = []
            for (pid, root) in roots {
                list += History.all(in: root, excluding: exclude).map { var p = $0; p.profileId = pid; return p }
            }
            list.sort { $0.modified > $1.modified }
            var titles: [String: String] = [:]
            for (sid, root) in ext { titles[sid] = History.title(sessionId: sid, in: root) }
            DispatchQueue.main.async {
                if titles != self.externalTitles { self.externalTitles = titles }
                let mine = Set(self.tabs.map(\.sessionId)).union(self.external.map(\.sessionId))
                let filtered = list.filter { !mine.contains($0.sessionId) }
                if filtered != self.past { self.past = filtered }
                let open = list.filter { mine.contains($0.sessionId) }
                if open != self.openSessions { self.openSessions = open }
                if !self.pastLoaded { self.pastLoaded = true }
                self.scanArtifacts()
                self.pastScanning = false
                if self.pastScanAgain {
                    self.pastScanAgain = false
                    self.refreshRecent()
                }
            }
        }
    }

    /// 열린 세션마다 아티팩트 수를 센다. 기록 파일이 커졌을 때만 늘어난 부분을 이어 읽는다
    private func scanTabArtifacts() {
        guard !tabArtifactsBusy, !tabs.isEmpty else { return }
        tabArtifactsBusy = true
        let jobs = tabs.map { ($0.id, $0.sessionId, profile($0.profileId).projectsDir) }
        let known = tabArtifacts
        DispatchQueue.global(qos: .utility).async {
            var found: [String: (sessionId: String, file: URL, size: Int, scanner: Artifacts.Scanner)] = [:]
            var lists: [String: [Artifacts.Item]] = [:]
            for (id, sid, root) in jobs {
                // 세션 ID 가 바뀌었으면 (예: /clear) 새 기록 파일부터
                var e = known[id].flatMap { $0.sessionId == sid ? $0 : nil }
                if e == nil, let f = Transcript.file(sessionId: sid, in: root) { e = (sid, f, -1, Artifacts.Scanner(f)) }
                guard var entry = e else { continue }
                let size = (try? FileManager.default.attributesOfItem(atPath: entry.file.path))?[.size] as? Int ?? -1
                if size != entry.size {
                    lists[id] = autoreleasepool { entry.scanner.read() }
                    entry.size = size
                }
                found[id] = entry
            }
            DispatchQueue.main.async {
                self.tabArtifacts = found
                for (id, list) in lists {
                    guard let t = self.tabs.first(where: { $0.id == id }) else { continue }
                    t.artifacts = list
                    if t.artifactCount != list.count { t.artifactCount = list.count }
                }
                self.tabArtifactsBusy = false
            }
        }
    }

    /// 지난 세션마다 아티팩트가 있는지 최근 것부터 찾는다.
    /// 기록을 통째로 훑어(1GB 에 몇 초) 목록보다 오래 걸리므로 목록을 보여 준 뒤 따로 하고, 바뀌지 않은 기록은 다시 보지 않는다
    private func scanArtifacts() {
        guard !artifactScanning else { return }
        let todo = past.filter { artifactChecked[$0.file.path] != $0.modified }
        guard !todo.isEmpty else { return }
        artifactScanning = true
        DispatchQueue.global(qos: .utility).async {
            for p in todo {
                let n = autoreleasepool { Artifacts.find(in: p.file).count }
                DispatchQueue.main.async {
                    self.artifactChecked[p.file.path] = p.modified
                    let new = n > 0 ? n : nil
                    if self.artifactCounts[p.file.path] != new { self.artifactCounts[p.file.path] = new }
                }
            }
            DispatchQueue.main.async {
                self.artifactScanning = false
                self.scanArtifacts()  // 찾는 동안 목록이 바뀌었으면 이어서
            }
        }
    }

    /// 알림을 눌렀을 때: 그 세션 탭으로 가고 창을 앞으로 가져온다
    func focus(tabId: String) {
        // 앱이 막 켜져 아직 세션을 복원하기 전이면 복원 뒤로 미룬다
        guard restored else {
            pendingFocus = tabId
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        if let tab = tabs.first(where: { $0.id == tabId }) {
            // 다른 프로필만 보고 있으면 그 세션의 프로필로 바꿔야 사이드바에 보인다
            if let f = profileFilter, f != tab.profileId { profileFilter = tab.profileId }
            // 알림(입력 필요·완료)은 터미널을 봐야 하니 대화·Git 탭을 보고 있었어도 터미널로 돌린다
            tab.pane = .terminal
            selectedId = tab.id
            let t = tab.terminal
            DispatchQueue.main.async { t.window?.makeFirstResponder(t) }
        }
        NSApp.activate(ignoringOtherApps: true)
        // 최소화했거나 다른 창 뒤에 있으면 메인 창을 앞으로
        if let w = NSApp.windows.first(where: { $0.canBecomeMain }) {
            if w.isMiniaturized { w.deminiaturize(nil) }
            w.makeKeyAndOrderFront(nil)
        }
    }

    /// 저장된 세션 목록을 복원했는지
    private var restored = false
    /// 복원 전에 알림을 눌러 들어온 세션 탭 ID
    private var pendingFocus: String?

    // MARK: 알림·배지 테스트

    @Published private(set) var testPending = false
    /// 테스트 배지를 띄운 상태 (앱으로 돌아오면 지움)
    private var testBadge = false

    /// 5초 뒤 실제와 같은 경로로 알림을 보내고 독 배지를 붙인다
    func testNotification() {
        testPending = true
        // 누른 순간 보고 있던 세션으로 보낸다 (5초 사이에 다른 세션으로 옮겨도)
        let tab = selected
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            self.testPending = false
            // 세션을 보고 있었다면 알림을 눌렀을 때 그 세션으로 돌아오는지도 확인할 수 있다
            // 실제 알림과 같은 모양으로: 제목에 세션 이름, 부제목에 마지막 요청
            Notifier.shared.post(title: "✅ 작업 완료 · " + (tab?.displayName ?? "알림 테스트"),
                                 subtitle: tab.flatMap { self.promptLine($0) } ?? "💬 알림 테스트",
                                 body: "🤖 알림 테스트예요. 누르면 이 세션으로 이동해요", tabId: tab?.id)
            // 실제와 같게: 세션을 골라 두고 테스트했으면 그 세션의 '완료'로 센다 (그 세션에 들어가면 지워짐)
            if !NSApp.isActive {
                if let tab { tab.unread = true } else { self.testBadge = true }
            }
            self.updateBadge()
        }
    }

    /// 보고 있는 탭의 '작업 완료' 표시를 지운다
    func markSelectedRead() {
        if testBadge { testBadge = false; updateBadge() }
        guard NSApp.isActive, let t = selected, t.unread else { return }
        t.unread = false
        updateBadge()
    }

    func updateBadge() {
        let n = attentionCount + (testBadge ? 1 : 0)
        NSApp.dockTile.badgeLabel = n > 0 ? "\(n)" : nil
        objectWillChange.send()
        checkQuitAfterWork()
    }

    // MARK: - 작업 중 종료 막기

    /// 작업 중이거나 입력을 기다리는 세션 (끄면 진행 중인 작업이 끊긴다)
    var busyTabs: [SessionTab] { tabs.filter { $0.running && ($0.activity == .working || $0.activity == .waiting) } }
    /// 작업이 끝나면 종료하기로 한 상태
    @Published private(set) var quitAfterWork = false
    /// 재시동·로그아웃·시스템 종료 때문에 종료하는 중 (macOS 가 앱 종료 전에 알려 준다)
    private var poweringOff = false
    /// 확인 없이 끈다 (업데이트 설치처럼 이미 따로 확인받은 경우)
    var forceQuit = false
    private var powerObserver: NSObjectProtocol?

    /// Mac 앞에 사람이 없는 것 같은지: 2분 넘게 키보드·마우스 입력이 없거나 화면이 잠겼다
    static var macAway: Bool {
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        let locked = (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
        return idle > 120 || locked
    }

    /// 종료 요청 때 작업 중인 세션이 있으면 물어본다. 지금 끄면 true
    func confirmQuitWithBusySessions() -> Bool {
        if powerObserver == nil {
            powerObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.poweringOff = true } }
        }
        let busy = busyTabs
        if forceQuit || busy.isEmpty { return true }
        let powerOff = poweringOff
        poweringOff = false
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "작업 중인 세션이 \(busy.count)개 있어요"
        var info = busy.map { "• \($0.displayName) — \($0.activity == .waiting ? "입력 필요" : "작업 중")" }
            .joined(separator: "\n")
        info += "\n\n지금 끄면 진행 중인 작업이 중단돼요."
        if powerOff {
            info += "\n'끝나면 종료'를 고르면 재시동·로그아웃을 멈추고, 작업이 끝나면 앱을 끈 뒤 알려 드려요."
        }
        alert.informativeText = info
        alert.addButton(withTitle: "끝나면 종료")
        alert.addButton(withTitle: "지금 종료")
        alert.addButton(withTitle: "취소")
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            quitAfterWorkForPowerOff = powerOff
            quitAfterWork = true
            return false
        case .alertSecondButtonReturn:
            return true
        default:
            return false
        }
    }

    /// 재시동 중에 '끝나면 종료'를 골랐는지 (끝난 뒤 다시 재시동하라고 알려 준다)
    private var quitAfterWorkForPowerOff = false

    func cancelQuitAfterWork() { quitAfterWork = false }

    /// 기다리던 작업이 모두 끝났으면 앱을 끈다
    private func checkQuitAfterWork() {
        guard quitAfterWork, busyTabs.isEmpty else { return }
        quitAfterWork = false
        if quitAfterWorkForPowerOff {
            Notifier.shared.post(title: "작업이 모두 끝났어요", subtitle: nil,
                                 body: "Claude Hub 를 종료했어요. 이제 재시동·로그아웃할 수 있어요.", tabId: nil)
        }
        quitApp(force: true)
    }
}

/// 프로필 로그인 창 상태
final class LoginSession: ObservableObject, Identifiable {
    let id = UUID()
    let profile: Profile
    let terminal: LocalProcessTerminalView
    @Published var failed = false

    init(profile: Profile, terminal: LocalProcessTerminalView) {
        self.profile = profile
        self.terminal = terminal
    }
}

/// 잠깐 띄우는 안내. 세션 정보가 있으면 "다시 열기" 를 보여 준다
struct Toast: Equatable {
    let id = UUID()
    let message: String
    var sessionId: String?
    var cwd: String?
    var profileId = Profile.defaultId
}

/// 앱 종료 요청.
/// GCD 메인 큐 블록 안에서 NSApp.terminate 를 부르면, 종료 처리(.terminateLater)가 그 블록 안에서
/// 런루프를 돌며 기다리는 동안 메인 큐의 다른 블록(세션 종료 확인)이 실행되지 못해 멈춘다.
/// 그래서 큐가 아닌 런루프에서 실행되도록 넘긴다
/// force: 작업 중인 세션 확인 없이 끈다 (업데이트 설치 등 이미 따로 확인받은 경우)
@MainActor
func quitApp(force: Bool = false) {
    if force { AppModel.shared.forceQuit = true }
    RunLoop.main.perform(inModes: [.common]) { NSApp.terminate(nil) }
}

func shortPath(_ path: String) -> String {
    // 시험 모드면 임시 홈을 ~ 로 줄인다
    let home = Paths.userHome.path
    return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
}
