import AppKit
import SwiftUI

/// 파일을 16진수로 보여 준다. 보이는 줄만 파일에서 읽으므로 아주 큰 파일도 바로 열린다
struct HexView: NSViewRepresentable {
    let path: String
    /// 내용이 바뀌면 달라지는 값 (다시 읽을 때를 안다)
    let stamp: FileBrowser.Stamp

    func makeNSView(context: Context) -> HexNSView { HexNSView() }
    func updateNSView(_ v: HexNSView, context: Context) { v.open(path, stamp) }
}

final class HexNSView: NSView {
    private var path = ""
    private var stamp: FileBrowser.Stamp?
    private var file: FileHandle?
    private var size = 0
    /// 맨 위에 보이는 줄
    private var top = 0 { didSet { needsDisplay = true } }
    private var rest: CGFloat = 0
    private let scroller = NSScroller(frame: NSRect(x: 0, y: 0, width: 15, height: 100))
    /// 고른 범위 (시작, 끝. 끝도 포함)
    private var anchor: Int?, head: Int?

    private static let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    private let cell = ("0" as NSString).size(withAttributes: [.font: HexNSView.font]).width
    private let line: CGFloat = 20
    private let pad: CGFloat = 14

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        scroller.scrollerStyle = .legacy
        scroller.knobStyle = .light
        scroller.target = self
        scroller.action = #selector(scrolled)
        addSubview(scroller)
        setAccessibilityRole(.textArea)
        setAccessibilityLabel("16진수 보기")
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { try? file?.close() }

    func open(_ path: String, _ stamp: FileBrowser.Stamp) {
        guard path != self.path || stamp != self.stamp else { return }
        if path != self.path { top = 0; anchor = nil; head = nil }
        self.path = path
        self.stamp = stamp
        try? file?.close()
        file = FileHandle(forReadingAtPath: path)
        size = stamp.size
        if let h = head, h >= size { anchor = nil; head = nil }
        relayout()
    }

    // MARK: 배치

    private var perRow: Int { bounds.width - 15 >= x(ascii: 16, 16) + pad ? 16 : 8 }
    private var rows: Int { (size + perRow - 1) / perRow }
    private var visible: Int { max(1, Int((bounds.height - 16) / line)) }
    private var maxTop: Int { max(0, rows - visible) }
    private var digits: Int { max(8, String(max(0, size - 1), radix: 16).count) }
    private func x(hex i: Int) -> CGFloat { pad + cell * CGFloat(digits + 2 + i * 3 + i / 8) }
    private func x(ascii i: Int, _ n: Int) -> CGFloat { pad + cell * CGFloat(digits + 2 + n * 3 + n / 8 + 1 + i) }

    override func setFrameSize(_ s: NSSize) {
        // 한 줄의 바이트 수가 바뀌어도 보던 자리를 지킨다
        let at = top * perRow
        super.setFrameSize(s)
        top = at / perRow
        relayout()
    }

    private func relayout() {
        scroller.frame = NSRect(x: bounds.width - 15, y: 0, width: 15, height: bounds.height)
        top = min(top, maxTop)
        scroller.isHidden = maxTop == 0
        scroller.isEnabled = maxTop > 0
        scroller.knobProportion = CGFloat(visible) / CGFloat(max(rows, 1))
        scroller.doubleValue = maxTop == 0 ? 0 : Double(top) / Double(maxTop)
        needsDisplay = true
    }

    private func go(_ row: Int) { top = min(max(0, row), maxTop); relayout() }

    // MARK: 그리기

    private func read(_ from: Int, _ count: Int) -> [UInt8] {
        guard let file, count > 0, (try? file.seek(toOffset: UInt64(from))) != nil else { return [] }
        return [UInt8]((try? file.read(upToCount: count)) ?? Data())
    }

