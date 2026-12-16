import SwiftUI

/// 터미널 위 오른쪽에 떠 있는 서브에이전트 패널. 터미널 크기는 바꾸지 않는다
struct SubagentPanel: View {
    @ObservedObject var tab: SessionTab

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("서브에이전트").font(.callout.bold())
                Spacer()
                Text(counts).font(.caption).foregroundStyle(.secondary)
                Button { tab.subPanel = false } label: { Image(systemName: "xmark").font(.caption) }
                    .buttonStyle(.borderless).hint("숨기기 (탭 줄의 서브에이전트 버튼으로 다시 열어요)")
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(tab.subagents) { a in
                        SubagentRow(agent: a, selected: a.id == tab.subSelected)
                            .contentShape(Rectangle())
                            .onTapGesture { tab.subSelected = a.id }
                    }
                }
            }
            .frame(maxHeight: min(CGFloat(tab.subagents.count) * 52, 210))
            Divider()
            if let id = tab.subSelected, let a = tab.subagents.first(where: { $0.id == id }) {
                SubagentFeed(agent: a, entries: tab.subEntries[id] ?? [])
                    .id(id)
            } else {
                Spacer()
            }
        }
        .frame(width: 400)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(SwiftUI.Color.secondary.opacity(0.35)))
        .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
        .padding(12)
    }

    private var counts: String {
        let run = tab.subagents.filter { $0.state == .running }.count
        let rest = tab.subagents.count - run
        return [run > 0 ? "진행 \(run)" : nil, rest > 0 ? "끝남 \(rest)" : nil].compactMap { $0 }.joined(separator: " · ")
    }
}

/// 진행 중이면 도는 표시, 끝나면 체크, 멈췄으면 느낌표
struct SubagentStateIcon: View {
    let state: Subagent.State

    var body: some View {
        switch state {
        case .running: Spinner()
        case .done: Image(systemName: "checkmark").font(.caption2.bold()).foregroundStyle(.green).frame(width: 12)
        case .stopped: Image(systemName: "exclamationmark").font(.caption2.bold()).foregroundStyle(.orange).frame(width: 12)
        }
    }
}

/// 도는 주황 고리 (작은 ProgressView 는 목록에서 너무 흐리다)
struct Spinner: View {
    @State private var turn = false

    var body: some View {
        Circle().trim(from: 0, to: 0.72)
            .stroke(SwiftUI.Color.orange, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
            .frame(width: 10, height: 10)
            .rotationEffect(.degrees(turn ? 360 : 0))
            .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: turn)
            .frame(width: 12, height: 12)
            .onAppear { turn = true }
    }
}

/// 걸린 시간: 진행 중이면 지금까지, 끝났으면 마지막 기록까지
func subagentElapsed(_ a: Subagent, now: Date = Date()) -> String {
    let s = Int(max(0, (a.state == .running ? now : a.updated).timeIntervalSince(a.started)))
    return s >= 3600 ? "\(s / 3600):" + String(format: "%02d:%02d", s % 3600 / 60, s % 60) : "\(s / 60):" + String(format: "%02d", s % 60)
}

private struct SubagentRow: View {
    let agent: Subagent
    let selected: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            SubagentStateIcon(state: agent.state).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(agent.title).font(.callout.weight(.semibold)).lineLimit(1)
                    Spacer()
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        Text(subagentElapsed(agent, now: ctx.date)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                Text(agent.state == .stopped ? "멈춤 · " + agent.last : agent.last)
                    .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(selected ? SwiftUI.Color.secondary.opacity(0.18) : .clear)
        .overlay(alignment: .leading) {
            if selected { Rectangle().fill(SwiftUI.Color.orange).frame(width: 3) }
        }
    }
}

/// 고른 서브에이전트의 기록. 맨 아래를 보고 있으면 새 내용을 따라간다
private struct SubagentFeed: View {
    let agent: Subagent
    let entries: [SubagentEntry]
    @State private var bottomY: CGFloat = 0
    @State private var viewHeight: CGFloat = 0
    /// 맨 아래 표시가 화면 안에 있으면 따라가는 중
    private var atBottom: Bool { bottomY <= viewHeight + 24 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(agent.title).font(.callout.bold()).lineLimit(1)
                if !agent.kind.isEmpty { tag(agent.kind) }
                if agent.background { tag("백그라운드") }
                Spacer()
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(entries) { EntryView(entry: $0) }
                        // 맨 아래 표시: 보이면 따라가는 중
                        GeometryReader { g in
                            SwiftUI.Color.clear.preference(key: BottomKey.self, value: g.frame(in: .named("feed")).minY)
                        }
                        .frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal, 12).padding(.bottom, 10)
                }
                .coordinateSpace(name: "feed")
                .background(GeometryReader { g in SwiftUI.Color.clear.onAppear { viewHeight = g.size.height }.onChange(of: g.size.height) { viewHeight = $0 } })
                .onPreferenceChange(BottomKey.self) { bottomY = $0 }
                .onAppear { proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: entries.last?.id) { _ in
                    if atBottom { proxy.scrollTo("bottom", anchor: .bottom) }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !atBottom {
                        Button { proxy.scrollTo("bottom", anchor: .bottom) } label: {
                            Label("최신으로", systemImage: "arrow.down").font(.caption)
                        }
                        .buttonStyle(.borderedProminent).controlSize(.small).padding(10)
                    }
                }
            }
        }
    }

    private func tag(_ s: String) -> some View {
        Text(s).font(.caption2).padding(.horizontal, 6).padding(.vertical, 1)
            .background(SwiftUI.Color.secondary.opacity(0.2), in: Capsule()).foregroundStyle(.secondary)
    }
}

