import AppKit
import SwiftTerm
import SwiftUI

/// 셸 패널의 셸 하나. 세션 폴더에서 로그인 셸을 띄운다
@MainActor
final class ShellSession: NSObject, ObservableObject, Identifiable, LocalProcessTerminalViewDelegate {
    let id = UUID().uuidString
    let number: Int
    let terminal = ShellTerminalView(frame: NSRect(x: 0, y: 0, width: 900, height: 400))
    @Published var title: String?
    var onExit: (() -> Void)?

    init(number: Int, cwd: String, environment: [String: String]) {
        self.number = number
        super.init()
        terminal.processDelegate = self
        let shell = environment["SHELL"] ?? "/bin/zsh"
        let dir = FileManager.default.fileExists(atPath: cwd) ? cwd : NSHomeDirectory()
        terminal.startProcess(
            executable: shell, args: ["-l"],
            environment: environment.map { "\($0.key)=\($0.value)" },
            execName: (shell as NSString).lastPathComponent, currentDirectory: dir)
    }

    var name: String {
        if let t = title?.trimmingCharacters(in: .whitespaces), !t.isEmpty { return t }
        return "\(shellName) \(number)"
    }
    private var shellName: String { ((ProcessInfo.processInfo.environment["SHELL"] ?? "zsh") as NSString).lastPathComponent }

    func close() { if terminal.process.running { terminal.terminate() } }

    nonisolated func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    nonisolated func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        DispatchQueue.main.async { self.title = title }
    }
    nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    nonisolated func processTerminated(source: TerminalView, exitCode: Int32?) {
        DispatchQueue.main.async { self.onExit?() }
    }
}

/// 세션 하나의 셸 목록 (VS Code 의 터미널 패널처럼 여러 개를 열어 두고 오간다)
@MainActor
final class ShellPanel: ObservableObject {
    @Published private(set) var shells: [ShellSession] = []
    @Published var selected: String?
    private var count = 0

    var current: ShellSession? { shells.first { $0.id == selected } ?? shells.last }

    @discardableResult
    func add(cwd: String, environment: [String: String]) -> ShellSession {
        count += 1
        let s = ShellSession(number: count, cwd: cwd, environment: environment)
        s.onExit = { [weak self, weak s] in if let s { self?.remove(s) } }
        shells.append(s)
        selected = s.id
        return s
    }

    /// 셸을 끝내고 목록에서 뺀다. 고른 셸이었으면 옆 셸을 고른다
    func close(_ s: ShellSession) {
        s.onExit = nil
        s.close()
        remove(s)
    }

    func closeAll() { shells.forEach { $0.onExit = nil; $0.close() }; shells = []; selected = nil }

    private func remove(_ s: ShellSession) {
        guard let i = shells.firstIndex(where: { $0.id == s.id }) else { return }
        shells.remove(at: i)
        if selected == s.id { selected = shells.isEmpty ? nil : shells[min(i, shells.count - 1)].id }
    }

    func step(_ n: Int) {
        guard let cur = current, let i = shells.firstIndex(where: { $0.id == cur.id }), shells.count > 1 else { return }
        selected = shells[(i + n + shells.count) % shells.count].id
    }
}

/// 셸 터미널: Claude 와 달리 테마 문제가 없어 앱 화면 모드(라이트·다크)를 따른다
final class ShellTerminalView: HubTerminalView {
    static let lightBackground = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    static let lightForeground = NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1)

    override init(frame: CGRect) {
        super.init(frame: frame)
        Theme.apply(self)
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 미지원") }

    var isDark: Bool { effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        nativeBackgroundColor = isDark ? Theme.background : Self.lightBackground
        nativeForegroundColor = isDark ? Theme.foreground : Self.lightForeground
        caretColor = isDark ? .systemGray : .darkGray
        needsDisplay = true
    }
}

