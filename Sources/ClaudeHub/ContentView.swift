import AppKit
import SwiftTerm
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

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
            } else if let h = model.selectedHistory {
                HistoryView(all: h.all, profileId: h.profile.id).id(model.selectedId)
            } else if let p = model.selectedProfilePage {
                EmptyState(profile: p)
            } else {
                EmptyState(profile: model.profileFilter.map { model.profile($0) })
            }
        }
        .overlay(alignment: .bottom) { ToastView() }
        .onChange(of: model.gitWindowRequest) { dir in
            guard let dir else { return }
            openWindow(id: "git", value: dir)
            model.gitWindowRequest = nil
        }
        .sheet(item: Binding(get: { model.loginSession }, set: { if $0 == nil { model.closeLogin() } })) { s in
            LoginSheet(session: s).environmentObject(model)
        }
        .toolbar {
            if model.remoteLab {
                ToolbarItem(placement: .primaryAction) { RemoteWebButton() }
            }
            ToolbarItem(placement: .primaryAction) { RemoteToggle() }
            ToolbarItem(placement: .primaryAction) { NewSessionProfilePicker() }
            ToolbarItem(placement: .primaryAction) { NewSessionMenu() }
        }
        .navigationTitle(model.selected?.displayName
            ?? model.selectedExternal.map(model.name)
            ?? model.selectedHistory.map { ($0.all ? "전체 세션" : "최근 세션") + (model.profiles.count > 1 ? " · " + $0.profile.name : "") }
            ?? model.selectedProfilePage?.name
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
                            model.resume(sessionId: sid, cwd: cwd, profileId: t.profileId)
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
    /// 트리에서 접힌 그룹 (프로필·다른 터미널은 기본 펼침)
    @State private var collapsed: Set<String> = []

    /// 전체 보기이고 프로필이 2개 이상이면 프로필별 트리로 보여 준다
    private var tree: Bool { model.profileFilter == nil && model.profiles.count > 1 }

    /// 목록은 화면을 그리는 도중에 선택을 바꾼다. 그대로 model 에 넣으면 앱의 모든 화면이 그리는 도중에 바뀌어
    /// 새로 뜨는 세션 화면이 갱신을 놓칠 수 있으므로 다 그린 뒤에 반영한다
    private var selection: Binding<String?> {
        Binding(get: { model.selectedId }, set: { id in DispatchQueue.main.async { model.selectedId = id } })
    }

    var body: some View {
        List(selection: selection) {
            if tree {
                let nodes = treeNodes
                ForEach(nodes) { node in
                    treeRow(node).tag(node.tag)
                        .moveDisabled(!node.isTab)
                }
                .onMove { moveInTree(nodes, from: $0, to: $1) }
            } else {
                flat
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top) {
            VStack(spacing: 0) {
                ProfileBar()
                // 프로필 하나를 볼 때는 그 프로필 사용량을 위에 둔다 (트리에서는 프로필 줄마다)
                if !tree {
                    VStack(alignment: .leading, spacing: 4) {
                        AccountText(status: model.authStatus[model.targetProfile.id])
                        UsageView(profile: model.targetProfile)
                    }
                    .padding(.horizontal, 14).padding(.bottom, 6)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                QuitAfterWorkBanner()
                UpdateBanner()
            }
        }
        .overlay {
            if !model.ready {
                ProgressView("지난 세션 여는 중…").controlSize(.small)
            }
        }
    }

    // MARK: 프로필 하나만 볼 때

    @ViewBuilder private var flat: some View {
        Section("세션") {
            // 끌어서 순서를 바꾼다 (저장되어 다음 실행에도 유지)
            ForEach(model.sidebarTabs(profileId: model.profileFilter)) { tabRow($0) }
                .onMove { from, to in
                    var ids = model.sidebarTabs(profileId: model.profileFilter).map(\.id)
                    ids.move(fromOffsets: from, toOffset: to)
                    model.reorderTabs(ids)
                }
            if model.visibleTabs.isEmpty && model.ready {
                Text("열린 세션이 없어요").font(.caption).foregroundStyle(.secondary)
                    .tag("empty")
            }
        }
        if !model.visibleExternal.isEmpty {
            Section {
                ForEach(model.visibleExternal, id: \.sessionId) { externalRow($0) }
            } header: {
                HStack {
                    Text("다른 터미널에서 실행 중")
                    Spacer()
                    Button("모두 가져오기") { model.adopt(model.visibleExternal) }
                        .buttonStyle(.borderless).font(.caption)
                }
            }
        }
        let pid = model.targetProfile.id
        let recent = model.pastSessions(all: false, profileId: pid).count
        let all = model.pastSessions(all: true, profileId: pid).count
        Section("지난 세션") {
            historyRow(all: false, profileId: pid, count: recent)
            historyRow(all: true, profileId: pid, count: all)
        }
    }

    // MARK: 전체 보기 트리
    // DisclosureGroup 을 겹쳐 쓰면 펼침 상태가 바뀔 때 macOS 목록에 이전 줄이 남아 겹쳐 보인다.
    // 그래서 펼친 상태에 맞춰 보여 줄 줄만 평평한 목록으로 만들고, 들여쓰기·펼침 버튼은 직접 그린다

    private enum Node: Identifiable {
        case profile(Profile, running: Int)
        case group(profileId: String, kind: String, count: Int)
        case tab(SessionTab)
        case ext(LiveSession)
        case history(profileId: String, all: Bool, count: Int)

        var id: String { tag }
        var tag: String {
            switch self {
            case .profile(let p, _): return AppModel.profileTag(p.id)
            case .group(let pid, let kind, _): return AppModel.profileTag(pid, kind)
            case .tab(let t): return t.id
            case .ext(let s): return AppModel.externalTag(s.sessionId)
            case .history(let pid, let all, _): return AppModel.historyTag(all: all, pid)
            }
        }
        var isTab: Bool { if case .tab = self { return true } else { return false } }
        /// 프로필 줄이면 그 프로필 id
        var profileHeader: String? { if case .profile(let p, _) = self { return p.id } else { return nil } }
        var level: Int {
            switch self {
            case .profile: return 0
            case .group, .tab, .history: return 1
            case .ext: return 2
            }
        }
    }

    private var treeNodes: [Node] {
        var nodes: [Node] = []
        for p in model.profiles {
            // 연주 세션은 프로필이 달라도 지휘 세션의 프로필 아래에 붙는다
            let tabs = model.ordered(model.tabs.filter { model.sidebarProfile($0) == p.id })
            let ext = model.external.filter { $0.profileId == p.id }
            let recent = model.pastSessions(all: false, profileId: p.id).count
            let all = model.pastSessions(all: true, profileId: p.id).count
            nodes.append(.profile(p, running: tabs.filter(\.running).count))
            guard isOpen("p:" + p.id, default: true) else { continue }
            nodes += tabs.map { .tab($0) }
            if !ext.isEmpty {
                nodes.append(.group(profileId: p.id, kind: "ext", count: ext.count))
                if isOpen("ext:" + p.id, default: true) { nodes += ext.map { .ext($0) } }
            }
            nodes.append(.history(profileId: p.id, all: false, count: recent))
            nodes.append(.history(profileId: p.id, all: true, count: all))
        }
        return nodes
    }

    /// 트리에서 세션을 끌어 옮겼을 때: 같은 프로필 안에서만 순서를 바꾼다
    private func moveInTree(_ nodes: [Node], from: IndexSet, to: Int) {
        guard from.count == 1, let i = from.first, case .tab(let moved) = nodes[i] else { return }
        var list = nodes
        list.move(fromOffsets: from, toOffset: to)
        // 옮긴 뒤 바로 위쪽에서 가장 가까운 프로필 줄이 원래 프로필이어야 한다
        guard let at = list.firstIndex(where: { $0.id == moved.id }),
              list[..<at].last(where: { $0.profileHeader != nil })?.profileHeader == moved.profileId
        else { return }
        let order = list.compactMap { node -> String? in
            if case .tab(let t) = node, t.profileId == moved.profileId { return t.id }
            return nil
        }
        model.reorderTabs(order)
    }

    @ViewBuilder private func treeRow(_ node: Node) -> some View {
        let indent = CGFloat(node.level) * 14
        switch node {
        case .profile(let p, let running):
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    chevron("p:" + p.id, default: true)
                    Label(p.name, systemImage: p.isDefault ? "person.crop.circle" : "person.crop.circle.badge.plus")
                        .font(.headline)
                    AccountText(status: model.authStatus[p.id])
                    Spacer()
                    if running > 0 { Text("\(running)").font(.caption).foregroundStyle(.secondary) }
                }
                UsageView(profile: p).padding(.leading, 18)
            }
            .padding(.vertical, 2)
            .contextMenu {
                Button("이 프로필만 보기") { model.profileFilter = p.id }
                Button("이 프로필로 새 세션…") { model.chooseFolderAndCreate(profile: p) }
                    .disabled(model.needsLogin(p))
                Button("로그인…") { model.login(p) }
            }
        case .group(let pid, let kind, let count):
            let ext = kind == "ext"
            HStack(spacing: 4) {
                chevron(kind + ":" + pid, default: ext)
                Label("다른 터미널에서 실행 중", systemImage: "terminal")
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(count)").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.leading, indent)
            .contextMenu {
                if ext { Button("모두 가져오기") { model.adopt(model.external(for: pid)) } }
            }
        case .tab(let t):
            tabRow(t).padding(.leading, indent + 18)
        case .ext(let s):
            externalRow(s).padding(.leading, indent + 18)
        case .history(let pid, let all, let count):
            historyRow(all: all, profileId: pid, count: count).padding(.leading, indent + 18)
        }
    }

    /// 펼침·접힘 버튼
    private func chevron(_ key: String, default isOpenByDefault: Bool) -> some View {
        let open = isOpen(key, default: isOpenByDefault)
        return Button {
            setOpen(key, !open, default: isOpenByDefault)
        } label: {
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .rotationEffect(.degrees(open ? 90 : 0))
                .frame(width: 14, height: 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
    }

    private func isOpen(_ key: String, default isOpenByDefault: Bool) -> Bool {
        isOpenByDefault ? !collapsed.contains(key) : collapsed.contains("open:" + key)
    }

    private func setOpen(_ key: String, _ value: Bool, default isOpenByDefault: Bool) {
        if isOpenByDefault {
            if value { collapsed.remove(key) } else { collapsed.insert(key) }
        } else {
            if value { collapsed.insert("open:" + key) } else { collapsed.remove("open:" + key) }
        }
    }

    // MARK: 행

    private func tabRow(_ tab: SessionTab) -> some View {
        // 연주 세션: 지휘 세션이 같은 목록에 있으면 그 아래 들여 쓰고, 없으면(다른 프로필) 지휘 세션 이름을 붙인다
        let parent = tab.parentId.flatMap { id in model.tabs.first { $0.id == id } }
        // 전체 보기에서는 늘 지휘 세션 아래, 프로필로 걸러 보면 지휘 세션도 보일 때만 아래
        let nested = parent.map { p in model.profileFilter == nil || p.profileId == model.profileFilter } ?? false
        // 지휘 세션과 프로필이 다르면 프로필 이름 칩으로 구분한다
        let chip = parent.flatMap { p in p.profileId != tab.profileId ? model.profile(tab.profileId).name : nil }
        return SessionRow(tab: tab, parentName: nested ? nil : parent?.displayName, profileChip: chip)
            .padding(.leading, nested ? 16 : 0)
            .tag(tab.id)
            .contextMenu {
                if !tab.running { Button("다시 열기") { model.reopen(tab) } }
                if tab.parentId != nil {
                    ManualToggle(tab: tab)
                } else if tab.conductor {
                    // 연주 세션이 남아 있으면 끌 수 없다 (먼저 닫아야 한다)
                    let kids = model.children(of: tab).count
                    Button(kids > 0 ? "지휘 끄기 (연주 세션 \(kids)개를 먼저 닫으세요)" : "지휘 끄기 (다시 열기)") { model.setConductor(tab, false) }
                        .disabled(kids > 0)
                } else {
                    Button("지휘 세션으로 다시 열기") { model.setConductor(tab, true) }
                    // 일반 세션을 지휘 세션의 연주 세션으로 넣는다 (지휘 세션이 여럿이면 골라서)
                    let conductors = model.tabs.filter { $0.conductor && $0.id != tab.id }
                    if !conductors.isEmpty {
                        Menu("지휘 세션 아래로 넣기") {
                            ForEach(conductors, id: \.id) { c in
                                let block = model.attachBlock(tab, to: c)
                                let prof = c.profileId != tab.profileId ? " · \(model.profile(c.profileId).name)" : ""
                                Button(c.displayName + prof + (block.map { " (\($0))" } ?? "")) { model.attach(tab, to: c) }
                                    .disabled(block != nil)
                            }
                        }
                    }
                }
                Button("Finder 에서 폴더 열기") { openInFinder(tab.cwd) }
                Button("세션 ID 복사") { copy(tab.sessionId) }
                Divider()
                Button("세션 닫기") { model.close(tab) }
            }
    }

    private func externalRow(_ s: LiveSession) -> some View {
        ExternalRow(session: s)
            .tag(AppModel.externalTag(s.sessionId))
            .contextMenu {
                Button("앱으로 가져오기") { model.adopt([s]) }
                if let cwd = s.cwd { Button("Finder 에서 폴더 열기") { openInFinder(cwd) } }
                Button("세션 ID 복사") { copy(s.sessionId) }
            }
    }

    /// "최근 세션 (N)" / "전체 세션 (N)" 줄. 누르면 오른쪽에 목록과 대화 내용
    private func historyRow(all: Bool, profileId: String, count: Int) -> some View {
        Label {
            HStack {
                Text(all ? "전체 세션" : "최근 세션")
                Spacer()
                // 처음 기록을 다 읽기 전에는 개수 대신 스피너
                if model.pastLoaded {
                    Text("\(count)").font(.caption).foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.mini)
                }
            }
        } icon: {
            Image(systemName: all ? "tray.full" : "clock.arrow.circlepath")
        }
        .padding(.vertical, 2)
        .tag(AppModel.historyTag(all: all, profileId))
        .hint(all ? "이 Mac 의 지난 대화 전체 (열려 있는 세션 제외)"
                  : "최근 \(Int(AppModel.recentDays))일 안에 쓴 지난 대화 (열려 있는 세션 제외)")
    }
}

/// 사이드바 위 프로필 탭. 전체 / 프로필별로 세션 목록을 거른다.
/// 프로필이 많아지면 가로로 스크롤된다
private struct ProfileBar: View {
    @EnvironmentObject var model: AppModel
    @State private var adding = false
    @State private var managing = false

    var body: some View {
        HStack(spacing: 6) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        chip("전체", id: nil)
                        ForEach(model.profiles) { p in chip(p.name, id: p.id) }
                    }
                    .padding(.vertical, 2)
                }
                // 프로필을 추가하거나 다른 곳(트리·알림)에서 프로필이 바뀌면 선택된 칩이 보이게 스크롤한다.
                // 새 칩은 이번 갱신에 막 생기므로 그려진 뒤에 옮긴다
                .onAppear { reveal(proxy, animated: false) }
                .onChange(of: model.profileFilter) { _ in reveal(proxy) }
                .onChange(of: model.profiles.map(\.id)) { _ in reveal(proxy) }
            }

            Button { managing.toggle() } label: {
                Image(systemName: "person.2")
            }
            .buttonStyle(.borderless)
            .help("프로필 관리")
            .popover(isPresented: $managing, arrowEdge: .bottom) {
                ProfileManagerPopover(
                    close: { managing = false },
                    add: {
                        managing = false
                        // 팝오버가 닫힌 뒤에 시트를 띄운다
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { adding = true }
                    })
                    .environmentObject(model)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .sheet(isPresented: $adding) { AddProfileSheet().environmentObject(model) }
    }

    private static let allChipId = "chip:all"

    private func reveal(_ proxy: ScrollViewProxy, animated: Bool = true) {
        let target = model.profileFilter.map { "chip:" + $0 } ?? Self.allChipId
        DispatchQueue.main.async {
            if animated {
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(target, anchor: .center) }
            } else {
                proxy.scrollTo(target, anchor: .center)
            }
        }
    }

    private func chip(_ title: String, id: String?) -> some View {
        let on = model.profileFilter == id
        return Button { model.profileFilter = id } label: {
            Text(title)
                .font(.callout)
                .lineLimit(1)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(on ? SwiftUI.Color.accentColor : SwiftUI.Color.secondary.opacity(0.15), in: Capsule())
                .foregroundStyle(on ? SwiftUI.Color.white : SwiftUI.Color.primary)
        }
        .buttonStyle(.plain)
        .id(id.map { "chip:" + $0 } ?? Self.allChipId)
    }
}

