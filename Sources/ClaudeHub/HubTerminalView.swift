import AppKit
import SwiftTerm

/// 세션 터미널. SwiftTerm 의 한글 입력(IME)을 iTerm 처럼 자연스럽게 다듬었다.
///
/// 1. 조합 중에 엔터·탭·방향키를 누르면 macOS 한글 입력기는 마지막 글자 확정과 그 키를 한꺼번에 넘긴다.
///    두 바이트가 같은 순간에 도착하면 Claude 가 글자를 반영하기 전에 엔터를 처리해 마지막 글자가 빠진다.
///    → 조합 중인 글자를 먼저 확정해 보내고, 키는 조금 뒤에 따로 보낸다.
/// 2. 글자가 확정된 직후 다음 자모의 조합 표시가 바로 뜨는데, Claude 가 확정 글자를 아직 그리지 않아
///    커서가 제자리라 조합 표시가 방금 확정한 글자 위에 겹쳤다가 한 칸 튄다.
///    → 확정 직후엔 조합 표시를 숨겼다가 Claude 출력이 오면(또는 잠시 뒤) 새 커서 자리에 다시 띄운다.
///
/// `defaults write kr.huns.claudehub imeDebug -bool true` 로 켜면 입력 흐름을 앱 데이터 폴더의 ime.log 에 남긴다
/// (입력한 글자가 그대로 기록되므로 확인이 끝나면 끈다)
final class HubTerminalView: LocalProcessTerminalView {
    static var debug: Bool { UserDefaults.standard.bool(forKey: "imeDebug") }

    /// 조합 중에 누르면 확정과 키를 나눠 보낼 키: Return, keypad Enter, Tab, ←→↓↑
    private static let commitKeys: Set<UInt16> = [36, 76, 48, 123, 124, 125, 126]
    /// 확정한 글자를 보낸 뒤 키를 보내기까지 간격
    private static let keyDelay: TimeInterval = 0.03
    /// Claude 출력이 안 와도 조합 표시를 다시 띄우는 시간
    private static let echoTimeout: TimeInterval = 0.12

    /// 확정한 글자를 Claude 가 아직 그리지 않음
    private var awaitingEcho = false
    private var echoTimer: DispatchWorkItem?
    private var lastMarked: (string: Any, selected: NSRange, replacement: NSRange)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setProcessOutputHandler { [weak self] in
            DispatchQueue.main.async { self?.echoArrived() }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 미지원") }

    // MARK: 1. 조합 중 엔터·방향키

    override func interpretKeyEvents(_ events: [NSEvent]) {
        guard events.count == 1, let e = events.first, hasMarkedText(),
              Self.commitKeys.contains(e.keyCode),
              e.modifierFlags.intersection([.command, .control, .option]).isEmpty
        else {
            super.interpretKeyEvents(events)
            return
        }
        let text = attributedSubstring(forProposedRange: markedRange(), actualRange: nil)?.string ?? ""
        if Self.debug { log("commitKey  key=\(e.keyCode) text='\(text)'") }
        // 입력기의 조합을 버리고 같은 글자를 직접 확정한다
        inputContext?.discardMarkedText()
        if hasMarkedText() { unmarkText() }
        if !text.isEmpty { insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0)) }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.keyDelay) { [weak self] in
            guard let self else { return }
            if Self.debug { self.log("deliverKey key=\(e.keyCode)") }
            self.superInterpret(events)
        }
    }

    private func superInterpret(_ events: [NSEvent]) { super.interpretKeyEvents(events) }

    // MARK: 2. 확정 직후 조합 표시

    override func insertText(_ string: Any, replacementRange: NSRange) {
        let wasComposing = hasMarkedText()
        if Self.debug { log("insertText '\(text(of: string))'") }
        super.insertText(string, replacementRange: replacementRange)
        guard wasComposing else { return }
        awaitingEcho = true
        echoTimer?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.echoArrived() }
        echoTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.echoTimeout, execute: work)
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if Self.debug { log("setMarked  '\(text(of: string))' sel=\(selectedRange.location),\(selectedRange.length)") }
        lastMarked = (string, selectedRange, replacementRange)
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        if awaitingEcho { setOverlayHidden(true) }
    }

    override func unmarkText() {
        if Self.debug { log("unmark") }
        lastMarked = nil
        super.unmarkText()
    }

    /// Claude 가 확정 글자를 그렸다(또는 시간이 지났다) → 조합 표시를 새 커서 자리에 다시 띄운다
    private func echoArrived() {
        guard awaitingEcho else { return }
        awaitingEcho = false
        echoTimer?.cancel()
        echoTimer = nil
        if hasMarkedText(), let m = lastMarked {
            super.setMarkedText(m.string, selectedRange: m.selected, replacementRange: m.replacement)
        }
        setOverlayHidden(false)
    }

    /// SwiftTerm 이 커서 위에 띄우는 조합 표시 뷰
    private func setOverlayHidden(_ hidden: Bool) {
        for v in subviews where String(describing: type(of: v)) == "DictationOverlayTextView" {
            v.isHidden = hidden
        }
    }

    // MARK: 진단 기록

    private func text(of s: Any) -> String {
        (s as? NSAttributedString)?.string ?? (s as? String) ?? "?"
    }

    private func log(_ line: String) {
        let state = "kitty=\(keyboardModes.kittyFlags.rawValue) composing=\(hasMarkedText()) echo=\(awaitingEcho)"
        let stamp = String(format: "%.3f", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000))
        let entry = "\(stamp) \(line)  \(state)\n"
        let url = Paths.supportDir.appendingPathComponent("ime.log")
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(Data(entry.utf8))
            try? h.close()
        } else {
            try? Data(entry.utf8).write(to: url)
        }
    }
}
