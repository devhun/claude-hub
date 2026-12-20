import AppKit

/// 임시 진단: 세션을 오간 뒤 파일 탭 클릭이 먹지 않는 문제 조사용 (원인을 찾으면 지운다).
/// 파일 탭이 보이는 동안의 클릭과 파일 탭 상태를 앱 데이터 폴더의 diag-files.log 에 한 줄씩 남긴다
@MainActor
enum FileDiag {
    static let url = Paths.supportDir.appendingPathComponent("diag-files.log")
    private static var monitor: Any?
    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    static func start() {
        guard monitor == nil else { return }
        log("── 진단 시작")
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { e in
            if let tab = AppModel.shared.selected, tab.pane == .files, let w = e.window { record(e, w, tab) }
            return e
        }
    }

    static func log(_ s: String) {
        let line = clock.string(from: Date()) + " " + s + "\n"
        let data = Data(line.utf8)
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            // 2MB 가 넘으면 비우고 새로 쓴다
            if let end = try? h.seekToEnd(), end > 2_000_000 { try? h.truncate(atOffset: 0) }
            try? h.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }

    private static func name(_ p: String?) -> String { p.map { ($0 as NSString).lastPathComponent } ?? "-" }

    private static func describe(_ v: NSView) -> String {
        let f = v.convert(v.bounds, to: nil)
        var t = String(describing: type(of: v))
        if t.count > 48 { t = String(t.prefix(48)) + "…" }
        return "\(t)@\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))\(v.isHidden ? " hidden" : "")\(v.alphaValue < 1 ? " a=\(v.alphaValue)" : "")"
    }

    private static func record(_ e: NSEvent, _ w: NSWindow, _ tab: SessionTab) {
        let p = e.locationInWindow
        let hit = w.contentView?.superview?.hitTest(p) ?? w.contentView?.hitTest(p)
        var chain: [String] = []
        var v = hit
        while let x = v, chain.count < 7 { chain.append(describe(x)); v = x.superview }
        let f = tab.files
        let fr = w.firstResponder.map { String(describing: type(of: $0)).prefix(40) } ?? "nil"
        log("\(e.type == .leftMouseDown ? "down" : "up  ") tab=\(tab.id.prefix(8)) \(name(f.root)) sel=\(name(f.selected)) shown=\(name(f.shown?.path)) mode=\(f.mode.rawValue)"
            + " key=\(w.isKeyWindow) fr=\(fr) at=\(Int(p.x)),\(Int(p.y)) hit=" + chain.joined(separator: " < "))
    }
}
