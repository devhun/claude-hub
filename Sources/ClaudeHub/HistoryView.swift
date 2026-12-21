import SwiftUI

/// 최근 세션 / 전체 세션 화면. 왼쪽에 지난 대화 목록(전체는 프로젝트 > 세션), 오른쪽에 고른 대화 내용과 이어서 열기
struct HistoryView: View {
    @EnvironmentObject var model: AppModel
    let all: Bool
    let profileId: String
    @State private var selected: String?
    /// 검색어와 결과 (세션 ID → 대화에서 나온 횟수). 검색어가 없으면 nil
    @State private var hits: [String: Int]?
    @State private var searching = false
    /// 도구 입력·결과까지 찾기 (기본은 요청·답변 본문만)
    @AppStorage("historySearchTools") private var searchTools = false
    /// 자연어 검색: 엔터를 누르면 Claude 가 질문에 맞는 세션을 고른다
    @AppStorage("historySearchAI") private var useAI = false
    @ObservedObject private var ai = HistoryAI.shared
    /// Claude 가 고르지 않은 후보 펼치기
    @State private var showRest = false
    @FocusState private var queryFocused: Bool
    /// 검색창에서 엔터를 누른 횟수 (바뀌면 기다리지 않고 바로 찾는다)
    @State private var submits = 0
    @State private var searchedSubmits = 0

    private var sessions: [PastSession] { model.pastSessions(all: all, profileId: profileId) }

    /// 검색할 세션: 목록에 더해 지금 열려 있는 세션도
    private var searchable: [PastSession] {
        let since = Date().addingTimeInterval(-AppModel.recentDays * 86400)
        let open = model.openSessions.filter { o in
            o.profileId == profileId && (all || o.modified >= since) && !sessions.contains { $0.sessionId == o.sessionId }
        }
        return (sessions + open).sorted { $0.modified > $1.modified }
    }

    /// 전체 세션 정렬: 경로(이름)순 / 최근순. 어느 쪽이든 폴더 트리로 보여 준다
    @AppStorage("historySort") private var sortRecent = false
    /// 접은 폴더 경로 (줄바꿈으로 이어 저장). 기본은 모두 펼침이고, 다른 화면에 갔다 오거나 앱을 다시 켜도 기억한다
    @AppStorage("historyCollapsed") private var collapsedRaw = ""
    private var collapsed: Set<String> {
        get { Set(collapsedRaw.split(separator: "\n").map(String.init)) }
        nonmutating set { collapsedRaw = newValue.sorted().joined(separator: "\n") }
    }

    private var query: String { model.historyQuery }

    private var scope: String { "\(all)|\(profileId)" }
    /// 이 화면에서 한 자연어 검색
    private var aiSearch: HistoryAI.Search? { useAI && ai.current?.scope == scope ? ai.current : nil }

    private var searchKey: String {
        "\(useAI)|\(query)|\(submits)|\(searchTools)|\(sessions.count)|\(sessions.first?.modified.timeIntervalSince1970 ?? 0)"
    }