/// 프로필 이름 옆 계정 정보: "Max · 이메일" 또는 "로그인 안 됨"
private struct AccountText: View {
    let status: AuthStatus?

    var body: some View {
        if let s = status {
            if s.loggedIn {
                let text = [s.plan.map { $0.capitalized }, s.email].compactMap { $0 }.joined(separator: " · ")
                if !text.isEmpty {
                    Text(text)
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                        .hint(text)
                }
            } else {
                Text("로그인 안 됨").font(.caption).foregroundStyle(.orange)
            }
        }
    }
}

/// 프로필(계정)의 5시간·1주일 사용량 막대
private struct UsageView: View {
    @EnvironmentObject var model: AppModel
    let profile: Profile
    private var usage: Usage? { model.usage[profile.id] }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { ctx in
            if let usage, usage.fiveHour != nil || usage.sevenDay != nil {
                VStack(alignment: .leading, spacing: 3) {
                    if let w = usage.fiveHour { row("5시간", w, now: ctx.date) }
                    if let w = usage.sevenDay { row("1주일", w, now: ctx.date) }
                }
                .hint("마지막 갱신: " + usage.updatedAt.formatted(date: .abbreviated, time: .shortened)
                      + "\n세션이 응답할 때와 10분마다 갱신돼요")
            } else {
                Text("사용량 정보 없음")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        }
    }

