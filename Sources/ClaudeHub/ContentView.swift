import AppKit
import SwiftTerm
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if let term = model.installer {
            InstallerView(terminal: term)
        } else {
            main
        }
    }

    private var main: some View {
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 200, ideal: 250, max: 360)
        } detail: {
            if let tab = model.selected {
                SessionDetail(tab: tab)
            } else if let ext = model.selectedExternal {
                ExternalDetail(session: ext)
            } else if let past = model.selectedRecent {
                RecentDetail(past: past)
            } else {
                EmptyState()
            }
        }
        .overlay(alignment: .bottom) { ToastView() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) { RemoteToggle() }
            ToolbarItem(placement: .primaryAction) { NewSessionMenu() }
        }
        .navigationTitle(model.selected?.displayName
            ?? model.selectedExternal.map(model.name)
            ?? model.selectedRecent?.displayName
            ?? "Claude Hub")
    }
}

/// Claude Code 설치 화면 (공식 설치 스크립트 실행 과정을 그대로 보여 줌)
private struct InstallerView: View {
    @EnvironmentObject var model: AppModel
    let terminal: LocalProcessTerminalView

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if model.installError == nil { ProgressView().controlSize(.small) }
                Text(model.installError ?? "Claude Code 설치 중…").font(.headline)
                Spacer()
                if model.installError != nil {
                    Button("다시 시도") { model.installClaude() }.keyboardShortcut(.defaultAction)
                    Button("종료") { quitApp() }
                }
            }
            .padding(12)
            TerminalHost(terminal: terminal)
                .padding(.leading, 12).padding(.trailing, 4).padding(.vertical, 8)
                .background(SwiftUI.Color(nsColor: Theme.background))
        }
    }
}

/// 창 아래에 잠깐 떴다 사라지는 안내
private struct ToastView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ZStack {
            if let t = model.toast {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text(t.message).lineLimit(1)
                    if let sid = t.sessionId, let cwd = t.cwd {
                        Button("다시 열기") {
                            model.dismissToast()
                            model.resume(sessionId: sid, cwd: cwd)
                        }
                        .buttonStyle(.link)
                    }
                    Button { model.dismissToast() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .shadow(radius: 8, y: 2)
                .padding(.bottom, 24)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .id(t.id)
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.toast)
    }
}

// MARK: - 사이드바

private struct Sidebar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List(selection: $model.selectedId) {
            Section("세션") {
                ForEach(model.tabs) { tab in
                    SessionRow(tab: tab)
                        .tag(tab.id)
                        .contextMenu {
                            if !tab.running { Button("다시 열기") { model.reopen(tab) } }
                            Button("Finder 에서 폴더 열기") { openInFinder(tab.cwd) }
                            Button("세션 ID 복사") { copy(tab.sessionId) }
                            Divider()
                            Button("세션 닫기") { model.close(tab) }
                        }
                }
            }
            if !model.external.isEmpty {
                Section {
                    ForEach(model.external, id: \.sessionId) { s in
                        ExternalRow(session: s)
                            .tag(AppModel.externalTag(s.sessionId))
                            .contextMenu {
                                Button("앱으로 가져오기") { model.adopt([s]) }
                                if let cwd = s.cwd { Button("Finder 에서 폴더 열기") { openInFinder(cwd) } }
                                Button("세션 ID 복사") { copy(s.sessionId) }
                            }
                    }
                } header: {
                    HStack {
                        Text("다른 터미널에서 실행 중")
                        Spacer()
                        Button("모두 가져오기") { model.adopt(model.external) }
                            .buttonStyle(.borderless).font(.caption)
                    }
                }
            }
            if !model.recent.isEmpty {
                Section("최근 세션") {
                    ForEach(model.recent) { p in
                        RecentRow(past: p)
                            .tag(AppModel.recentTag(p.sessionId))
                            .contextMenu {
                                Button("이어서 열기") { model.resume(p) }
                                Button("Finder 에서 폴더 열기") { openInFinder(p.cwd) }
                                Button("세션 ID 복사") { copy(p.sessionId) }
                            }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { UpdateBanner() }
        .overlay {
            if model.tabs.isEmpty && model.external.isEmpty && model.recent.isEmpty && model.ready {
                Text("열린 세션이 없어요").foregroundStyle(.secondary)
            } else if !model.ready {
                ProgressView("지난 세션 여는 중…").controlSize(.small)
            }
        }
    }
}

private struct SessionRow: View {
    @ObservedObject var tab: SessionTab

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Circle().fill(color).frame(width: 8, height: 8).padding(.top, 5)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(tab.displayName).lineLimit(1)
                    if tab.remote {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.caption2).foregroundStyle(.blue)
                            .help("Remote Control 연결됨")
                    }
                }
                Text(shortPath(tab.cwd)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if tab.running, tab.activity == .waiting {
                    Text(tab.waitingMessage ?? "입력 필요").font(.caption).foregroundStyle(.orange).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Text(label).font(.caption2).foregroundStyle(color)
        }
        .padding(.vertical, 2)
    }