    var body: some View {
        let every = aiSearch == nil && hits == nil ? sessions : searchable
        let list = aiSearch.map { s in every.filter { p in s.candidates.contains(p.sessionId) || s.picks.contains { $0.sessionId == p.sessionId } } }
            ?? hits.map { h in every.filter { h[$0.sessionId] != nil } } ?? every
        RatioSplit(fraction: 0.3, minLeft: 240, minRight: 480) {
            VStack(spacing: 0) {
                HStack {
                    Text(all ? "전체 세션" : "최근 \(Int(AppModel.recentDays))일").font(.headline)
                    if aiSearch == nil { Text("\(list.count)").font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    if all, aiSearch == nil {
                        Menu {
                            Picker("정렬", selection: $sortRecent) {
                                Text("경로순").tag(false)
                                Text("최근순").tag(true)
                            }
                            .pickerStyle(.inline)
                        } label: {
                            Label(sortRecent ? "최근순" : "경로순", systemImage: "arrow.up.arrow.down")
                                .font(.caption)
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .hint("정렬 방식")
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                searchField
                Divider()
                List(selection: $selected) {
                    if let s = aiSearch {
                        aiRows(s, every)
                    } else if all {
                        // 찾는 중에는 접은 폴더도 펼쳐 찾은 세션이 다 보이게
                        ForEach(HistoryTree.rows(list, recent: sortRecent, collapsed: hits == nil ? collapsed : [])) { r in
                            switch r.kind {
                            case .folder(let node): folderRow(node, depth: r.depth)
                            case .session(let p): row(p, showPath: false).padding(.leading, CGFloat(r.depth) * 14)
                            }
                        }
                    } else {
                        ForEach(list) { row($0, showPath: true) }
                    }
                }
                .listStyle(.sidebar)
            }
        } right: {
            if let id = selected, let p = list.first(where: { $0.sessionId == id }) {
                ConversationPane(past: p, enterOpens: !queryFocused).id(p.sessionId)
            } else {
                Text(!model.pastLoaded ? "지난 세션을 읽는 중…"
                     : hits != nil && list.isEmpty ? (searching ? "찾는 중…" : "찾은 세션이 없어요")
                     : aiSearch?.running == true ? "Claude 가 찾는 중…"
                     : list.isEmpty ? "지난 세션이 없어요" : "왼쪽에서 세션을 고르세요")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { if selected == nil { selected = aiSearch?.picks.first?.sessionId ?? list.first?.sessionId } }
        // 기록을 다 읽기 전에 들어왔으면 읽은 뒤 첫 세션을 고른다
        .onChange(of: model.pastLoaded) { _ in if selected == nil { selected = sessions.first?.sessionId } }
        // 입력을 잠깐 멈추면 찾는다. 검색어가 바뀌면 앞의 검색은 멈춘다
        .task(id: searchKey) { await search() }
        .onChange(of: query) { q in if q.isEmpty { ai.clear() } }
        // Claude 가 고르면 가장 맞는 세션을 연다
        .onChange(of: aiSearch?.picks) { p in if let id = p?.first?.sessionId { selected = id } }
        // 고른 세션이 결과에 없으면 첫 결과를 고른다
        .onChange(of: hits) { h in
            guard let h, selected.map({ h[$0] == nil }) ?? true else { return }
            let list = searchable.filter { h[$0.sessionId] != nil }
            selected = (all ? HistoryTree.rows(list, recent: sortRecent, collapsed: []).compactMap {
                if case .session(let p) = $0.kind { return p.sessionId } else { return nil }
            }.first : list.first?.sessionId)
        }
    }

    /// 목록 위 검색창: 세션 대화 내용·제목·폴더에서 찾는다
    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(useAI ? "어떤 대화를 찾으세요? (엔터)" : "대화 내용 검색", text: $model.historyQuery)
                .textFieldStyle(.plain)
                .focused($queryFocused)
                .onSubmit { if useAI { askAI() } else { submits += 1 } }
                .onExitCommand { model.historyQuery = "" }
            if searching || aiSearch?.running == true {
                ProgressView().controlSize(.small)
            } else if let h = hits {
                Text("\(h.count)개").font(.caption).foregroundStyle(.secondary)
            }
            if !query.isEmpty {
                Button { model.historyQuery = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .hint("검색 지우기")
            }
            Toggle(isOn: $useAI) { Image(systemName: "sparkles") }
                .toggleStyle(.button)
                .controlSize(.small)
                .hint(useAI ? "자연어 검색 켜짐: 문장으로 쓰고 엔터를 누르면 Claude 가 찾아요. 찾은 대화 일부를 이 프로필의 Claude 계정으로 보내요 (누르면 끄기)"
                      : "자연어 검색: 문장으로 물으면 Claude 가 찾아요")
            if !useAI { toolsToggle }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(SwiftUI.Color(nsColor: .textBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
        .padding(.horizontal, 10).padding(.bottom, 8)
    }

    private var toolsToggle: some View {
        Toggle(isOn: $searchTools) { Image(systemName: "wrench.and.screwdriver") }
            .toggleStyle(.button)
            .controlSize(.small)
            .hint(searchTools ? "도구 입력·결과까지 찾는 중 (누르면 요청·답변만)" : "요청·답변만 찾는 중 (누르면 도구 입력·결과까지)")
    }

    private func askAI() {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        showRest = false
        ai.start(q, scope: scope, in: searchable, runner: model.claudeAsk(profileId: profileId))
    }

    /// 자연어 검색 결과: Claude 가 고른 세션(이유와 함께) 먼저, 그 아래 검색어로 찾은 나머지
    @ViewBuilder private func aiRows(_ s: HistoryAI.Search, _ every: [PastSession]) -> some View {
        let byId = Dictionary(every.map { ($0.sessionId, $0) }, uniquingKeysWith: { a, _ in a })
        let picked = Set(s.picks.map(\.sessionId))
        let rest = s.candidates.filter { !picked.contains($0) }.compactMap { byId[$0] }
        VStack(alignment: .leading, spacing: 3) {
            switch s.phase {
            case .keywords: Text("질문에서 검색어를 뽑는 중…")
            case .searching: Text("지난 대화를 찾는 중…")
            case .picking: Text("Claude 가 후보를 읽고 고르는 중…")
            case .done:
                if let e = s.error { Text(e).foregroundStyle(.orange) }
                else if s.picks.isEmpty { Text("질문에 맞는 세션을 찾지 못했어요") }
            }
            if !s.concepts.isEmpty { Text("검색어: " + s.concepts.map { $0.joined(separator: "/") }.joined(separator: ", ")).foregroundStyle(.tertiary) }
        }
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        if !s.picks.isEmpty {
            Section("Claude 가 고른 세션 \(s.picks.count)") {
                ForEach(s.picks, id: \.sessionId) { k in
                    if let p = byId[k.sessionId] { row(p, showPath: true, reason: k.reason) }
                }
            }
        }
        if !rest.isEmpty {
            // 관련이 적은 것이 많아 접어 둔다. 고른 것이 없으면 펼쳐서 직접 찾게 한다
            let open = showRest || (!s.running && s.picks.isEmpty)
            HStack(spacing: 5) {
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).rotationEffect(.degrees(open ? 90 : 0))
                Text("\(s.picks.isEmpty ? "찾은 후보" : "그 밖의 후보") \(rest.count)").font(.caption.weight(.semibold))
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary)
            .padding(.top, 6)
            .contentShape(Rectangle())
            .onTapGesture { showRest.toggle() }
            .hint("검색어는 맞지만 Claude 가 고르지 않은 세션")
            if open {
                ForEach(rest) { p in row(p, showPath: true, reason: s.matched[p.sessionId].map { "맞은 말: " + $0 }) }
            }
        }
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !useAI, !q.isEmpty else { hits = nil; searching = false; return }
        if submits == searchedSubmits { try? await Task.sleep(nanoseconds: 300_000_000) }
        guard !Task.isCancelled else { return }
        searchedSubmits = submits
        searching = true
        let list = searchable
        let tools = searchTools
        let cancel = HistorySearch.Cancel()
        let result = await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) {
                HistorySearch.run(q, in: list, tools: tools, cancel: cancel)
            }.value
        } onCancel: { cancel.cancel() }
        guard !Task.isCancelled, let result else { return }
        hits = result
        searching = false
    }

    /// 폴더 줄: 누르면 접고 편다. 세션이 바로 들어 있는 폴더(프로젝트)는 굵게
    private func folderRow(_ node: HistoryTree.Node, depth: Int) -> some View {
        let isOpen = !collapsed.contains(node.path)
        return HStack(spacing: 5) {
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(isOpen ? 90 : 0))
                .frame(width: 10)
            Image(systemName: node.sessions.isEmpty ? "folder" : "folder.fill")
                .foregroundStyle(node.sessions.isEmpty ? SwiftUI.Color.secondary : SwiftUI.Color.accentColor)
            Text(node.name)
                .fontWeight(node.sessions.isEmpty ? .regular : .semibold)
                .lineLimit(1).truncationMode(.head)
            Spacer(minLength: 4)
            Text("\(node.count)").font(.caption2).foregroundStyle(.tertiary)
        }
        .padding(.leading, CGFloat(depth) * 14)
        .contentShape(Rectangle())
        .onTapGesture {
            if isOpen { collapsed.insert(node.path) } else { collapsed.remove(node.path) }
        }
        .hint(node.path)
        .contextMenu {
            Button("Finder 에서 폴더 열기") { openInFinder(node.path) }
        }
    }

    private func row(_ p: PastSession, showPath: Bool, reason: String? = nil) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if !showPath {
                // 트리에서 폴더와 구분되게 대화 아이콘
                Image(systemName: "text.bubble")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                    .padding(.top, 2)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(p.displayName).lineLimit(1).foregroundStyle(.primary)
                if showPath {
                    Text(shortPath(p.cwd)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if let reason, !reason.isEmpty {
                    Text(reason).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if let place = model.openPlace(p) {
                let mine = if case .tab = place { true } else { false }
                Text(mine ? "열려 있음" : "다른 터미널")
                    .font(.caption2)
                    .foregroundStyle(.green)
                    .padding(.top, 1)
                    .hint(mine ? "지금 앱에 열려 있는 세션" : "다른 터미널에서 실행 중인 세션")
            }
            if let n = hits?[p.sessionId], n > 0 {
                Text("\(n)")
                    .font(.caption2.monospacedDigit())
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(SwiftUI.Color.accentColor.opacity(0.25), in: Capsule())
                    .padding(.top, 1)
                    .hint("대화에서 \(n)번 나옴")
            }
            if let n = model.artifactCounts[p.file.path] {
                Image(systemName: "doc.richtext")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 1)
                    .hint("아티팩트 \(n)개를 올린 세션")
            }
            Text(p.modified, format: .relative(presentation: .numeric))
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .tag(p.sessionId)
        .contextMenu {
            Button(openTitle(model.openPlace(p))) { model.open(p) }
            Button("Finder 에서 폴더 열기") { openInFinder(p.cwd) }
            Button("세션 ID 복사") { copy(p.sessionId) }
        }
    }
}

private func openTitle(_ place: AppModel.OpenPlace?) -> String {
    switch place {
    case .tab: return "열린 세션으로 가기"
    case .terminal: return "앱으로 가져오기"
    case nil: return "이어서 열기"
    }
}

/// 지난 대화 내용과 아래 정보 막대(폴더·마지막 사용·세션 ID·이어서 열기)
private struct ConversationPane: View {
    @EnvironmentObject var model: AppModel
    let past: PastSession
    /// 엔터로 이어서 열기. 검색창에 커서가 있으면 끈다 (엔터는 검색만)
    let enterOpens: Bool
    @State private var result: Conversation.Result?
    /// 이 세션이 올린 아티팩트 (기록 파일 전체에서 찾는다)
    @State private var artifacts: [Artifacts.Item] = []

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let r = result {
                    if r.items.isEmpty {
                        Text("보여 줄 대화가 없어요").foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ConversationMessages(result: r)
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            Divider()
            HStack(spacing: 16) {
                Label(shortPath(past.cwd), systemImage: "folder")
                    .lineLimit(1).truncationMode(.middle)
                    .hint("폴더: \(past.cwd)")
                Label(past.modified.formatted(date: .numeric, time: .shortened), systemImage: "clock")
                    .lineLimit(1).fixedSize()
                    .hint("마지막 사용")
                Text(past.sessionId).font(.caption.monospaced()).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    .hint("세션 ID")
                Spacer(minLength: 8)
                if !artifacts.isEmpty { ArtifactMenu(artifacts: artifacts) }
                Button("Finder") { openInFinder(past.cwd) }
                Button(openTitle(model.openPlace(past))) { model.open(past) }
                    .keyboardShortcut(enterOpens ? .defaultAction : nil)
                    .buttonStyle(.borderedProminent)
                    .hint(model.openPlace(past) == nil ? "claude --resume 으로 이 대화를 이어서 열어요" : "이미 열려 있는 세션이에요")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14).padding(.vertical, 8)
        }
        .task {
            let url = past.file
            result = await Task.detached(priority: .userInitiated) { Conversation.load(url) }.value
            artifacts = await Task.detached(priority: .utility) { Artifacts.find(in: url) }.value
        }
    }
}

/// 아티팩트 N ▾ → 제목을 누르면 브라우저로 연다
struct ArtifactMenu: View {
    let artifacts: [Artifacts.Item]

    var body: some View {
        Menu {
            ForEach(artifacts) { a in
                Button {
                    NSWorkspace.shared.open(a.url)
                } label: {
                    if let d = a.updated {
                        Text("\(a.title)  ·  \(d.formatted(date: .abbreviated, time: .shortened))")
                    } else {
                        Text(a.title)
                    }
                }
            }
            Divider()
            Button("링크 모두 복사") {
                copy(artifacts.map { "\($0.title)\n\($0.url.absoluteString)" }.joined(separator: "\n\n"))
            }
        } label: {
            Label("아티팩트 \(artifacts.count)", systemImage: "doc.richtext")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .hint("이 세션이 올린 아티팩트")
    }
}

/// 대화 줄 목록. 열면 맨 아래에서 시작하고, 맨 아래를 보고 있을 때만 새 대화를 따라간다
struct ConversationMessages: View {
    let result: Conversation.Result
    @StateObject private var pin = BottomPin()

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(result.items) { MessageRow(item: $0) }
            }
            .padding(16)
            .textSelection(.enabled)
            .foregroundStyle(SwiftUI.Color(nsColor: Theme.foreground))
            .background(ScrollFinder(pin: pin))
        }
        .background(SwiftUI.Color(nsColor: Theme.background))
        .overlay(alignment: .bottomTrailing) {
            if !pin.pinned {
                Button { pin.toBottom() } label: {
                    Label("맨 아래로", systemImage: "arrow.down")
                        .font(.callout)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.regularMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(16)
            }
        }
    }
}

/// 스크롤을 맨 아래에 붙여 둔다.
/// LazyVStack 은 안 그린 줄의 높이를 어림하므로 긴 대화에서는 ScrollViewReader 로 맨 아래에 정확히 가지 못한다.
/// 그래서 실제 NSScrollView 를 보고, 붙어 있는 동안 내용 높이가 바뀔 때마다 다시 맨 아래로 맞춘다
@MainActor
private final class BottomPin: ObservableObject {
    @Published private(set) var pinned = true
    private weak var scroll: NSScrollView?
    private var tokens: [NSObjectProtocol] = []
    private var height: CGFloat = 0
    private var moving = false
    private var scheduled = false

    func attach(_ sv: NSScrollView) {
        guard scroll !== sv, let doc = sv.documentView else { return }
        detach()
        scroll = sv
        sv.contentView.postsBoundsChangedNotifications = true
        sv.contentView.postsFrameChangedNotifications = true
        doc.postsFrameChangedNotifications = true
        func on(_ name: Notification.Name, _ object: AnyObject, _ run: @escaping @MainActor (BottomPin) -> Void) {
            tokens.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { if let self { run(self) } }
            })
        }
        // 사람이 스크롤하면 맨 아래인지에 따라 붙이거나 뗀다
        on(NSScrollView.didLiveScrollNotification, sv) { $0.update() }
        // 키보드 등 다른 방법의 이동. 내용 높이가 같이 바뀐 것은 배치가 다시 계산된 것이라 무시한다
        on(NSView.boundsDidChangeNotification, sv.contentView) { p in
            guard !p.moving, let h = p.scroll?.documentView?.frame.height, h == p.height else { return }
            p.update()
        }
        on(NSView.frameDidChangeNotification, doc) { $0.keep() }
        on(NSView.frameDidChangeNotification, sv.contentView) { $0.keep() }
        keep()
    }

    func detach() {
        tokens.forEach(NotificationCenter.default.removeObserver)
        tokens = []
        scroll = nil
    }

    func toBottom() {
        set(true)
        keep()
    }

    private var bottom: CGFloat {
        guard let sv = scroll, let doc = sv.documentView else { return 0 }
        return max(0, doc.frame.height - sv.contentView.bounds.height)
    }

    private func update() {
        guard let sv = scroll else { return }
        set(sv.contentView.bounds.minY >= bottom - 30)
    }

    private func set(_ v: Bool) {
        guard pinned != v else { return }
        // 화면을 그리는 도중에 바꾸지 않도록 값만 다음 차례에 알린다
        DispatchQueue.main.async { if self.pinned != v { self.pinned = v; if v { self.keep() } } }
    }

    /// 붙어 있으면 맨 아래로. 옮기면 새 줄이 그려지며 높이가 또 바뀌고, 그때 다시 불려 끝에 닿는다
    private func keep() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async {
            self.scheduled = false
            guard let sv = self.scroll, let doc = sv.documentView else { return }
            self.height = doc.frame.height
            guard self.pinned, abs(sv.contentView.bounds.minY - self.bottom) > 0.5 else { return }
            self.moving = true
            sv.contentView.scroll(to: NSPoint(x: 0, y: self.bottom))
            sv.reflectScrolledClipView(sv.contentView)
            self.moving = false
        }
    }
}

/// 자기가 들어 있는 NSScrollView 를 찾아 BottomPin 에 알려 준다
private struct ScrollFinder: NSViewRepresentable {
    let pin: BottomPin

    final class Finder: NSView {
        var pin: BottomPin?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { pin?.detach(); return }
            DispatchQueue.main.async { [weak self] in
                if let self, let sv = self.enclosingScrollView { self.pin?.attach(sv) }
            }
        }
        // 글자 선택·링크 클릭을 가로채지 않는다
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Finder {
        let v = Finder()
        v.pin = pin
        return v
    }

    func updateNSView(_ v: Finder, context: Context) { v.pin = pin }
}

/// 세션 화면의 대화 탭: 지금 열려 있는 세션의 대화를 기록 파일에서 읽어 보여 준다. 보고 있는 동안 새 내용을 따라 읽는다
struct SessionConversationPane: View {
    let sessionId: String
    let projectsDir: URL
    @State private var result: Conversation.Result?
    @State private var checked = false

    var body: some View {
        Group {
            if let r = result, !r.items.isEmpty {
                ConversationMessages(result: r)
            } else if checked {
                Text("아직 대화가 없어요").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            await followTranscript(sessionId: sessionId, in: projectsDir, every: 1.5,
                                   reader: { Conversation.Reader($0) }, read: { $0.read() },
                                   checked: { checked = true }) { result = $0 }
        }
    }
}

/// 상태 막대의 "아티팩트 N" 메뉴. 세션이 올린 아티팩트가 없으면 아무것도 보이지 않는다
struct SessionArtifacts: View {
    let sessionId: String
    let projectsDir: URL
    @State private var artifacts: [Artifacts.Item] = []

    var body: some View {
        ZStack {
            if !artifacts.isEmpty { ArtifactMenu(artifacts: artifacts) }
        }
        .task {
            await followTranscript(sessionId: sessionId, in: projectsDir, every: 3,
                                   reader: { Artifacts.Scanner($0) }, read: { $0.read() }) {
                if artifacts != $0 { artifacts = $0 }
            }
        }
    }
}

/// 세션 기록 파일이 커질 때마다 reader 로 이어 읽어 update 에 넘긴다. 화면에서 사라지면 task 가 취소되어 멈춘다
@MainActor
private func followTranscript<R: Sendable, T: Sendable>(
    sessionId: String, in root: URL, every seconds: Double,
    reader make: (URL) -> R, read: @escaping @Sendable (R) -> T,
    checked: () -> Void = {}, update: (T) -> Void
) async {
    var file: URL?
    var reader: R?
    var size = -1
    while !Task.isCancelled {
        if file == nil {
            file = await Task.detached { Transcript.file(sessionId: sessionId, in: root) }.value
        }
        if let url = file,
           let now = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, now != size {
            size = now
            let r = reader ?? make(url)
            reader = r
            let value = await Task.detached(priority: .userInitiated) { read(r) }.value
            guard !Task.isCancelled else { return }
            update(value)
        }
        checked()
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}

/// Claude Code 터미널 화면을 흉내 낸 한 줄: "> 요청", "⏺ 답변", "⏺ Bash(…)" + "⎿ 결과"
private struct MessageRow: View {
    let item: ConversationItem
    @State private var open = false
    @State private var hovering = false

    static let mono = Font.system(size: 13, design: .monospaced)
    static let dim = SwiftUI.Color(nsColor: Theme.foreground).opacity(0.55)

    var body: some View {
        switch item.kind {
        case .user, .command:
            // 터미널의 보낸 요청 줄: 회색 바탕 "> 글"
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(">").foregroundStyle(Self.dim)
                Text(item.text)
            }
            .font(Self.mono)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(SwiftUI.Color.white.opacity(0.08))
        case .assistant:
            bullet(.white) { MarkdownText(text: item.text).font(Self.mono) }
                // 마우스를 올리면 오른쪽 위에 답변 전체를 원문으로 복사하는 버튼
                .overlay(alignment: .topTrailing) {
                    if hovering {
                        CopyMarkdownButton(title: "답변 복사", source: item.text)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        case .tool:
            // 결과가 아직 없으면(실행 중) 흐린 점
            bullet(item.output.map { $0.error ? .red : .green } ?? Self.dim) {
                VStack(alignment: .leading, spacing: 2) {
                    title
                    if let o = item.output { ToolOutputView(output: o) }
                }
            }
        case .summary:
            // 압축 요약은 사람이 보낸 글이 아니라서 접어서 따로 보여 준다
            VStack(alignment: .leading, spacing: 8) {
                Button { open.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .rotationEffect(.degrees(open ? 90 : 0))
                        Text("이전 대화 요약")
                        Text("컨텍스트가 넘쳐 대화를 압축한 지점").foregroundStyle(.tertiary)
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Self.dim)
                if open {
                    MarkdownText(text: item.text).font(Self.mono).foregroundStyle(Self.dim)
                }
            }
            .font(Self.mono)
            .padding(.vertical, 6)
            .overlay(alignment: .top) { Rectangle().fill(Self.dim.opacity(0.4)).frame(height: 1) }
        }
    }

    /// "Bash(git status)" → 이름은 굵게, 괄호 안은 보통
    private var title: some View {
        let t = item.text
        let name = t.firstIndex(of: "(").map { String(t[..<$0]) } ?? t
        let rest = String(t.dropFirst(name.count))
        return (Text(name).bold() + Text(rest)).font(Self.mono).lineLimit(3)
    }

    private func bullet<C: View>(_ color: SwiftUI.Color, @ViewBuilder _ content: () -> C) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("⏺").font(Self.mono).foregroundStyle(color)
            content()
        }
    }
}

/// "⎿  Read 84 lines" 와 그 아래 출력·diff 줄
private struct ToolOutputView: View {
    let output: ToolOutput
    private let mono = MessageRow.mono
    private let dim = MessageRow.dim

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("⎿").foregroundStyle(dim)
            VStack(alignment: .leading, spacing: 0) {
                if let s = output.summary {
                    Text(s).foregroundStyle(output.error ? .red : dim)
                }
                ForEach(Array(output.lines.enumerated()), id: \.offset) { _, l in line(l) }
                if output.hidden > 0 {
                    Text("… +\(output.hidden) line\(output.hidden == 1 ? "" : "s")").foregroundStyle(dim)
                }
            }
        }
        .font(mono)
        .padding(.leading, 2)
    }

    @ViewBuilder private func line(_ l: ToolOutput.Line) -> some View {
        switch l {
        case .text(let s):
            Text(s).foregroundStyle(output.error ? .red : dim).lineLimit(1)
        case .added(let n, let s):
            diffRow(n, "+", s, SwiftUI.Color(red: 0.13, green: 0.36, blue: 0.16))
        case .removed(let n, let s):
            diffRow(n, "-", s, SwiftUI.Color(red: 0.45, green: 0.12, blue: 0.12))
        case .context(let n, let s):
            diffRow(n, " ", s, nil)
        case .link(let title, let url):
            // 터미널처럼 "⎿ Published 제목" 한 줄, 제목을 누르면 연다
            HStack(spacing: 8) {
                Text("Published").foregroundStyle(dim)
                Link(destination: url) {
                    Text(title).underline().lineLimit(1)
                }
                .foregroundStyle(SwiftUI.Color(nsColor: .linkColor))
                .pointingHandCursor()
                .hint(url.absoluteString)
            }
        }
    }

    private func diffRow(_ n: Int, _ mark: String, _ s: String, _ bg: SwiftUI.Color?) -> some View {
        HStack(spacing: 0) {
            Text(String(format: "%4d ", n)).foregroundStyle(dim)
            Text(mark + " " + s).lineLimit(1)
            Spacer(minLength: 0)
        }
        .background(bg ?? .clear)
    }
}

/// 전체 세션을 폴더 트리로 묶는다. 세션 없이 하위 폴더가 하나뿐인 폴더는 이어 붙인다 (~/projects/shop 처럼)
enum HistoryTree {
    final class Node {
        var name: String
        var path: String
        var children: [String: Node] = [:]
        var sessions: [PastSession] = []
        init(name: String, path: String) { self.name = name; self.path = path }

