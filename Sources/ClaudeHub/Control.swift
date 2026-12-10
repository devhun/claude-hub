import AppKit

/// UI 확인용 원격 조작 (개발·시험 전용).
/// CLAUDE_HUB_CONTROL=<채널> 로 실행한 앱만 켜진다. 평소 실행에서는 아무것도 듣지 않는다.
/// 다른 프로세스가 분산 알림 "kr.huns.claudehub.control.<채널>" 로 명령을 보낸다:
///   cmd=snapshot name=<이름>   앱 창을 앱 데이터 폴더의 snapshots/<이름>-<번호>.png 로 저장
///   cmd=select id=<선택값>     사이드바 선택 (탭 id 등)
///   cmd=filter id=<프로필|all> 사이드바 프로필 탭
///   cmd=settings               설정 창 열기
///   cmd=quit                   앱 종료
/// 명령을 처리하면 snapshots/last.txt 에 결과를 한 줄 남긴다
enum Control {
    static var channel: String? { ProcessInfo.processInfo.environment["CLAUDE_HUB_CONTROL"] }
    static var dir: URL { Paths.supportDir.appendingPathComponent("snapshots") }

    @MainActor
    static func start(_ model: AppModel) {
        guard let channel, !channel.isEmpty else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("kr.huns.claudehub.control." + channel), object: nil, queue: .main
        ) { note in
            let info = (note.userInfo as? [String: String]) ?? [:]
            MainActor.assumeIsolated { handle(info, model) }
        }
        report("ready")
    }

    @MainActor
    private static func handle(_ info: [String: String], _ model: AppModel) {
        switch info["cmd"] {
        case "snapshot":
            report("snapshot " + snapshot(name: info["name"] ?? "shot").joined(separator: " "))
        case "select":
            model.selectedId = info["id"].flatMap { $0.isEmpty ? nil : $0 }
            report("select \(model.selectedId ?? "nil")")
        case "settings":
            NSApp.activate(ignoringOtherApps: true)
            // 앱 메뉴의 "설정…"(⌘,) 항목을 눌러 연다
            let appMenu = NSApp.mainMenu?.items.first?.submenu
            if let menu = appMenu, let i = menu.items.firstIndex(where: { $0.keyEquivalent == "," }) {
                menu.performActionForItem(at: i)
                report("settings")
            } else {
                report("settings 메뉴 없음")
            }
        case "filter":
            // 사이드바 프로필 탭 (id=all 이면 전체)
            model.profileFilter = info["id"] == "all" ? nil : info["id"]
            report("filter \(model.profileFilter ?? "all")")
        case "quit":
            report("quit")
            NSApp.terminate(nil)
        default:
            report("unknown \(info["cmd"] ?? "")")
        }
    }

    static func report(_ line: String) {
        try? (line + "\n").write(to: dir.appendingPathComponent("last.txt"), atomically: true, encoding: .utf8)
    }

    /// 보이는 앱 창을 하나씩 PNG 로 저장한다. 자기 창만 찍으므로 화면 기록 권한이 필요 없다
    @MainActor
    private static func snapshot(name: String) -> [String] {
        var files: [String] = []
        let windows = NSApp.windows.filter { $0.isVisible && $0.windowNumber > 0 && $0.frame.width > 100 }
        for (i, w) in windows.enumerated() {
            guard let cg = CGWindowListCreateImage(
                .null, .optionIncludingWindow, CGWindowID(w.windowNumber), [.boundsIgnoreFraming, .bestResolution])
            else { continue }
            let rep = NSBitmapImageRep(cgImage: cg)
            guard let png = rep.representation(using: .png, properties: [:]) else { continue }
            let url = dir.appendingPathComponent("\(name)-\(i).png")
            if (try? png.write(to: url)) != nil { files.append(url.lastPathComponent) }
        }
        return files
    }
}