    private func row(_ title: String, _ w: Usage.Window, now: Date) -> some View {
        // 리셋 시각이 지났으면 새 구간이 시작된 것
        let reset = w.resetsAt <= now
        let used = reset ? 0 : min(max(w.usedPercent, 0), 100)
        let remaining = model.usageShowsRemaining
        // 남은 양 모드면 막대·숫자 모두 남은 비율. 색은 어느 쪽이든 사용한 비율 기준
        let pct = remaining ? 100 - used : used
        return HStack(spacing: 6) {
            Text(title).frame(width: 32, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(SwiftUI.Color.secondary.opacity(0.2))
                    Capsule().fill(color(used)).frame(width: geo.size.width * pct / 100)
                }
            }
            .frame(height: 5)
            Text((remaining ? "남음 " : "") + "\(Int(pct.rounded()))%")
                .monospacedDigit().frame(width: remaining ? 58 : 32, alignment: .trailing)
            Text(reset ? "리셋됨" : Self.remaining(until: w.resetsAt, now: now))
                .foregroundStyle(.secondary)
                .frame(width: 62, alignment: .trailing)
        }
        .font(.caption2)
        .lineLimit(1)
    }

    private func color(_ pct: Double) -> SwiftUI.Color {
        pct >= 90 ? .red : pct >= 70 ? .orange : .accentColor
    }

    /// 리셋까지 남은 시간: "45분", "3시간 20분", "2일 5시간"
    static func remaining(until date: Date, now: Date) -> String {
        let m = max(Int(date.timeIntervalSince(now) / 60), 0)
        if m < 60 { return "\(m)분 후" }
        let h = m / 60
        if h < 24 { return m % 60 == 0 ? "\(h)시간 후" : "\(h)시간 \(m % 60)분" }
        return "\(h / 24)일 \(h % 24)시간"
    }
}