    private var color: SwiftUI.Color {
        guard tab.running else { return .secondary.opacity(0.5) }
        switch tab.activity {
        case .waiting: return .orange
        case .working: return .green
        case .idle: return .gray
        }
    }

    private var label: String {
        guard tab.running else { return "종료됨" }
        switch tab.activity {
        case .waiting: return "입력 필요"
        case .working: return "작업 중"
        case .idle: return ""
        }
    }
}

/// Finder 새 창으로 폴더를 연다.
/// NSWorkspace.open 이나 그냥 새 창을 만드는 방식은 폴더마다 저장된 창 크기를 써서,
/// 처음 여는 폴더는 작게 뜬다. 그래서 창 크기를 직접 정한다:
/// 열린 Finder 창이 있으면 맨 앞 창과 같은 크기(살짝 비켜서), 없으면 화면의 70% 크기로 가운데에.
/// Finder 제어 권한을 거부하면 기존 방식으로 연다
func openInFinder(_ path: String) {
    let escaped = path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    // AppleScript 의 bounds 는 주 화면 왼쪽 위 기준 {left, top, right, bottom}
    var fallback = "{100, 100, 1100, 750}"
    if let screen = NSScreen.screens.first, let visible = NSScreen.main?.visibleFrame {
        let w = visible.width * 0.7, h = visible.height * 0.7
        let left = visible.minX + (visible.width - w) / 2
        let top = screen.frame.maxY - visible.maxY + (visible.height - h) / 2
        fallback = "{\(Int(left)), \(Int(top)), \(Int(left + w)), \(Int(top + h))}"
    }
    let source = """
    tell application "Finder"
        set b to \(fallback)
        if (count of Finder windows) > 0 then
            set {l, t, r, bt} to bounds of Finder window 1
            set b to {l + 24, t + 24, r + 24, bt + 24}
        end if
        set w to make new Finder window to (POSIX file "\(escaped)" as alias)
        set bounds of w to b
        activate
    end tell
    """
    var error: NSDictionary?
    NSAppleScript(source: source)?.executeAndReturnError(&error)
    if let error {
        NSLog("[ClaudeHub] Finder 열기 실패: \(error)")
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }
}

private func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

private struct ExternalRow: View {
    @EnvironmentObject var model: AppModel
    let session: LiveSession

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "terminal").font(.caption).foregroundStyle(.secondary).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(model.name(session)).lineLimit(1)
                    if session.isRemote {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.caption2).foregroundStyle(.blue)
                            .help("Remote Control 연결됨")
                    }
                }
                Text(shortPath(session.cwd ?? "")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if session.status == "busy" {
                Text("작업 중").font(.caption2).foregroundStyle(.green)
            }
        }
        .padding(.vertical, 2)
    }
}