        /// 아래 세션 전체 수
        var count: Int { sessions.count + children.values.reduce(0) { $0 + $1.count } }
        /// 아래에서 가장 최근에 쓴 시각
        var latest: Date {
            max(sessions.map(\.modified).max() ?? .distantPast,
                children.values.map(\.latest).max() ?? .distantPast)
        }
    }

    struct Row: Identifiable {
        enum Kind { case folder(Node), session(PastSession) }
        let id: String
        let depth: Int
        let kind: Kind
    }

    static func rows(_ sessions: [PastSession], recent: Bool, collapsed: Set<String>) -> [Row] {
        let root = Node(name: "", path: "")
        for p in sessions {
            // 보이는 이름은 ~ 로 줄인 경로, 실제 경로는 그대로
            let shown = shortPath(p.cwd)
            var parts = shown.split(separator: "/").map(String.init)
            if shown.hasPrefix("/") { parts.insert("/", at: 0) }
            var node = root
            var real = shown.hasPrefix("~") ? Paths.userHome.path : ""
            for (i, c) in parts.enumerated() {
                if i == 0 && c == "~" {
                    // 홈은 실제 경로가 이미 들어 있다
                } else if c == "/" {
                    real = "/"
                } else {
                    real = real == "/" ? "/" + c : real + "/" + c
                }
                if node.children[c] == nil { node.children[c] = Node(name: c, path: real) }
                node = node.children[c]!
            }
            node.sessions.append(p)
        }
        var out: [Row] = []
        func sorted(_ nodes: [Node]) -> [Node] {
            recent ? nodes.sorted { $0.latest > $1.latest }
                   : nodes.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        func walk(_ n: Node, _ depth: Int) {
            let n = compact(n)
            out.append(Row(id: "dir:" + n.path, depth: depth, kind: .folder(n)))
            guard !collapsed.contains(n.path) else { return }
            let own = n.sessions.sorted(by: { $0.modified > $1.modified })
            let subs = sorted(Array(n.children.values))
            if recent {
                // 최근순: 세션과 하위 폴더(안의 가장 최근 시각)를 시각으로 섞는다 → 맨 위 세션이 가장 최근 대화
                var i = 0, j = 0
                while i < own.count || j < subs.count {
                    if j >= subs.count || (i < own.count && own[i].modified >= subs[j].latest) {
                        out.append(Row(id: own[i].sessionId, depth: depth + 1, kind: .session(own[i]))); i += 1
                    } else {
                        walk(subs[j], depth + 1); j += 1
                    }
                }
            } else {
                // 경로순: 이 폴더에서 연 세션 먼저(최근 것부터), 그 아래 하위 폴더
                for p in own { out.append(Row(id: p.sessionId, depth: depth + 1, kind: .session(p))) }
                for c in subs { walk(c, depth + 1) }
            }
        }
        for c in sorted(Array(root.children.values)) { walk(c, 0) }
        return out
    }

    /// 세션 없이 하위 폴더가 하나뿐이면 이어 붙인다
    private static func compact(_ n: Node) -> Node {
        var n = n
        while n.sessions.isEmpty, n.children.count == 1, let only = n.children.values.first {
            let merged = Node(name: (n.name == "/" ? "" : n.name) + "/" + only.name, path: only.path)
            merged.children = only.children
            merged.sessions = only.sessions
            n = merged
        }
        return n
    }
}

extension View {
    /// 링크처럼 손가락 커서 (macOS 13 에서도 되게 NSCursor 로)
    func pointingHandCursor() -> some View { modifier(PointingHand()) }
}

private struct PointingHand: ViewModifier {
    @State private var pushed = false

    func body(content: Content) -> some View {
        content
            .onHover { set($0) }
            // 마우스가 올라간 채 사라지면 onHover(false) 가 오지 않아 커서가 남는다
            .onDisappear { set(false) }
    }

    private func set(_ on: Bool) {
        guard on != pushed else { return }
        pushed = on
        if on { NSCursor.pointingHand.push() } else { NSCursor.pop() }
    }
}