    override func draw(_ dirty: NSRect) {
        Theme.background.setFill()
        bounds.fill()
        let n = perRow, bytes = read(top * n, (visible + 1) * n)
        let dim: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: NSColor(white: 0.45, alpha: 1)]
        let plain: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: Theme.foreground]
        let high: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: NSColor.systemTeal]
        let picked = selection
        for r in 0..<((bytes.count + n - 1) / n) {
            let y = 8 + CGFloat(r) * line, at = (top + r) * n
            let hex = String(at, radix: 16, uppercase: true)
            (String(repeating: "0", count: max(0, digits - hex.count)) + hex as NSString).draw(at: NSPoint(x: pad, y: y), withAttributes: dim)
            for i in 0..<min(n, bytes.count - r * n) {
                let b = bytes[r * n + i], text = (0x20...0x7e).contains(b)
                if let picked, picked.contains(at + i) {
                    NSColor.controlAccentColor.withAlphaComponent(0.45).setFill()
                    let joined = i + 1 < n && picked.contains(at + i + 1)
                    NSRect(x: x(hex: i), y: y - 2, width: joined ? x(hex: i + 1) - x(hex: i) : cell * 2, height: line).fill()
                    NSRect(x: x(ascii: i, n), y: y - 2, width: cell, height: line).fill()
                }
                let style = b == 0 ? dim : text ? plain : high
                (String(format: "%02X", b) as NSString).draw(at: NSPoint(x: x(hex: i), y: y), withAttributes: style)
                ((text ? String(UnicodeScalar(b)) : "·") as NSString).draw(at: NSPoint(x: x(ascii: i, n), y: y), withAttributes: text ? plain : dim)
            }
        }
    }

    // MARK: 스크롤

    @objc private func scrolled() {
        switch scroller.hitPart {
        case .decrementPage: go(top - visible)
        case .incrementPage: go(top + visible)
        default: go(Int((scroller.doubleValue * Double(maxTop)).rounded()))
        }
    }

    override func scrollWheel(with e: NSEvent) {
        rest -= e.hasPreciseScrollingDeltas ? e.scrollingDeltaY : e.scrollingDeltaY * line
        let moved = (rest / line).rounded(.towardZero)
        rest -= moved * line
        if moved != 0 { go(top + Int(moved)) }
    }

    override func keyDown(with e: NSEvent) {
        switch e.specialKey {
        case .upArrow?: go(top - 1)
        case .downArrow?: go(top + 1)
        case .pageUp?: go(top - visible)
        case .pageDown?: go(top + visible)
        case .home?: go(0)
        case .end?: go(maxTop)
        default: super.keyDown(with: e)
        }
    }

    // MARK: 고르기·복사

    private var selection: ClosedRange<Int>? {
        guard let anchor, let head else { return nil }
        return min(anchor, head)...max(anchor, head)
    }

    private func byte(at p: NSPoint) -> Int? {
        let n = perRow, r = Int(((p.y - 8) / line).rounded(.down)) + top
        guard size > 0 else { return nil }
        let i = p.x >= x(ascii: 0, n) - cell / 2
            ? Int((p.x - x(ascii: 0, n)) / cell)
            : (0..<n).last { x(hex: $0) - cell / 2 <= p.x } ?? 0
        return min(max(0, r * n + min(max(0, i), n - 1)), size - 1)
    }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        let at = byte(at: convert(e.locationInWindow, from: nil))
        if !e.modifierFlags.contains(.shift) || anchor == nil { anchor = at }
        head = at
        needsDisplay = true
    }
    override func mouseDragged(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if p.y < 0 { go(top - 1) } else if p.y > bounds.height { go(top + 1) }
        head = byte(at: p)
        needsDisplay = true
    }

    /// ⌘C: 고른 바이트를 16진수로 복사 (한 번에 1MB 까지)
    @objc func copy(_ sender: Any?) {
        guard let s = selection else { return }
        let text = read(s.lowerBound, min(s.count, 1 << 20)).map { String(format: "%02X", $0) }.joined(separator: " ")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool { item.action != #selector(copy(_:)) || selection != nil }
}
