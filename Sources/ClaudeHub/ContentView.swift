import AppKit
import SwiftTerm
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 200, ideal: 250, max: 360)
        } detail: {
            if let tab = model.selected {
                SessionDetail(tab: tab)
            } else {
                EmptyState()
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) { NewSessionMenu() }
        }
        .navigationTitle(model.selected?.displayName ?? "Claude Hub")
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
                            Button("Finder 에서 폴더 열기") {
                                NSWorkspace.shared.open(URL(fileURLWithPath: tab.cwd))
                            }
                            Button("세션 ID 복사") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(tab.sessionId, forType: .string)
                            }
                            Divider()
                            Button("세션 닫기") { model.close(tab) }
                        }
                }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if model.tabs.isEmpty && model.ready {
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

// MARK: - 세션 화면

private struct SessionDetail: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var tab: SessionTab

    var body: some View {
        TerminalHost(terminal: tab.terminal)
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
            Button("새 세션…") { model.chooseFolderAndCreate() }
                .controlSize(.large).keyboardShortcut(.defaultAction)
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

// MARK: - 설정

struct SettingsView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section("알림") {
                Toggle("작업 완료 알림", isOn: $model.notifyDone)
                Toggle("입력 필요 알림", isOn: $model.notifyWaiting)
                Text("보고 있는 세션의 알림은 띄우지 않아요.").font(.caption).foregroundStyle(.secondary)
            }
            Section("실행") {
                Toggle("로그인 시 실행", isOn: $model.launchAtLogin)
                Text("켜 두면 재부팅 후 지난 세션을 자동으로 다시 엽니다.").font(.caption).foregroundStyle(.secondary)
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
