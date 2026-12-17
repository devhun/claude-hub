import AppKit
import SwiftUI

struct ClaudeHubApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @ObservedObject private var model = AppModel.shared

    @ObservedObject private var updates = UpdateController.shared

    var body: some Scene {
        Window("Claude Hub", id: "main") {
            ContentView()
                .environmentObject(model)
                .environmentObject(updates)
                .frame(minWidth: 820, minHeight: 520)
        }
        .commands {
            HubCommands(model: model)
            CommandGroup(after: .appInfo) {
                Button("업데이트 확인…") { updates.check(manual: true) }
                    .disabled(updates.busy)
            }
        }

        // 상태 막대의 브랜치를 누르면 여는 git 창 (폴더마다 하나)
        WindowGroup("Git", id: "git", for: String.self) { $dir in
            if let dir { GitWindowView(dir: dir) }
        }

        // 폰·태블릿 브라우저 접속 (실험실)
        Window("원격 접속", id: "remote") { RemoteWindow() }
            .windowResizability(.contentSize)

        Settings {
            SettingsView().environmentObject(model).environmentObject(updates)
        }
    }
}

private struct HubCommands: Commands {
    @ObservedObject var model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("새 세션…") { model.chooseFolderAndCreate() }
                .keyboardShortcut("t")
            Menu("최근 폴더에서 새 세션") {
                ForEach(model.recentDirs, id: \.self) { dir in
                    Button(shortPath(dir)) { model.newSession(in: dir) }
                }
            }
            .disabled(model.recentDirs.isEmpty)
        }
        CommandMenu("세션") {
            Button("세션 닫기") { model.closeSelected() }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(model.selected == nil)
            Button("다시 열기") { model.reopenSelected() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(model.selected?.running ?? true)
            Divider()
            Button("이전 세션") { model.selectOffset(-1) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
            Button("다음 세션") { model.selectOffset(1) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
            Divider()
            ForEach(1..<10) { i in
                Button("세션 \(i)") { model.select(index: i - 1) }
                    .keyboardShortcut(KeyEquivalent(Character("\(i)")))
                    .disabled(model.numberedTabs.count < i)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // 시험·시연 인스턴스는 실제 앱과 번들 ID 가 같아 macOS 가 저장하는 "다시 열 창" 상태를 같이 쓴다.
        // 시험 중에 연 git 창이 실제 앱을 켤 때 되살아나지 않도록, 창 상태를 읽지도 남기지도 않는다
        // (인자 영역은 저장되지 않아 실제 앱 설정은 그대로)
        guard Paths.isTest else { return }
        UserDefaults.standard.setVolatileDomain(
            ["NSQuitAlwaysKeepsWindows": false, "ApplePersistenceIgnoreState": true],
            forName: UserDefaults.argumentDomain)
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
                (note.object as? NSWindow)?.isRestorable = false
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppAppearance.apply()
        AppModel.shared.bootstrap()
    }

    /// 앱을 끄면 열린 세션 목록을 저장하고 세션을 모두 끈다 (다음 실행 때 --resume 으로 다시 엶)
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // 저장하지 않은 파일이 있으면 묻는다
        guard CodeViewer.confirmQuit() else { return .terminateCancel }
        // 작업 중인 세션이 있으면 바로 끄지 않고 물어본다 (끝나면 종료 / 지금 종료 / 취소)
        guard AppModel.shared.confirmQuitWithBusySessions() else { return .terminateCancel }
        AppModel.shared.prepareQuit {
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