/// 우클릭 메뉴의 직접 조작 토글. 사이드바는 탭 값 변화를 지켜보지 않아 따로 지켜본다
private struct ManualToggle: View {
    @ObservedObject var tab: SessionTab
    var body: some View {
        Button(tab.manual ? "읽기 전용으로 되돌리기" : "직접 조작") { tab.manual.toggle() }
    }
}

private struct SessionRow: View {
    @ObservedObject var tab: SessionTab
    /// 연주 세션인데 지휘 세션이 목록에서 떨어져 있으면 그 이름
    var parentName: String?
    /// 지휘 세션과 프로필이 다른 연주 세션: 프로필 이름
    var profileChip: String?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Circle().fill(color).frame(width: 8, height: 8).padding(.top, 5)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if tab.parentId != nil {
                        Image(systemName: tab.locked ? "lock.fill" : "arrow.turn.down.right")
                            .font(.caption2).foregroundStyle(.secondary)
                            .hint(tab.locked ? "지휘 세션이 조종 중이라 읽기 전용이에요" : "지휘 세션이 연 연주 세션")
                    }
                    if tab.conductor {
                        Text("지휘").font(.caption2.bold()).foregroundStyle(.white)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(SwiftUI.Color.orange, in: Capsule())
                            .hint("지휘 세션: 연주 세션을 열어 일을 맡길 수 있어요")
                    }
                    if let name = profileChip {
                        Text(name).font(.caption2.bold()).foregroundStyle(.secondary)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .overlay(Capsule().strokeBorder(SwiftUI.Color.secondary.opacity(0.6)))
                            .hint("‘\(name)’ 프로필로 연 연주 세션")
                    }
                    Text(tab.displayName).lineLimit(1)
                    if tab.remote {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                            .font(.caption2).foregroundStyle(.blue)
                            .help("Remote Control 연결됨")
                    }
                    // 아티팩트를 올린 세션 (최근·전체 세션 목록과 같은 아이콘)
                    if tab.artifactCount > 0 {
                        Image(systemName: "doc.richtext")
                            .font(.caption2).foregroundStyle(.secondary)
                            .hint("아티팩트 \(tab.artifactCount)개를 올린 세션")
                    }
                }
                Text(shortPath(tab.cwd)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let parentName {
                    Text("↳ 지휘: " + parentName).font(.caption).foregroundStyle(.orange).lineLimit(1)
                }
                if tab.running, tab.activity == .waiting {
                    Text(tab.waitingMessage ?? "입력 필요").font(.caption).foregroundStyle(.orange).lineLimit(1)
                }
                // 이 세션이 띄운 서브에이전트 (누르면 패널에서 연다)
                SubagentSidebarRows(tab: tab).padding(.top, 2)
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
        case .idle: return tab.unread ? .blue : .gray
        }
    }

    private var label: String {
        guard tab.running else { return "종료됨" }
        switch tab.activity {
        case .waiting: return "입력 필요"
        case .working: return "작업 중"
        case .idle: return tab.unread ? "완료" : ""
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

func copy(_ text: String) {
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
            if model.visibleExternal.count > 1 {
                Button("모두 가져오기 (\(model.visibleExternal.count))") { model.adopt(model.visibleExternal) }
            }
        }
    }
}

// MARK: - 세션 화면

