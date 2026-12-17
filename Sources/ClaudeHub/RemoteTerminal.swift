import AppKit
import SwiftTerm

/// 터미널 화면을 웹으로 보낼 모양으로 바꾼다. 처음 한 번만 전부 보내고, 그 뒤로는 바뀐 줄만 보낸다
final class RemoteTerminalFeed {
    private weak var terminal: LocalProcessTerminalView?
    private static let history = 400

    private var started = false
    /// 전체 화면 프로그램이 떠 있는지 (스크롤을 프로그램에 넘겨야 하는지)
    private var alternate = false
    private var top = 0
    private var cols = 0
    private var rows = 0
    private var hadHistory = false
    private var cursor = (-1, -1)
    /// 기본 글자·배경색 (화면 모드를 바꾸면 달라진다)
    private var colors = ["", ""]
    /// 보낸 줄 (줄 번호 → 내용)
    private var sent: [Int: NSArray] = [:]

    init(_ terminal: LocalProcessTerminalView) { self.terminal = terminal }

    /// 지난번과 달라진 내용. 없으면 nil (아무 스레드에서나 부를 수 있다)
    func next() -> [String: Any]? {
        guard let terminal, var s = terminal.terminalContentSnapshot(region: .history(maximumScrollbackRows: started ? 1 : Self.history))
        else { return nil }
        // 크기가 바뀌었거나 화면을 지웠으면 처음부터 다시 보낸다
        let alt = terminal.terminalInputStateSnapshot()?.isAlternateBuffer ?? false
        let reset = !started || alt != alternate || s.dimensions.cols != cols || s.dimensions.rows != rows || s.liveTopRow < top
            || (hadHistory && s.capturedRange.lowerBound == s.liveTopRow)
        if reset, started {
            guard let all = terminal.terminalContentSnapshot(region: .history(maximumScrollbackRows: Self.history)) else { return nil }
            s = all
        } else if started, s.liveTopRow > top {
            let from = max(top, s.liveTopRow - Self.history)
            guard let more = terminal.terminalContentSnapshot(region: .rows(from..<(s.liveTopRow + s.dimensions.rows))) else { return nil }
            s = more
        }
        if reset { sent = [:] }
        var changed: [Any] = []
        for row in s.rows {
            let line = Self.line(row, s) as NSArray
            if sent[row.absoluteRow] == line { continue }
            sent[row.absoluteRow] = line
            changed.append([row.absoluteRow, line])
        }
        let here = (s.cursorRow, s.cursorColumn)
        let now = [s.foregroundColor, s.backgroundColor].map { $0.map(Self.hex) ?? "" }
        guard reset || !changed.isEmpty || here != cursor || s.liveTopRow != top || now != colors else { return nil }
        colors = now
        started = true
        alternate = alt
        top = s.liveTopRow
        cols = s.dimensions.cols
        rows = s.dimensions.rows
        hadHistory = s.capturedRange.lowerBound < s.liveTopRow
        cursor = here
        sent = sent.filter { $0.key >= top }
        return ["t": "term", "alt": alt, "reset": reset, "top": top, "cols": cols, "rows": rows,
                "cur": [here.0, here.1], "lines": changed, "fg": now[0], "bg": now[1]]
    }

    /// 한 줄 = [[글, 글자색, 바탕색, 꾸밈, 칸 종류], …]. 칸 종류 0: 보통 글, 1: 한 칸 기호들, 2: 두 칸 글자들 (1·2 는 \u{1f} 로 나눔)
    private static func line(_ row: TerminalContentRowSnapshot, _ s: TerminalContentSnapshot) -> [[Any]] {
        var out: [[Any]] = []
        var text = "", last: Attribute?, lastKind = 0
        func flush() {
            guard let a = last, !text.isEmpty else { return }
            out.append([text] + style(a, s) + [lastKind])
            text = ""
        }
        var end = row.cells.count
        while end > 0, row.cells[end - 1].isBlank || row.cells[end - 1].text == " ", plain(row.cells[end - 1].attribute) { end -= 1 }
        for cell in row.cells[..<end] where cell.width > 0 {
            let hidden = cell.attribute.style.contains(.invisible)
            let t = cell.isBlank || hidden ? String(repeating: " ", count: cell.width) : cell.text
            let v = t.unicodeScalars.first?.value ?? 32
            // 선·블록 문자는 고정폭 글꼴에 있어 보통 글로 둔다
            let kind = v < 0x7f || (0x2500...0x259f).contains(v) ? 0 : cell.width > 1 ? 2 : 1
            if last != cell.attribute || lastKind != kind { flush() }
            if kind > 0, !text.isEmpty { text += "\u{1f}" }
            text += t
            last = cell.attribute
            lastKind = kind
        }
        flush()
        return out
    }

    private static func plain(_ a: Attribute) -> Bool {
        guard a.style.isDisjoint(with: [.inverse, .underline, .crossedOut]) else { return false }
        switch a.bg {
        case .defaultColor, .defaultInvertedColor: return true
        default: return false
        }
    }

