import AppKit
import SwiftUI

/// 프로필 추가 창: 이름, 설정 복사(항목별 선택), 만든 뒤 로그인
struct AddProfileSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    /// false: 새 프로필, true: 기존 폴더 등록
    @State private var registering = false
    @State private var folders: [URL] = []
    @State private var folder: URL?
    @State private var copySettings = true
    @State private var sourceId = Profile.defaultId
    @State private var options: [CopyOption] = []
    @State private var login = true

    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }
    private var nameTaken: Bool { model.profiles.contains { $0.name == trimmed } }
    private var folderName: String { ProfileStore.folderName(for: trimmed, existing: model.profiles) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("프로필 추가").font(.title2).bold().padding([.horizontal, .top], 20)
            Picker("", selection: $registering) {
                Text("새 프로필").tag(false)
                Text("기존 폴더 등록").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 20).padding(.top, 12)

            if registering { registerForm } else { createForm }

            HStack {
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(registering ? "등록" : "만들기") { registering ? register() : create() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty || nameTaken || (registering && folder == nil))
            }
            .padding(20)
        }
        .frame(width: 520, height: 640)
        .onAppear {
            reload()
            folders = ProfileStore.unregisteredFolders(model.profiles)
        }
        .onChange(of: sourceId) { _ in reload() }
    }

    // MARK: 기존 폴더 등록

    private var registerForm: some View {
        Form {
            Section {
                if folders.isEmpty {
                    Text("\(shortPath(ProfileStore.root.path)) 에 등록되지 않은 폴더가 없어요")
                        .foregroundStyle(.secondary)
                }
                ForEach(folders, id: \.self) { url in
                    Button { pick(url) } label: {
                        HStack {
                            Image(systemName: folder == url ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(folder == url ? SwiftUI.Color.accentColor : SwiftUI.Color.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(url.lastPathComponent)
                                Text(folderSummary(url)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Button("다른 폴더 선택…") { chooseOther() }
                if let f = folder, !folders.contains(f) {
                    LabeledContent("선택한 폴더", value: shortPath(f.path))
                }
            } header: {
                Text("등록할 설정 폴더")
            } footer: {
                Text("삭제했던 프로필 폴더를 고르면 설정·대화 기록·로그인을 그대로 이어 써요.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                TextField("이름", text: $name)
                if nameTaken {
                    Text("같은 이름의 프로필이 있어요").font(.caption).foregroundStyle(.red)
                }
                Toggle("등록한 뒤 로그인 (claude auth login)", isOn: $login)
            }
        }
        .formStyle(.grouped)
        .onAppear { login = false }
    }

    private func pick(_ url: URL) {
        // 이름을 아직 안 바꿨으면 폴더 이름으로 채운다
        if trimmed.isEmpty || trimmed == folder?.lastPathComponent { name = url.lastPathComponent }
        folder = url
    }

    private func chooseOther() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true
        panel.prompt = "선택"
        panel.message = "Claude Code 설정 폴더(CLAUDE_CONFIG_DIR 로 쓸 폴더)를 고르세요"
        panel.directoryURL = ProfileStore.root
        if panel.runModal() == .OK, let url = panel.url { pick(url) }
    }

    private func folderSummary(_ url: URL) -> String {
        let fm = FileManager.default
        var parts: [String] = []
        if fm.fileExists(atPath: url.appendingPathComponent("settings.json").path) { parts.append("settings.json") }
        if fm.fileExists(atPath: url.appendingPathComponent("CLAUDE.md").path) { parts.append("CLAUDE.md") }
        let projects = (try? fm.contentsOfDirectory(atPath: url.appendingPathComponent("projects").path))?.count ?? 0
        if projects > 0 { parts.append("프로젝트 \(projects)개") }
        return parts.isEmpty ? "빈 폴더" : parts.joined(separator: " · ")
    }

    private func register() {
        guard let folder else { return }
        if let error = model.registerProfile(name: trimmed, folder: folder, login: login) {
            let a = NSAlert()
            a.messageText = "등록하지 못했어요"
            a.informativeText = error
            a.runModal()
            return
        }
        dismiss()
    }

    // MARK: 새 프로필

    private var createForm: some View {
            Form {
                Section {
                    TextField("이름", text: $name, prompt: Text("예: 회사, 개인"))
                    LabeledContent("설정 폴더", value: shortPath(ProfileStore.root.appendingPathComponent(folderName).path))
                    if nameTaken {
                        Text("같은 이름의 프로필이 있어요").font(.caption).foregroundStyle(.red)
                    }
                }

                Section {
                    Toggle("기존 프로필의 설정 복사", isOn: $copySettings)
                    if copySettings {
                        Picker("복사할 프로필", selection: $sourceId) {
                            ForEach(model.profiles) { Text($0.name).tag($0.id) }
                        }
                    }
                } footer: {
                    if copySettings {
                        Text("복사한 파일 안의 \(shortPath(model.profile(sourceId).configDir)) 경로는 새 프로필 경로로 바꿔 넣어요. 대화 기록·로그인 정보는 복사하지 않아요.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                if copySettings {
                    Section("복사할 항목") {
                        if options.isEmpty {
                            Text("복사할 설정이 없어요").foregroundStyle(.secondary)
                        }
                        ForEach($options) { $opt in
                            OptionRow(option: $opt, enabled: true)
                            ForEach($opt.children) { $child in
                                OptionRow(option: $child, enabled: opt.on || isGroup(opt))
                                    .padding(.leading, 22)
                            }
                        }
                    }
                }

                Section {
                    Toggle("만든 뒤 바로 로그인 (claude auth login)", isOn: $login)
                } footer: {
                    Text("새 프로필은 로그인되어 있지 않아요. 켜 두면 로그인 창을 열어 claude auth login 을 실행해요.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .onAppear { login = true }
    }

    /// MCP 묶음은 부모를 꺼도 서버를 하나씩 고를 수 있다
    private func isGroup(_ opt: CopyOption) -> Bool {
        if case .mcpGroup = opt.kind { return true }
        return false
    }

    private func reload() {
        options = ProfileCopier.options(from: model.profile(sourceId))
    }

    private func create() {
        let errors = model.createProfile(
            name: trimmed, copyFrom: copySettings ? model.profile(sourceId) : nil,
            options: options, login: login)
        dismiss()
        if !errors.isEmpty {
            let a = NSAlert()
            a.messageText = "일부 항목을 복사하지 못했어요"
            a.informativeText = errors.joined(separator: "\n")
            a.runModal()
        }
    }
}

private struct OptionRow: View {
    @Binding var option: CopyOption
    let enabled: Bool

    var body: some View {
        Toggle(isOn: $option.on) {
            VStack(alignment: .leading, spacing: 1) {
                Text(option.title)
                Text(option.detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .disabled(!enabled)
        .onChange(of: option.on) { on in
            // MCP 묶음을 켜고 끄면 안의 서버도 같이 바뀐다
            if case .mcpGroup = option.kind {
                for i in option.children.indices { option.children[i].on = on }
            }
        }
    }
}

/// 프로필 로그인 창: claude auth login 을 내장 터미널에서 실행한다
struct LoginSheet: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var session: LoginSession

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("‘\(session.profile.name)’ 프로필 로그인").font(.headline)
                Spacer()
                if session.failed {
                    Text("로그인하지 못했어요").foregroundStyle(.red).font(.callout)
                    Button("다시 시도") { model.login(session.profile) }
                }
                Button(session.failed ? "닫기" : "취소") { model.closeLogin() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(12)
            TerminalHost(terminal: session.terminal)
                .padding(.leading, 12).padding(.trailing, 4).padding(.vertical, 8)
                .background(SwiftUI.Color(nsColor: Theme.background))
        }
        .frame(width: 760, height: 460)
    }
}

/// 설정 창의 프로필 목록
struct ProfileSettingsSection: View {
    @EnvironmentObject var model: AppModel
    @State private var adding = false

    var body: some View {
        Section {
            ProfileReorderRows { p in ProfileRow(profile: p) }
            SettingRow("프로필 추가", "프로필마다 설정 폴더(CLAUDE_CONFIG_DIR)와 로그인이 따로예요.") {
                Button("추가…") { adding = true }.accessibilityLabel("프로필 추가")
            }
        } header: {
            Text("프로필")
        } footer: {
            SettingFooter("맨 위 기본 프로필은 항상 ~/.claude 를 쓰고 맨 앞에 고정돼요.\n왼쪽 손잡이(≡)를 끌어 순서를, 연필 버튼으로 이름을 바꿀 수 있어요 (폴더는 그대로).")
        }
        .sheet(isPresented: $adding) { AddProfileSheet().environmentObject(model) }
        // 설정을 열 때마다 다시 확인 (터미널에서 직접 로그인·로그아웃했을 수 있음)
        .task { model.refreshAuth() }
    }
}

/// 프로필 한 줄: 이름·폴더, 로그인 상태, 로그인·삭제 버튼 (설정과 사이드바 프로필 관리에서 같이 씀)
struct ProfileRow: View {
    @EnvironmentObject var model: AppModel
    let profile: Profile
    /// 버튼을 누르기 전에 할 일 (팝오버 닫기 등)
    var beforeAction: () -> Void = {}
    /// 이름 바꾸는 중이면 입력 중인 이름
    @State private var draft: String?
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        let p = profile
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                if let d = draft {
                    TextField("프로필 이름", text: Binding(get: { d }, set: { draft = $0; error = nil }))
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                        .frame(maxWidth: 200)
                        .focused($focused)
                        .onSubmit(commit)
                        .onExitCommand { draft = nil; error = nil }
                        // 다른 곳을 누르면 저장해 보고, 안 되는 이름이면 취소한다
                        .onChange(of: focused) { f in
                            guard !f, let d = draft else { return }
                            _ = model.renameProfile(p.id, to: d)
                            draft = nil; error = nil
                        }
                    if let error { Text(error).font(.caption).foregroundStyle(.red) }
                } else {
                    HStack(spacing: 2) {
                        // 이름을 두 번 눌러도 바꿀 수 있다
                        Text(p.name).onTapGesture(count: 2, perform: startRename)
                        Button(action: startRename) {
                            Image(systemName: "pencil")
                                .font(.body)
                                // 눌리는 영역을 아이콘보다 넉넉하게
                                .frame(width: 24, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("이름 바꾸기 (설정 폴더는 그대로). 이름을 두 번 눌러도 돼요\nEnter 로 저장, Esc 로 취소")
                    }
                    Text(shortPath(p.configDir)).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 12)
            AuthBadge(status: model.authStatus[p.id])
            if model.authStatus[p.id]?.loggedIn == true {
                Button("다시 로그인…") { beforeAction(); model.login(p) }
                    .hint("다른 계정으로 바꾸거나 로그인을 새로 할 때")
            } else {
                Button("로그인…") { beforeAction(); model.login(p) }.buttonStyle(.borderedProminent)
            }
            if p.isDefault {
                Text("기본").font(.caption).foregroundStyle(.secondary).frame(width: 36)
            } else {
                Button("삭제", role: .destructive) { beforeAction(); model.deleteProfile(p) }
            }
        }
    }

    private func startRename() {
        draft = profile.name
        DispatchQueue.main.async { focused = true }
    }

    private func commit() {
        guard let d = draft else { return }
        if let e = model.renameProfile(profile.id, to: d) {
            error = e
            DispatchQueue.main.async { focused = true }
        } else {
            draft = nil
            error = nil
        }
    }
}

/// 사이드바 프로필 버튼을 누르면 뜨는 프로필 관리 목록
struct ProfileManagerPopover: View {
    @EnvironmentObject var model: AppModel
    let close: () -> Void
    let add: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("프로필").font(.headline).padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)
            ProfileReorderRows { p in
                ProfileRow(profile: p, beforeAction: close)
                    .padding(.trailing, 14).padding(.vertical, 6)
            }
            .padding(.leading, 6)
            Divider().padding(.top, 6)
            Button(action: add) {
                Label("프로필 추가…", systemImage: "plus")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
        .frame(minWidth: 460)
        .background(ClearInitialFocus())
        .task { model.refreshAuth() }
    }
}

/// 끌어서 순서를 바꿀 수 있는 프로필 줄 목록 (설정과 프로필 관리 팝오버에서 같이 씀).
/// Default 는 맨 앞 고정이라 손잡이가 없고, 다른 프로필을 Default 위에 놓으면 두 번째 자리로 간다.
/// 끄는 동안 지나가는 줄마다 자리를 바꿔 미리 보여 주고, 바뀐 순서는 바로 저장된다
struct ProfileReorderRows<Row: View>: View {
    @EnvironmentObject var model: AppModel
    @ViewBuilder let row: (Profile) -> Row
    @State private var dragging: String?

    var body: some View {
        ForEach(model.profiles) { p in
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal")
                    .foregroundStyle(p.isDefault ? .clear : .secondary)
                    .frame(width: 16)
                    .contentShape(Rectangle())
                    .help(p.isDefault ? "" : "끌어서 순서 바꾸기")
                    .onDrag {
                        guard !p.isDefault else { return NSItemProvider() }
                        dragging = p.id
                        return NSItemProvider(object: p.id as NSString)
                    }
                row(p)
            }
            .onDrop(of: [.text], delegate: Drop(target: p.id, model: model, dragging: $dragging))
        }
    }

    private struct Drop: DropDelegate {
        let target: String
        let model: AppModel
        @Binding var dragging: String?

        func validateDrop(info: DropInfo) -> Bool { dragging != nil }
        func dropEntered(info: DropInfo) {
            guard let d = dragging, d != target else { return }
            withAnimation(.easeOut(duration: 0.15)) { model.moveProfile(d, to: target) }
        }
        func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
        func performDrop(info: DropInfo) -> Bool {
            dragging = nil
            return true
        }
    }
}

/// 창·팝오버가 처음 열릴 때 첫 버튼에 키보드 포커스가 가서 파란 테두리가 생기지 않게 포커스를 비운다
/// (Tab 을 누르면 키보드 이동은 그대로 된다)
struct ClearInitialFocus: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { View() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class View: NSView {
        private var observers: [NSObjectProtocol] = []
        /// 창을 닫았다가 다시 열었는지 (설정 창은 닫아도 화면을 버리지 않고 재사용한다)
        private var reopened = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let w = window else { return }
            DispatchQueue.main.async { w.makeFirstResponder(nil) }
            let nc = NotificationCenter.default
            observers.append(nc.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
                self?.reopened = true
            })
            // 다시 열린 직후에만 비운다 (앱 전환 등으로 다시 키 창이 될 때는 입력 중인 칸의 포커스를 지키도록 그대로 둔다)
            observers.append(nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: w, queue: .main) { [weak self, weak w] _ in
                guard let self, self.reopened else { return }
                self.reopened = false
                DispatchQueue.main.async { w?.makeFirstResponder(nil) }
            })
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }
}

/// 프로필 로그인 상태 표시: 로그인됨(이메일·요금제) / 로그인 안 됨 / 확인 중
struct AuthBadge: View {
    let status: AuthStatus?

    var body: some View {
        if let s = status {
            if s.loggedIn {
                VStack(alignment: .trailing, spacing: 1) {
                    Label("로그인됨", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    let detail = [s.email, s.plan.map { $0.capitalized }].compactMap { $0 }.joined(separator: " · ")
                    if !detail.isEmpty { Text(detail).foregroundStyle(.secondary) }
                }
                .font(.caption)
            } else {
                Label("로그인 안 됨", systemImage: "exclamationmark.circle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
        } else {
            ProgressView().controlSize(.small)
        }
    }
}