private struct SessionDetail: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var tab: SessionTab

    var body: some View {
        VStack(spacing: 0) {
            SessionPaneTabs(tab: tab)
            Divider()
            if tab.parentId != nil { ChildBanner(tab: tab) }
            ZStack {
                // 다른 탭을 보는 동안에도 터미널은 그대로 살아 있게 가리기만 한다
                TerminalHost(terminal: tab.terminal)
                    // 글자가 창·사이드바 가장자리에 붙지 않도록 터미널 둘레에 여백을 둔다
                    .padding(.leading, 12)
                    .padding(.trailing, 4)
                    .padding(.vertical, 8)
                    .background(SwiftUI.Color(nsColor: tab.remoteDark.map { $0 ? Theme.background : Theme.lightBackground } ?? Theme.terminalBackground))
                    .overlay(alignment: .bottom) {
                        if !tab.running {
                            EndedBanner(tab: tab)
                        }
                    }
                    // 지휘 세션이 부리는 연주 세션: 클릭·키 입력을 막고 스크롤만 넘긴다
                    .overlay {
                        if tab.locked { InputBlocker(terminal: tab.terminal) }
                    }
                    // 서브에이전트 패널은 터미널 위에 띄워 터미널 크기를 바꾸지 않는다
                    .overlay(alignment: .topTrailing) {
                        if tab.subPanel, !tab.subagents.isEmpty {
                            SubagentPanel(tab: tab)
                        }
                    }
                    .opacity(tab.pane == .terminal ? 1 : 0)
                    .allowsHitTesting(tab.pane == .terminal)
                if tab.pane == .shell {
                    SessionShellPane(tab: tab, panel: tab.shells)
                }
                if tab.pane == .conversation {
                    SessionConversationPane(sessionId: tab.sessionId, projectsDir: model.profile(tab.profileId).projectsDir)
                        .id(tab.id + tab.sessionId)
                        .background(SwiftUI.Color(nsColor: .windowBackgroundColor))
                }
                if tab.pane == .git {
                    SessionGitPane(tab: tab)
                        .background(SwiftUI.Color(nsColor: .windowBackgroundColor))
                }
                if tab.pane == .files {
                    SessionFilePane(files: tab.files)
                        .id(tab.id)
                        .background(SwiftUI.Color(nsColor: .windowBackgroundColor))
                }
            }
            Divider()
            let status = model.sessionStatus[tab.sessionId]
            let dir = status?.currentDir ?? tab.cwd
            SessionStatusBar(tab: tab, status: status, dir: dir, git: model.gitInfo[dir])
                .onTapGesture { model.refreshGit(dir: dir, force: true) }
        }
        // 탭을 바꿔도 같은 뷰가 재사용되므로 onAppear 대신 탭·세션이 바뀔 때마다 다시 읽는다
        .task(id: tab.id + tab.sessionId) { model.loadStatus(sessionId: tab.sessionId) }
    }
}

/// 세션 화면 위 탭: 터미널 / 대화 / Git / 파일 (Git·파일은 세션을 연 폴더 기준)
private struct SessionPaneTabs: View {
    @ObservedObject var tab: SessionTab

    var body: some View {
        HStack(spacing: 2) {
            item("터미널", icon: "terminal", on: tab.pane == .terminal) { select(.terminal) }
            item("셸", icon: "apple.terminal", on: tab.pane == .shell) { select(.shell) }
                .hint("세션 폴더에서 셸을 열어요. 여러 개를 열 수 있어요 (⌃`)")
            item("대화", icon: "text.bubble", on: tab.pane == .conversation) { select(.conversation) }
                .hint("이 세션의 대화를 표·링크까지 꾸며서 보여 줘요")
            item("Git", icon: "arrow.triangle.branch", on: tab.pane == .git) { select(.git) }
                .hint("세션을 연 폴더(\(shortPath(tab.cwd))) 아래의 git 저장소들")
            item("파일", icon: "folder", on: tab.pane == .files) { select(.files) }
                .hint("세션을 연 폴더(\(shortPath(tab.cwd)))의 파일을 봐요")
            Spacer()
            SubagentToggle(tab: tab)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        // ⌘⇧G 로 오가기
        .background(Button("") { select(tab.pane == .git ? .terminal : .git) }.keyboardShortcut("g", modifiers: [.command, .shift]).hidden())
        // ⌃` 로 셸 탭 (VS Code 의 터미널과 같은 키)
        .background(KeyMonitor { e in
            guard e.keyCode == 50, e.modifierFlags.intersection([.command, .control, .option, .shift]) == .control else { return false }
            select(tab.pane == .shell ? .terminal : .shell)
            return true
        })
        // ⌘⇧E 로 파일 탭 (VS Code 의 탐색기와 같은 키)
        .background(Button("") { select(tab.pane == .files ? .terminal : .files) }.keyboardShortcut("e", modifiers: [.command, .shift]).hidden())
    }

    private func item(_ title: String, icon: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.callout)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(on ? SwiftUI.Color.secondary.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 6))
                .foregroundStyle(on ? .primary : .secondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func select(_ pane: SessionTab.Pane) {
        tab.pane = pane
        let t = tab.terminal
        DispatchQueue.main.async {
            // 터미널로 돌아오면 입력 포커스도 터미널로, 다른 탭을 보면 터미널이 키 입력을 가져가지 않게
            if pane != .terminal { if t.window?.firstResponder === t { t.window?.makeFirstResponder(nil) } }
            else if !tab.locked { t.window?.makeFirstResponder(t) }
        }
    }
}

/// 터미널 아래 상태 막대: 모델·컨텍스트·비용 등. 항목마다 마우스를 올리면 뜻을 알려 준다
private struct SessionStatusBar: View {
    let tab: SessionTab
    let status: SessionStatus?
    let dir: String
    let git: GitInfo?
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 16) {
            Label(shortPath(dir), systemImage: "folder")
                .labelStyle(StatusLabelStyle())
                .truncationMode(.middle)
                .hint("지금 작업 폴더: \(dir)\n(세션을 연 폴더는 왼쪽 목록에 있어요)")
                .layoutPriority(-1)
            if let g = git {
                Button { model.openGit(dir: dir, tab: tab) } label: {
                HStack(spacing: 6) {
                    Label(g.branch, systemImage: "arrow.triangle.branch").labelStyle(StatusLabelStyle())
                    if g.changed > 0 { Text("●\(g.changed)").foregroundStyle(.orange) }
                    if g.ahead > 0 { Text("↑\(g.ahead)").foregroundStyle(.secondary) }
                    if g.behind > 0 { Text("↓\(g.behind)").foregroundStyle(.secondary) }
                }
                .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hint("git 브랜치\n● 커밋하지 않은 변경 파일 수 · ↑ 원격보다 앞선 커밋 · ↓ 원격에 있고 아직 받지 않은 커밋\n(누르면 변경 파일·diff·브랜치·로그를 보여 줘요. 세션을 연 폴더 아래 저장소면 Git 탭에서, 그 밖이면 git 창으로)")
            }
            if let s = status {
                if let m = s.model {
                    item("cpu", m, help: "이 세션이 쓰는 모델")
                }
                if let pct = s.contextPercent {
                    HStack(spacing: 5) {
                        Image(systemName: "brain")
                        bar(pct)
                        Text("\(Int(pct.rounded()))%")
                        if let used = s.contextTokens, let size = s.contextSize {
                            Text("\(Self.tokens(used)) / \(Self.tokens(size))").foregroundStyle(.secondary)
                        }
                    }
                    .hint("컨텍스트: 지금 대화(지시·파일·도구 결과 포함)가 모델이 한 번에 기억할 수 있는 양을 얼마나 채웠는지.\n가득 차면 Claude 가 지난 대화를 요약(compact)해서 이어 가요. 높을수록 응답이 느려지고 앞 내용을 잊기 쉬워요.")
                }
                if let cost = s.costUSD {
                    item("dollarsign.circle", String(format: "$%.2f", cost),
                         help: "이 세션을 API 요금으로 환산한 금액.\nPro·Max 구독이면 실제로 청구되지 않고 얼마나 썼는지 가늠하는 참고값이에요.")
                }
                if let d = s.durationMs {
                    let api = s.apiDurationMs.map { " · 응답 " + Self.duration($0) } ?? ""
                    item("clock", Self.duration(d) + api,
                         help: "세션을 연 뒤 지난 시간 · 그중 Claude 가 실제로 응답을 만드는 데 쓴 시간")
                }
                if let a = s.linesAdded, let r = s.linesRemoved, a + r > 0 {
                    HStack(spacing: 4) {
                        Text("+\(a)").foregroundStyle(.green)
                        Text("−\(r)").foregroundStyle(.red)
                    }
                    .hint("이 세션에서 Claude 가 파일에 더하고 지운 줄 수")
                }
                Spacer(minLength: 0)
                artifacts
                if let st = s.outputStyle, st != "default" {
                    item("text.bubble", st, help: "출력 스타일 (/output-style)")
                }
                if let v = s.version {
                    Text("Claude Code v" + v).foregroundStyle(.secondary).hint("이 세션의 Claude Code CLI 버전 (앱 버전은 사이드바 아래)")
                }
            } else {
                Text("모델·컨텍스트는 Claude 가 첫 응답을 하면 표시돼요")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                artifacts
            }
        }
        .font(.callout)
        .monospacedDigit()
        .lineLimit(1)
        .padding(.horizontal, 14)
        .frame(height: 34)
        .background(.bar)
    }

