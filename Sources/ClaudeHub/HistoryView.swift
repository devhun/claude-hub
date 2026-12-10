import SwiftUI

/// 최근 세션 / 전체 세션 화면. 왼쪽에 지난 대화 목록(전체는 프로젝트 > 세션), 오른쪽에 고른 대화 내용과 이어서 열기
struct HistoryView: View {
    @EnvironmentObject var model: AppModel
    let all: Bool
    let profileId: String
    @State private var selected: String?

    private var sessions: [PastSession] { model.pastSessions(all: all, profileId: profileId) }

    /// 전체 세션 정렬: 경로(이름)순 / 최근순. 어느 쪽이든 폴더 트리로 보여 준다
    @AppStorage("historySort") private var sortRecent = false
    /// 접은 폴더 경로 (줄바꿈으로 이어 저장). 기본은 모두 펼침이고, 다른 화면에 갔다 오거나 앱을 다시 켜도 기억한다
    @AppStorage("historyCollapsed") private var collapsedRaw = ""
    private var collapsed: Set<String> {
        get { Set(collapsedRaw.split(separator: "\n").map(String.init)) }
        nonmutating set { collapsedRaw = newValue.sorted().joined(separator: "\n") }
    }

    var body: some View {
        let list = sessions
        RatioSplit(fraction: 0.3, minLeft: 240, minRight: 480) {
            VStack(spacing: 0) {
                HStack {
                    Text(all ? "전체 세션" : "최근 \(Int(AppModel.recentDays))일").font(.headline)
                    Text("\(list.count)").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if all {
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
                Divider()
                List(selection: $selected) {
                    if all {
                        ForEach(HistoryTree.rows(list, recent: sortRecent, collapsed: collapsed)) { r in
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
                ConversationPane(past: p).id(p.sessionId)
            } else {
                Text(!model.pastLoaded ? "지난 세션을 읽는 중…" : list.isEmpty ? "지난 세션이 없어요" : "왼쪽에서 세션을 고르세요")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { if selected == nil { selected = list.first?.sessionId } }
        // 기록을 다 읽기 전에 들어왔으면 읽은 뒤 첫 세션을 고른다
        .onChange(of: model.pastLoaded) { _ in if selected == nil { selected = sessions.first?.sessionId } }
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

    private func row(_ p: PastSession, showPath: Bool) -> some View {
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
            }
            Spacer(minLength: 0)
            Text(p.modified, format: .relative(presentation: .numeric))
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .tag(p.sessionId)
        .contextMenu {
            Button("이어서 열기") { model.resume(p) }
            Button("Finder 에서 폴더 열기") { openInFinder(p.cwd) }
            Button("세션 ID 복사") { copy(p.sessionId) }
        }
    }
}

/// 지난 대화 내용과 아래 정보 막대(폴더·마지막 사용·세션 ID·이어서 열기)
private struct ConversationPane: View {
    @EnvironmentObject var model: AppModel
    let past: PastSession
    @State private var result: Conversation.Result?

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let r = result {
                    if r.items.isEmpty {
                        Text("보여 줄 대화가 없어요").foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        messages(r)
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
                Label(past.modified.formatted(date: .abbreviated, time: .shortened), systemImage: "clock")
                    .hint("마지막 사용")
                Text(past.sessionId).font(.caption.monospaced()).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    .hint("세션 ID")
                Spacer(minLength: 8)
                Button("Finder") { openInFinder(past.cwd) }
                Button("이어서 열기") { model.resume(past) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .hint("claude --resume 으로 이 대화를 이어서 열어요")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14).padding(.vertical, 8)
        }
        .task {
            let url = past.file
            result = await Task.detached(priority: .userInitiated) { Conversation.load(url) }.value
        }
    }

    private func messages(_ r: Conversation.Result) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if r.truncated {
                        Text("앞부분은 생략했어요 (최근 대화만 보여 줘요)")
                            .font(.caption).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                    }
                    ForEach(r.items) { MessageRow(item: $0).id($0.id) }
                }
                .padding(16)
                .textSelection(.enabled)
                .foregroundStyle(SwiftUI.Color(nsColor: Theme.foreground))
            }
            .background(SwiftUI.Color(nsColor: Theme.background))
            // 열면 마지막 대화가 보이게
            .onAppear { proxy.scrollTo(r.items.last?.id, anchor: .bottom) }
        }
    }
}

/// Claude Code 터미널 화면을 흉내 낸 한 줄: "> 요청", "⏺ 답변", "⏺ Bash(…)" + "⎿ 결과"
private struct MessageRow: View {
    let item: ConversationItem
    @State private var open = false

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
        case .tool:
            bullet(item.output?.error == true ? .red : .green) {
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
