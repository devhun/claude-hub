import AppKit
import SwiftUI

/// Apple 명령줄 도구(Command Line Tools). git 과 Swift·C 언어 서버가 들어 있다.
/// 설치되지 않은 Mac 의 /usr/bin/git 은 실행할 때마다 macOS 설치 창을 띄우기만 하므로, 부르기 전에 진짜 도구가 있는지 확인한다
@MainActor
final class AppleTools: ObservableObject {
    static let shared = AppleTools()

    /// 시험용: CLAUDE_HUB_SIMULATE_TOOLS=<폴더> 이면 그 폴더만 보고, 설치 창 대신 그 안의 installing 파일이 있는 동안을 설치 중으로 본다
    private nonisolated static let simulated = Paths.isTest ? ProcessInfo.processInfo.environment["CLAUDE_HUB_SIMULATE_TOOLS"] : nil
    /// xcode_select_link 는 사용자가 고른 Xcode 나 명령줄 도구를 가리킨다 (다른 이름·위치의 Xcode)
    private nonisolated static let folders = simulated.map { [$0] } ?? [
        "/var/db/xcode_select_link", "/Library/Developer/CommandLineTools", "/Applications/Xcode.app/Contents/Developer",
    ].flatMap { [$0 + "/usr/bin", $0 + "/Toolchains/XcodeDefault.xctoolchain/usr/bin"] }

    nonisolated static func find(_ name: String) -> URL? { first(name, in: folders) }
    /// 명령줄 도구의 git, 없으면 Homebrew 등으로 설치한 git
    nonisolated static var git: URL? { find("git") ?? (simulated == nil ? first("git", in: ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"]) : nil) }

    /// 링크로 실행하면 서버가 옆의 도구들을 찾지 못하므로 실제 경로를 돌려준다
    private nonisolated static func first(_ name: String, in dirs: [String]) -> URL? {
        dirs.map { URL(fileURLWithPath: $0 + "/" + name) }.first { FileManager.default.isExecutableFile(atPath: $0.path) }?.resolvingSymlinksInPath()
    }

    // MARK: 설치

    @Published private(set) var installing = false
    @Published private(set) var error: String?
    static let waiting = "macOS 설치 창에서 설치를 누르세요. 끝나면 저절로 켜져요."

    /// macOS 의 설치 창을 띄우고 끝날 때까지 기다린다. 사용자가 창을 닫으면 설치 전으로 돌아간다
    func install() {
        guard !installing else { return }
        installing = true
        error = nil
        LanguageServers.shared.toolsChanged()
        Task {
            let opened = Self.simulated != nil ? true : await Task.detached { () -> Bool in
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
                p.arguments = ["--install"]
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                guard (try? p.run()) != nil else { return false }
                p.waitUntilExit()
                return p.terminationStatus == 0
            }.value
            // 설치 창은 조금 늦게 뜬다. 파일은 설치 도중에 먼저 생길 수 있어 창이 일을 마칠 때까지 기다린다
            var closed = 0, found = 0
            while true {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                let open = Self.installerOpen
                closed = open ? 0 : closed + 1
                found = ["git", "sourcekit-lsp", "clangd"].allSatisfy { Self.find($0) != nil } ? found + 1 : 0
                // 다 끝난 뒤에도 완료 창을 닫지 않고 둘 수 있다
                if found > 0, !open || found > 15 { break }
                if closed >= (opened ? 8 : 1) { break }
            }
            installing = false
            if found == 0, !opened { error = "macOS 설치 창을 열지 못했어요. 시스템 설정 > 일반 > 소프트웨어 업데이트에서 Command Line Tools 를 확인해 주세요." }
            LanguageServers.shared.toolsChanged()
        }
    }

    private static var installerOpen: Bool {
        if let s = simulated { return FileManager.default.fileExists(atPath: s + "/installing") }
        return !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dt.CommandLineTools.installondemand").isEmpty
    }
}

/// git 이 없는 Mac 에서 Git 화면에 보여 주는 설치 안내
struct GitMissingView: View {
    @ObservedObject private var tools = AppleTools.shared
    /// 설치가 끝났을 때
    let done: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "arrow.triangle.branch").font(.system(size: 28)).foregroundStyle(.secondary)
            Text("이 Mac 에 git 이 없어요").font(.headline)
            Text(tools.installing ? AppleTools.waiting : "Apple 명령줄 도구를 설치하면 쓸 수 있어요. 무료이고 약 3GB 예요.\nSwift·C 함수 이동과 코드 힌트도 함께 켜져요.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if let e = tools.error { Text(e).font(.callout).foregroundStyle(.orange).multilineTextAlignment(.center) }
            if tools.installing { ProgressView().controlSize(.small) } else { Button("Apple 명령줄 도구 설치") { tools.install() } }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: tools.installing) { on in if !on, AppleTools.git != nil { done() } }
    }
}

/// 설정의 Apple 명령줄 도구 줄
struct AppleToolsSetting: View {
    @ObservedObject private var tools = AppleTools.shared

    var body: some View {
        let git = AppleTools.git
        SettingRow(title: "Apple 명령줄 도구") {
            SettingNote(tools.error ?? (tools.installing ? AppleTools.waiting : git != nil ? "git: " + git!.path : "Git 화면과 Swift·C 언어 서버에 필요해요. 무료이고 약 3GB 예요."),
                        tools.error == nil ? .secondary : .orange)
        } control: {
            if tools.installing { ProgressView().controlSize(.small) }
            else if git != nil { Text("설치됨").foregroundStyle(.secondary) }
            else { Button("설치") { tools.install() }.accessibilityLabel("Apple 명령줄 도구 설치") }
        }
    }
}