    /// 이 세션이 올린 아티팩트 메뉴 (터미널·대화·Git 어느 탭에서나)
    private var artifacts: some View {
        SessionArtifacts(sessionId: tab.sessionId, projectsDir: model.profile(tab.profileId).projectsDir)
            .id(tab.id + tab.sessionId)
    }

    private func item(_ icon: String, _ text: String, help: String) -> some View {
        Label(text, systemImage: icon).labelStyle(StatusLabelStyle()).hint(help)
    }

    private func bar(_ pct: Double) -> some View {
        let p = min(max(pct, 0), 100)
        return ZStack(alignment: .leading) {
            Capsule().fill(SwiftUI.Color.secondary.opacity(0.25))
            Capsule().fill(p >= 80 ? SwiftUI.Color.red : p >= 60 ? .orange : .accentColor)
                .frame(width: 60 * p / 100)
        }
        .frame(width: 60, height: 6)
    }

    /// 120000 → "120K", 1000000 → "1M"
    static func tokens(_ n: Int) -> String {
        if n >= 1_000_000 {
            let v = Double(n) / 1_000_000
            return v == v.rounded() ? "\(Int(v))M" : String(format: "%.1fM", v)
        }
        if n >= 1000 { return "\(n / 1000)K" }
        return "\(n)"
    }

    static func duration(_ ms: Double) -> String {
        let m = Int(ms / 60000)
        if m < 1 { return "1분 미만" }
        if m < 60 { return "\(m)분" }
        return m % 60 == 0 ? "\(m / 60)시간" : "\(m / 60)시간 \(m % 60)분"
    }
}

private struct StatusLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.foregroundStyle(.secondary)
            configuration.title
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
struct TerminalHost: NSViewRepresentable {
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

/// 새 세션을 만들 프로필 선택상자 (툴바 ＋ 버튼 왼쪽)
struct NewSessionProfilePicker: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if model.profiles.count > 1 {
            Picker("새 세션 프로필", selection: $model.newSessionProfileId) {
                ForEach(model.profiles) { p in
                    Text(model.needsLogin(p) ? p.name + " (로그인 필요)" : p.name).tag(p.id)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .fixedSize()
            // 툴바 메뉴는 항목을 처음 그린 대로 붙들고 있어서, 로그인 상태가 바뀌면 새로 만든다
            .id(model.profiles.map { "\($0.id):\(model.needsLogin($0))" }.joined(separator: ","))
            .help("＋ 로 만드는 새 세션의 프로필")
        }
    }
}

struct NewSessionMenu: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Menu {
            Button("폴더 선택…") { model.chooseFolderAndCreate() }
            Button("지휘 세션으로 열기…") { model.chooseFolderAndCreateConductor() }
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
        // 프로필이 바뀌면 메뉴를 새로 만든다 (툴바 메뉴가 이전 내용을 붙들고 있지 않도록)
        .id(model.newSessionProfileId + "|" + model.recentDirs.joined(separator: "|"))
        .help(model.profiles.count > 1 ? "새 세션 · \(model.newSessionProfile.name) (⌘T)" : "새 세션 (⌘T)")
    }
}

/// 세션을 고르지 않았을 때 화면. profile 이 있으면 트리에서 고른 그 프로필 기준으로 보여 준다
private struct EmptyState: View {
    @EnvironmentObject var model: AppModel
    let profile: Profile?