    private static func hex(_ p: SwiftTerm.Color) -> String { String(format: "#%02x%02x%02x", p.red >> 8, p.green >> 8, p.blue >> 8) }

    private static func style(_ a: Attribute, _ s: TerminalContentSnapshot) -> [Any] {
        func hex(_ c: Attribute.Color) -> String {
            switch c {
            case .ansi256(let code):
                guard Int(code) < s.palette.count else { return "" }
                let p = s.palette[Int(code)]
                return String(format: "#%02x%02x%02x", p.red >> 8, p.green >> 8, p.blue >> 8)
            case .trueColor(let r, let g, let b): return String(format: "#%02x%02x%02x", r, g, b)
            case .defaultColor, .defaultInvertedColor: return ""
            }
        }
        var fg = hex(a.fg), bg = hex(a.bg)
        if a.style.contains(.inverse) { (fg, bg) = (bg.isEmpty ? s.backgroundColor.map(Self.hex) ?? "#1c1c1f" : bg, fg.isEmpty ? s.foregroundColor.map(Self.hex) ?? "#e6e6e8" : fg) }
        var flags = 0
        if a.style.contains(.bold) { flags |= 1 }
        if a.style.contains(.underline) { flags |= 2 }
        if a.style.contains(.italic) { flags |= 4 }
        if a.style.contains(.dim) { flags |= 8 }
        if a.style.contains(.crossedOut) { flags |= 16 }
        return [fg, bg, flags]
    }
}

/// 웹에서 온 입력을 터미널로 보낸다 (메인 큐에서 부른다)
enum RemoteInput {
    /// Claude 의 "지금 보내기". 예전 방식으로는 엔터와 구분되지 않아 CSI u 로 보낸다
    private static let ctrlEnter = "\u{1b}[13;5u"

    /// 전체 화면으로 그리는 프로그램(Claude 의 fullscreen)은 터미널에 지난 내용이 없어 직접 넘겨야 한다.
    /// Mac 앱에서 휠을 굴릴 때처럼 휠 신호를 보낸다 (n > 0 이면 위로)
    static func wheel(_ n: Int, to t: LocalProcessTerminalView) {
        guard let s = t.terminalInputStateSnapshot(), s.isAlternateBuffer, n != 0 else { return }
        guard s.mouseMode != .off else { key(n > 0 ? "pageup" : "pagedown", to: t); return }
        let one = "\u{1b}[<\(n > 0 ? 64 : 65);\(max(1, s.dimensions.cols / 2));\(max(1, s.dimensions.rows / 2))M"
        t.send(txt: String(repeating: one, count: Int(min(n.magnitude, 20))))
    }

    static func key(_ name: String, to t: LocalProcessTerminalView) {
        let app = t.terminalInputStateSnapshot()?.applicationCursor ?? false
        func arrow(_ c: String) -> String { (app ? "\u{1b}O" : "\u{1b}[") + c }
        let bytes: String
        switch name {
        case "enter": bytes = "\r"
        case "ctrl-enter": bytes = ctrlEnter
        case "esc": bytes = "\u{1b}"
        case "tab": bytes = "\t"
        case "shift-tab": bytes = "\u{1b}[Z"
        case "backspace": bytes = "\u{7f}"
        case "up": bytes = arrow("A")
        case "down": bytes = arrow("B")
        case "right": bytes = arrow("C")
        case "left": bytes = arrow("D")
        case "pageup": bytes = "\u{1b}[5~"
        case "pagedown": bytes = "\u{1b}[6~"
        case "1", "2", "3", "4", "5", "6", "7", "8", "9": bytes = name
        default:
            // ctrl-a … ctrl-z
            guard name.hasPrefix("ctrl-"), name.count == 6, let c = name.last?.asciiValue, (97...122).contains(c) else { return }
            bytes = String(UnicodeScalar(c - 96))
        }
        t.send(txt: bytes)
    }

    /// 글을 넣고, 원하면 조금 뒤 엔터를 보낸다 (한꺼번에 보내면 엔터가 글의 줄바꿈으로 처리될 수 있다)
    @MainActor
    /// enterDelay: 글을 넣고 엔터까지 기다릴 시간. 너무 빠르면 Claude Code 가 붙여넣기의 일부로 보고 제출하지 않는다
    static func text(_ raw: String, enter: Bool, now: Bool = false, enterDelay: Double = 0.12, to t: LocalProcessTerminalView) {
        let s = String(String.UnicodeScalarView(raw.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars.filter {
            $0 == "\n" || $0 == "\t" || !($0.value < 0x20 || (0x7f...0x9f).contains($0.value))
        }))
        if s.contains("\n") { t.pasteText(s) } else if !s.isEmpty { t.send(txt: s) }
        guard enter else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + (s.isEmpty ? 0 : enterDelay)) { [weak t] in t?.send(txt: now ? ctrlEnter : "\r") }
    }
}