private struct RecentRow: View {
    let past: PastSession

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "clock.arrow.circlepath").font(.caption).foregroundStyle(.secondary).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(past.displayName).lineLimit(1)
                Text(shortPath(past.cwd)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Text(past.modified, format: .relative(presentation: .numeric))
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

/// 사이드바에서 앱 밖 세션·지난 세션을 골랐을 때 보이는 안내
private struct InfoCard<Actions: View>: View {
    let icon: String
    let title: String
    let lines: [(String, String)]
    let note: String
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: icon).font(.system(size: 40)).foregroundStyle(.secondary)
            Text(title).font(.title2).bold().multilineTextAlignment(.center)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                ForEach(lines, id: \.0) { k, v in
                    GridRow {
                        Text(k).foregroundStyle(.secondary)
                        Text(v).textSelection(.enabled)
                    }
                }
            }
            .font(.callout)
            Text(note).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack { actions }.controlSize(.large)
        }
        .padding(40)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ExternalDetail: View {
    @EnvironmentObject var model: AppModel
    let session: LiveSession

    var body: some View {
        InfoCard(
            icon: "terminal", title: model.name(session),
            lines: [
                ("폴더", shortPath(session.cwd ?? "")),
                ("상태", session.status == "busy" ? "작업 중" : "대기"),
                ("Remote Control", session.isRemote ? "연결됨" : "연결 안 됨"),
                ("시작", session.startedAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "-"),
                ("PID", "\(session.pid)"),
            ],
            note: "iTerm 같은 다른 터미널에서 실행 중인 세션이에요.\n가져오면 그 터미널의 Claude 를 종료하고 같은 대화를 앱에서 이어서 엽니다."
        ) {
            Button("앱으로 가져오기") { model.adopt([session]) }.keyboardShortcut(.defaultAction)
            if model.external.count > 1 {
                Button("모두 가져오기 (\(model.external.count))") { model.adopt(model.external) }
            }
        }
    }
}

private struct RecentDetail: View {
    @EnvironmentObject var model: AppModel
    let past: PastSession

    var body: some View {
        InfoCard(
            icon: "clock.arrow.circlepath", title: past.displayName,
            lines: [
                ("폴더", shortPath(past.cwd)),
                ("마지막 사용", past.modified.formatted(date: .abbreviated, time: .shortened)),
                ("세션 ID", past.sessionId),
            ],
            note: "지금은 실행 중이 아닌 대화예요. 열면 claude --resume 으로 이어서 시작합니다."
        ) {
            Button("이어서 열기") { model.resume(past) }.keyboardShortcut(.defaultAction)
        }
    }
}

// MARK: - 세션 화면

private struct SessionDetail: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var tab: SessionTab

    var body: some View {
        TerminalHost(terminal: tab.terminal)
            // 글자가 창·사이드바 가장자리에 붙지 않도록 터미널 둘레에 여백을 둔다
            .padding(.leading, 12)
            .padding(.trailing, 4)
            .padding(.vertical, 8)
            .background(SwiftUI.Color(nsColor: Theme.background))
            .overlay(alignment: .bottom) {
                if !tab.running {
                    EndedBanner(tab: tab)
                }
            }
    }
}

private struct EndedBanner: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var tab: SessionTab

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: tab.startError == nil ? "stop.circle" : "exclamationmark.triangle")
            Text(message)
            Spacer()
            if tab.startError == nil {
                Button("다시 열기") { model.reopen(tab) }.keyboardShortcut(.defaultAction)
            }
            Button("탭 닫기") { model.close(tab) }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .padding(16)
    }

    private var message: String {
        if let e = tab.startError { return e }
        switch tab.ended {
        case .exited: return "세션을 종료했어요. 다음 실행 때는 다시 열지 않아요."
        case .cleared: return "세션이 새 대화로 넘어갔어요."
        default: return "세션이 종료됐어요."
        }
    }
}

/// 탭마다 만들어 둔 터미널 뷰를 바꿔 끼우는 컨테이너 (탭을 바꿔도 터미널 내용이 유지됨)
private struct TerminalHost: NSViewRepresentable {
    let terminal: LocalProcessTerminalView

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ container: NSView, context: Context) {
        guard terminal.superview !== container else { return }
        container.subviews.forEach { $0.removeFromSuperview() }
        terminal.frame = container.bounds
        terminal.autoresizingMask = [.width, .height]
        container.addSubview(terminal)
        DispatchQueue.main.async { terminal.window?.makeFirstResponder(terminal) }
    }
}

// MARK: - 새 세션