    private var target: Profile { profile ?? model.newSessionProfile }
    /// 가져올 수 있는 다른 터미널 세션: 프로필을 골랐으면 그 프로필 것만
    private var external: [LiveSession] { profile.map { model.external(for: $0.id) } ?? model.visibleExternal }

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96)
            if let profile {
                Text(profile.name).font(.title2).bold()
                Text(shortPath(profile.configDir)).font(.callout).foregroundStyle(.secondary)
            } else {
                Text("Claude Hub").font(.title2).bold()
                Text("폴더를 골라 Claude 세션을 시작하세요.\n앱을 껐다 켜도 열려 있던 세션을 이어서 엽니다.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
            }
            if model.authStatus[target.id]?.loggedIn == false {
                // 로그인 안 된 프로필은 새 세션 대신 로그인부터
                Text("‘\(target.name)’ 프로필은 아직 로그인하지 않았어요.")
                    .foregroundStyle(.secondary)
            }
            HStack {
                if model.authStatus[target.id]?.loggedIn == false {
                    Button("로그인…") { model.login(target) }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("새 세션…") { model.chooseFolderAndCreate(profile: target) }
                        .keyboardShortcut(.defaultAction)
                }
                if !external.isEmpty {
                    Button("실행 중인 세션 \(external.count)개 가져오기") { model.adopt(external) }
                }
            }
            .controlSize(.large)
            let dirs = model.recentDirs(for: target.id)
            if !dirs.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("최근 폴더").font(.caption).foregroundStyle(.secondary)
                    ForEach(dirs.prefix(5), id: \.self) { dir in
                        Button(shortPath(dir)) { model.newSession(in: dir, profile: target) }.buttonStyle(.link)
                    }
                }
                .padding(.top, 8)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// '끝나면 종료'를 골랐을 때 사이드바 아래 안내
private struct QuitAfterWorkBanner: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if model.quitAfterWork {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("작업이 끝나면 종료해요").font(.callout).bold()
                        Text("남은 세션 \(model.busyTabs.count)개: "
                             + model.busyTabs.map(\.displayName).joined(separator: ", "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                HStack {
                    Button("지금 종료") { quitApp(force: true) }
                    Button("취소") { model.cancelQuitAfterWork() }
                }
                .controlSize(.small)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            .padding(8)
        }
    }
}

/// 사이드바 맨 아래 앱 버전. 새 버전이 있으면 강조해서 보여 주고 눌러서 설치한다 (설치는 눌러야만 한다).
/// 새 버전이 없으면 눌러서 업데이트를 확인한다
private struct UpdateBanner: View {
    @EnvironmentObject var updates: UpdateController

    private var current: String {
        Updater.parseVersion(updates.currentVersion) == nil ? "개발 빌드" : "v" + updates.currentVersion
    }