private struct BottomKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private struct EntryView: View {
    let entry: SubagentEntry
    @State private var open = false

    var body: some View {
        switch entry.kind {
        case .task, .report:
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.kind == .task ? "받은 지시" : "결과 보고").font(.caption2).foregroundStyle(.secondary)
                Text(clip(entry.text, lines: open ? nil : 6)).font(.callout).textSelection(.enabled)
                more(entry.text, 6)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(SwiftUI.Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            .overlay(alignment: .leading) {
                Rectangle().fill(entry.kind == .task ? SwiftUI.Color.blue : .green).frame(width: 3)
                    .clipShape(RoundedRectangle(cornerRadius: 1.5))
            }
        case .text:
            Text(clip(entry.text, lines: open ? nil : 8)).font(.callout).textSelection(.enabled)
            more(entry.text, 8)
        case .tool:
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("⏺").font(.caption).foregroundStyle(.orange)
                Text(entry.text).font(.caption.monospaced()).lineLimit(open ? nil : 2).textSelection(.enabled)
            }
            .onTapGesture { open.toggle() }
        case .result:
            VStack(alignment: .leading, spacing: 2) {
                Text(clip(entry.text, lines: open ? 200 : 3)).font(.caption.monospaced()).foregroundStyle(.secondary)
                    .textSelection(.enabled)
                more(entry.text, 3)
            }
            .padding(.leading, 18)
        }
    }

    @ViewBuilder private func more(_ s: String, _ lines: Int) -> some View {
        if s.split(separator: "\n", omittingEmptySubsequences: false).count > lines {
            Button(open ? "접기" : "결과 전체 보기") { open.toggle() }
                .buttonStyle(.link).font(.caption2)
        }
    }

    private func clip(_ s: String, lines: Int?) -> String {
        guard let lines else { return s }
        let all = s.split(separator: "\n", omittingEmptySubsequences: false)
        return all.count > lines ? all.prefix(lines).joined(separator: "\n") : s
    }
}

/// 탭 줄 오른쪽 버튼: 서브에이전트 패널을 숨기거나 보인다. 서브에이전트가 없는 세션에는 없다
struct SubagentToggle: View {
    @ObservedObject var tab: SessionTab

    var body: some View {
        if !tab.subagents.isEmpty {
            let run = tab.subagents.filter { $0.state == .running }.count
            Button {
                if tab.pane != .terminal { tab.pane = .terminal; tab.subPanel = true } else { tab.subPanel.toggle() }
            } label: {
                HStack(spacing: 6) {
                    if run > 0 { Spinner() }
                    else { Image(systemName: "checkmark").font(.caption2.bold()).foregroundStyle(.green) }
                    Text(run > 0 ? "서브에이전트 \(run)" : "서브에이전트").font(.callout)
                }
                .padding(.horizontal, 10).padding(.vertical, 3)
                .background(on ? SwiftUI.Color.orange.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(on ? SwiftUI.Color.orange : SwiftUI.Color.secondary.opacity(0.4)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hint(on ? "서브에이전트 패널 숨기기" : "서브에이전트 패널 보기")
        }
    }

    private var on: Bool { tab.subPanel && tab.pane == .terminal }
}

/// 사이드바 세션 줄 아래 서브에이전트 줄
struct SubagentSidebarRows: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var tab: SessionTab

    var body: some View {
        ForEach(tab.subagents) { a in
            HStack(spacing: 6) {
                SubagentStateIcon(state: a.state)
                Text(a.title).font(.caption).lineLimit(1)
                Spacer(minLength: 4)
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    Text(subagentElapsed(a, now: ctx.date)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .foregroundStyle(a.id == tab.subSelected && tab.subPanel ? .primary : .secondary)
            .contentShape(Rectangle())
            .onTapGesture {
                model.selectedId = tab.id
                tab.pane = .terminal
                tab.subSelected = a.id
                tab.subPanel = true
            }
        }
    }
}