/// 새 세션을 Remote Control 을 켠 채로 시작할지. 켜져 있으면 버튼이 눌린 상태로 강조된다
struct RemoteToggle: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Toggle(isOn: $model.remoteForNew) {
            Label("새 세션 Remote Control", systemImage: "antenna.radiowaves.left.and.right")
        }
        .toggleStyle(.button)
        .help(model.remoteForNew
              ? "새 세션을 Remote Control 을 켠 채로 시작해요 (켜짐)"
              : "새 세션을 Remote Control 없이 시작해요 (꺼짐)")
    }
}

struct NewSessionMenu: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Menu {
            Button("폴더 선택…") { model.chooseFolderAndCreate() }
            if !model.recentDirs.isEmpty {
                Divider()
                Section("최근 폴더") {
                    ForEach(model.recentDirs, id: \.self) { dir in
                        Button(shortPath(dir)) { model.newSession(in: dir) }
                    }
                }
            }
        } label: {
            Label("새 세션", systemImage: "plus")
        } primaryAction: {
            model.chooseFolderAndCreate()
        }
        .help("새 세션 (⌘T)")
    }
}

private struct EmptyState: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96)
            Text("Claude Hub").font(.title2).bold()
            Text("폴더를 골라 Claude 세션을 시작하세요.\n앱을 껐다 켜도 열려 있던 세션을 이어서 엽니다.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            HStack {
                Button("새 세션…") { model.chooseFolderAndCreate() }
                    .keyboardShortcut(.defaultAction)
                if !model.external.isEmpty {
                    Button("실행 중인 세션 \(model.external.count)개 가져오기") { model.adopt(model.external) }
                }
            }
            .controlSize(.large)
            if !model.recentDirs.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("최근 폴더").font(.caption).foregroundStyle(.secondary)
                    ForEach(model.recentDirs.prefix(5), id: \.self) { dir in
                        Button(shortPath(dir)) { model.newSession(in: dir) }.buttonStyle(.link)
                    }
                }
                .padding(.top, 8)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 새 버전이 있을 때 사이드바 아래에 뜨는 안내. 설치는 눌러야만 한다
private struct UpdateBanner: View {
    @EnvironmentObject var updates: UpdateController

    var body: some View {
        if let tag = updates.available {
            Button { updates.promptInstall() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(.blue)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("새 버전 \(tag)").font(.callout).bold()
                        Text(updates.busy ? (updates.status ?? "") : "눌러서 설치").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(10)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .disabled(updates.busy)
            .padding(8)
        }
    }
}

// MARK: - 설정

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var updates: UpdateController

    var body: some View {
        Form {
            Section("알림") {
                Toggle("작업 완료 알림", isOn: $model.notifyDone)
                Toggle("입력 필요 알림", isOn: $model.notifyWaiting)
                Text("보고 있는 세션의 알림은 띄우지 않아요.").font(.caption).foregroundStyle(.secondary)
            }
            Section("새 세션") {
                Toggle("Remote Control 켜고 시작", isOn: $model.remoteForNew)
                Text("켜 두면 새 세션을 claude --remote-control 로 시작해 폰·웹에서 바로 이어 쓸 수 있어요. 툴바의 안테나 버튼으로도 바꿀 수 있어요.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("실행") {
                Toggle("로그인 시 실행", isOn: $model.launchAtLogin)
                Text("켜 두면 재부팅 후 지난 세션을 자동으로 다시 엽니다.").font(.caption).foregroundStyle(.secondary)
            }
            Section("업데이트") {
                LabeledContent("현재 버전", value: updates.currentVersion)
                Toggle("새 버전 자동 확인", isOn: $updates.autoCheck)
                Text("새 버전이 있으면 알려만 드려요. 설치는 직접 눌러야 하고, 세션은 다시 시작할 때 이어서 열립니다.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button(updates.busy ? "확인 중…" : "지금 확인") { updates.check(manual: true) }
                        .disabled(updates.busy)
                    if updates.available != nil {
                        Button("설치…") { updates.promptInstall() }.disabled(updates.busy)
                    }
                    if let s = updates.status {
                        Text(s).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            Section("Claude Code 훅") {
                LabeledContent("상태", value: model.hookStatus)
                HStack {
                    Button("다시 확인") { model.ensureHooks() }
                    Button("훅 제거하고 종료", role: .destructive) { model.uninstallHooksAndQuit() }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .padding(.vertical, 8)
    }
}