    var body: some View {
        if let tag = updates.available {
            Button { updates.promptInstall() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(.blue)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("새 버전 \(tag)").font(.callout).bold()
                        Text(updates.busy ? (updates.status ?? "") : "현재 \(current) · 눌러서 설치")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(10)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .disabled(updates.busy)
            .padding(8)
        } else {
            Button { updates.check(manual: true) } label: {
                HStack(spacing: 6) {
                    Text("Claude Hub \(current)")
                    if updates.busy {
                        ProgressView().controlSize(.mini)
                        Text(updates.status ?? "").lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14).padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(updates.busy)
            .hint("Claude Hub 앱 버전\n누르면 새 버전이 있는지 확인해요")
        }
    }
}

// MARK: - 설정

/// 시스템 설정에 저장된 이 앱의 알림 상태. 배지·배너가 꺼져 있으면 독 배지와 알림이 안 보인다
private struct NotificationStatusRow: View {
    @State private var text = "확인 중…"

    var body: some View {
        SettingRow("시스템 알림 설정", text) {
            Button("열기") {
                let id = Bundle.main.bundleIdentifier ?? "kr.huns.claudehub"
                if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") {
                    NSWorkspace.shared.open(url)
                }
            }
            .accessibilityLabel("시스템 알림 설정 열기")
        }
        .task { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private func refresh() { Notifier.shared.describeSettings { text = $0 } }
}

struct SettingsView: View {
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var updates: UpdateController

    var body: some View {
        Form {
            ProfileSettingsSection()
            Section("화면") { AppearanceSetting() }
            Section {
                Toggle("작업 완료 알림", isOn: $model.notifyDone)
                Toggle("입력 필요 알림", isOn: $model.notifyWaiting)
                NotificationStatusRow()
                SettingRow("알림·배지 테스트", "누르고 다른 앱으로 넘어가면 5초 뒤 알림과 독 배지가 떠요. 배지는 그 세션을 열면 지워져요.") {
                    Button(model.testPending ? "5초 뒤 보냄…" : "테스트") { model.testNotification() }
                        .disabled(model.testPending)
                        .accessibilityLabel("알림·배지 테스트")
                }
            } header: {
                Text("알림")
            } footer: {
                SettingFooter("보고 있는 세션의 알림은 띄우지 않아요.")
            }
            Section("새 세션") {
                SettingRow("Remote Control 켜고 시작", "켜 두면 새 세션을 claude --remote-control 로 시작해 폰·웹에서 바로 이어 쓸 수 있어요. 툴바의 안테나 버튼으로도 바꿀 수 있어요.") {
                    SettingSwitch("Remote Control 켜고 시작", isOn: $model.remoteForNew)
                }
            }
            Section("지휘 세션") {
                SettingRow("연주 세션 수", "지휘 세션 하나가 동시에 열 수 있는 연주 세션 수예요. 새 세션 메뉴의 '지휘 세션으로 열기' 로 지휘 세션을 만들어요.") {
                    OrchestraLimit()
                }
            }
            Section("사용량") {
                SettingRow("5시간·1주일 표시", "사이드바의 프로필별 사용량 막대를 어느 쪽으로 보여 줄지 정해요.") {
                    Picker("5시간·1주일 표시", selection: $model.usageShowsRemaining) {
                        Text("사용한 양").tag(false)
                        Text("남은 양").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
            }
            Section("실행") {
                SettingRow("로그인 시 실행", "켜 두면 재부팅 후 지난 세션을 자동으로 다시 엽니다.") {
                    SettingSwitch("로그인 시 실행", isOn: $model.launchAtLogin)
                }
            }
            LanguageServerSettings()
            Section("업데이트") {
                SettingRow(title: "현재 버전 \(updates.currentVersion)") {
                    if let s = updates.status { SettingNote(s) }
                } control: {
                    if updates.available != nil {
                        Button("설치…") { updates.promptInstall() }.disabled(updates.busy)
                    }
                    Button(updates.busy ? "확인 중…" : "지금 확인") { updates.check(manual: true) }
                        .disabled(updates.busy)
                }
                SettingRow("새 버전 자동 확인", "새 버전이 있으면 알려만 드려요. 설치는 직접 눌러야 하고, 세션은 다시 시작할 때 이어서 열립니다.") {
                    SettingSwitch("새 버전 자동 확인", isOn: $updates.autoCheck)
                }
            }
            Section {
                SettingRow("원격 접속", "폰·태블릿이나 다른 컴퓨터의 브라우저에서 세션을 보고 조작해요. 켜면 툴바에 버튼이 생기고, 거기서 접속을 열기 전에는 아무 기기도 들어올 수 없어요.") {
                    if model.remoteLab {
                        Button("설정…") { openWindow(id: "remote") }.accessibilityLabel("원격 접속 설정")
                    }
                    SettingSwitch("원격 접속", isOn: Binding(get: { model.remoteLab }, set: { model.setRemoteLab($0) }))
                }
                SettingRow("저장할 때 prettier 적용", "파일 탭에서 ⌘S 로 저장할 때 프로젝트에 설치된 prettier 로 정리해요. prettier 설정 파일과 node_modules 안의 prettier 가 둘 다 있을 때만 동작하고, ⌘Z 한 번이면 정리 전으로 돌아가요.") {
                    SettingSwitch("저장할 때 prettier 적용", isOn: $model.prettierOnSave)
                }
            } header: {
                Text("실험실")
            } footer: {
                SettingFooter("실험실 기능은 아직 다듬는 중이라 바뀌거나 없어질 수 있어요.")
            }
            Section("Claude Code 훅") {
                SettingRow("훅 상태", model.hookStatus) {
                    Button("다시 확인") { model.ensureHooks() }
                    Button("훅 제거하고 종료", role: .destructive) { model.uninstallHooksAndQuit() }
                }
            }
        }
        .formStyle(.grouped)
        .background(ClearInitialFocus())
        .frame(width: 520)
        .padding(.vertical, 8)
    }
}

// MARK: - 오케스트레이션 화면

/// 연주 세션 터미널 위 띠: 누가 조종 중인지, 직접 조작 전환
private struct ChildBanner: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var tab: SessionTab

    var body: some View {
        let parent = model.tabs.first { $0.id == tab.parentId }
        HStack(spacing: 8) {
            Image(systemName: tab.locked ? "lock.fill" : "hand.raised")
            if tab.manual {
                Text("직접 조작 중이에요. 지휘 세션 ‘\(parent?.displayName ?? "")’ 의 지시와 겹치지 않게 조심하세요.")
            } else if tab.activity == .waiting, tab.running {
                Text("\(tab.trustPrompt ? "폴더 신뢰 확인" : tab.waitingMessage ?? "확인 요청") · 지휘 세션 ‘\(parent?.displayName ?? "")’ 에서 답을 기다리는 중이에요.")
            } else {
                Text("지휘 세션 ‘\(parent?.displayName ?? "")’ 이 조종 중이라 읽기 전용이에요.")
            }
            if !tab.taskQueue.isEmpty { Text("· 대기 지시 \(tab.taskQueue.count)개").foregroundStyle(.secondary) }
            Spacer()
            if let parent {
                Button("지휘 세션 보기") { model.selectedId = parent.id }.buttonStyle(.borderless)
            }
            Button(tab.manual ? "읽기 전용으로" : "직접 조작") {
                tab.manual.toggle()
                let t = tab.terminal
                DispatchQueue.main.async { if tab.manual { t.window?.makeFirstResponder(t) } }
            }
            .controlSize(.small)
        }
        .font(.callout)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(SwiftUI.Color.orange.opacity(tab.locked ? 0.15 : 0.08))
    }
}

/// 읽기 전용 터미널 위에 얹는 투명 층: 클릭·끌기를 막고 스크롤만 터미널에 넘긴다.
/// SwiftTerm 의 키 입력·포커스 함수는 밖에서 바꿀 수 없어 이렇게 막는다
private struct InputBlocker: NSViewRepresentable {
    let terminal: NSView

    func makeNSView(context: Context) -> BlockerView {
        let v = BlockerView()
        v.terminal = terminal
        // 이미 터미널에 포커스가 있으면 뺏는다
        DispatchQueue.main.async { if terminal.window?.firstResponder === terminal { terminal.window?.makeFirstResponder(nil) } }
        return v
    }

    func updateNSView(_ v: BlockerView, context: Context) { v.terminal = terminal }

    final class BlockerView: NSView {
        weak var terminal: NSView?
        override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
        override func mouseDown(with event: NSEvent) {}
        override func rightMouseDown(with event: NSEvent) {}
        override func otherMouseDown(with event: NSEvent) {}
        override func mouseDragged(with event: NSEvent) {}
        override func scrollWheel(with event: NSEvent) { terminal?.scrollWheel(with: event) }
        override var acceptsFirstResponder: Bool { false }
    }
}

/// 설정: 지휘 세션 하나의 연주 세션 수
private struct OrchestraLimit: View {
    @AppStorage("orchestraMaxChildren") private var value = 8

    var body: some View {
        // 라벨을 숨기고 숫자만 옆에 둔다 (Stepper 라벨이 줄 폭을 다 차지해 설명이 세로로 쌓이지 않게)
        HStack(spacing: 6) {
            Text("\(value)개").monospacedDigit()
            Stepper("연주 세션 수", value: $value, in: 1...16).labelsHidden()
        }
        .fixedSize()
    }
}