/// 세션 화면의 "셸" 탭: 위에 셸 목록, 아래에 고른 셸
struct SessionShellPane: View {
    @ObservedObject var tab: SessionTab
    @ObservedObject var panel: ShellPanel
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            ShellTabBar(panel: panel, add: add)
            Divider()
            ZStack {
                if panel.shells.isEmpty {
                    VStack(spacing: 10) {
                        Text("열린 셸이 없어요").foregroundStyle(.secondary)
                        Button("새 셸 열기") { add() }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                // Claude 터미널처럼 컨테이너 하나에 고른 셸을 바꿔 끼운다 (고르지 않은 셸도 계속 돈다)
                if let s = panel.current { ShellHost(shell: s) }
            }
        }
        .onAppear { if panel.shells.isEmpty { add() } else { focus() } }
        .onChange(of: panel.selected) { _ in focus() }
        // ⌃⇧` 새 셸 (VS Code 와 같은 키), ⌃Tab·⌃⇧Tab 은 셸 사이 이동. 터미널이 컨트롤 키를 먼저 가져가 직접 받는다
        .background(KeyMonitor { e in
            let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
            switch (e.keyCode, mods) {
            case (50, [.control, .shift]): add()
            case (48, [.control]): panel.step(1)
            case (48, [.control, .shift]): panel.step(-1)
            default: return false
            }
            return true
        })
    }

    private func add() {
        var env = model.toolEnvironment
        env.merge(model.profile(tab.profileId).environment) { _, new in new }
        // Claude 안에서 앱을 띄운 경우 그 표시가 셸에 새지 않게 한다
        for k in ["CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT"] { env[k] = nil }
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "ClaudeHub"
        let dir = model.sessionStatus[tab.sessionId]?.currentDir ?? tab.cwd
        panel.add(cwd: dir, environment: env)
    }

    private func focus() {
        guard let t = panel.current?.terminal else { return }
        DispatchQueue.main.async { t.window?.makeFirstResponder(t) }
    }
}

private struct ShellHost: View {
    @ObservedObject var shell: ShellSession
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        TerminalHost(terminal: shell.terminal)
            .padding(.leading, 12).padding(.trailing, 4).padding(.vertical, 8)
            .background(SwiftUI.Color(nsColor: scheme == .dark ? Theme.background : ShellTerminalView.lightBackground))
    }
}

private struct ShellTabBar: View {
    @ObservedObject var panel: ShellPanel
    let add: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(panel.shells) { s in ShellTabItem(shell: s, panel: panel) }
                }
                .padding(.horizontal, 6)
            }
            Button(action: add) { Image(systemName: "plus").frame(width: 26, height: 22).contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .help("새 셸 (⌃⇧`)")
                .accessibilityLabel("새 셸")
            Button { panel.current.map(panel.close) } label: {
                Image(systemName: "trash").frame(width: 26, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(panel.shells.isEmpty)
            .help("고른 셸 끝내기")
            .accessibilityLabel("고른 셸 끝내기")
            .padding(.trailing, 6)
        }
        .frame(height: 30)
    }
}

private struct ShellTabItem: View {
    @ObservedObject var shell: ShellSession
    @ObservedObject var panel: ShellPanel
    @State private var hover = false

    var body: some View {
        let on = shell.id == panel.current?.id
        HStack(spacing: 4) {
            Image(systemName: "terminal").font(.caption)
            Text(shell.name).lineLimit(1).font(.callout)
            Button { panel.close(shell) } label: {
                Image(systemName: "xmark").font(.caption2.weight(.semibold)).frame(width: 14, height: 14)
            }
            .buttonStyle(.plain)
            .opacity(on || hover ? 1 : 0)
            .accessibilityLabel("\(shell.name) 끝내기")
        }
        .padding(.leading, 8).padding(.trailing, 4).padding(.vertical, 3)
        .background(on ? SwiftUI.Color.secondary.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 5))
        .foregroundStyle(on ? .primary : .secondary)
        .contentShape(Rectangle())
        .onTapGesture { panel.selected = shell.id }
        .onHover { hover = $0 }
        .contextMenu {
            Button("끝내기") { panel.close(shell) }
            Button("다른 셸 모두 끝내기") { panel.shells.filter { $0.id != shell.id }.forEach(panel.close) }
        }
        .frame(maxWidth: 200)
    }
}

/// 이 뷰가 있는 창의 키 입력을 먼저 본다. 처리하면 true 를 돌려 이벤트를 삼킨다
struct KeyMonitor: NSViewRepresentable {
    let handle: (NSEvent) -> Bool

    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ v: Catcher, context: Context) { v.handle = handle }

    final class Catcher: NSView {
        var handle: ((NSEvent) -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard let self, let w = self.window, e.window === w, w.attachedSheet == nil, !e.isARepeat else { return e }
                return self.handle?(e) == true ? nil : e
            }
        }

        deinit { if let m = monitor { NSEvent.removeMonitor(m) } }
    }
}
