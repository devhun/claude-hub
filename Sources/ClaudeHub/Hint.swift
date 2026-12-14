import AppKit
import SwiftUI

extension View {
    /// 마우스를 올리면 0.25초 뒤 이 항목 바로 위에 설명을 띄운다.
    /// macOS 기본 툴팁(.help)은 늦게 뜨고 마우스 위치 기준이라 상태 막대처럼 작은 항목에 쓰기 불편하다
    func hint(_ text: String) -> some View {
        background(HintAnchor(text: text))
    }
}

private struct HintAnchor: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> AnchorView { AnchorView() }
    func updateNSView(_ view: AnchorView, context: Context) { view.text = text }

    final class AnchorView: NSView {
        var text = ""
        private var pending: DispatchWorkItem?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                           owner: self))
        }

        override func mouseEntered(with event: NSEvent) {
            pending?.cancel()
            let panel = HintPanel.shared  // 메뉴가 열리는지 미리 지켜보게 여기서 만든다
            let work = DispatchWorkItem { [weak self] in
                guard let self, let window = self.window else { return }
                let rect = window.convertToScreen(self.convert(self.bounds, to: nil))
                panel.show(self.text, above: rect)
            }
            pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
        }

        override func mouseExited(with event: NSEvent) {
            pending?.cancel()
            HintPanel.shared.hide()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { pending?.cancel(); HintPanel.shared.hide() }
            super.viewWillMove(toWindow: newWindow)
        }

        // 클릭은 아래 SwiftUI 뷰로 보낸다
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// 설명 말풍선 창. 포커스를 가져가지 않고 마우스도 통과시켜 터미널 입력을 방해하지 않는다
private final class HintPanel {
    static let shared = HintPanel()

    private let panel: NSPanel
    private let label: NSTextField
    /// 메뉴가 열려 있는 동안은 띄우지 않는다 (같은 높이의 창이라 메뉴 항목을 가린다)
    private var menuOpen = false

    private init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = true

        let box = NSVisualEffectView()
        box.material = .toolTip
        box.state = .active
        box.wantsLayer = true
        box.layer?.cornerRadius = 7
        box.layer?.masksToBounds = true

        label = NSTextField(wrappingLabelWithString: "")
        label.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
        label.textColor = .labelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10),
            label.topAnchor.constraint(equalTo: box.topAnchor, constant: 7),
            label.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -7),
        ])
        panel.contentView = box

        let center = NotificationCenter.default
        center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { [weak self] _ in
            self?.menuOpen = true
            self?.hide()
        }
        center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { [weak self] _ in
            self?.menuOpen = false
        }
    }

    func show(_ text: String, above anchor: NSRect) {
        guard !text.isEmpty, !menuOpen else { return }
        label.stringValue = text
        label.preferredMaxLayoutWidth = 320
        let size = label.fittingSize
        let width = min(size.width, 320) + 20
        let height = label.sizeThatFits(NSSize(width: width - 20, height: .greatestFiniteMagnitude)).height + 14

        // 항목 가운데 위에 띄우고, 화면 밖으로 나가지 않게 맞춘다
        var origin = NSPoint(x: anchor.midX - width / 2, y: anchor.maxY + 6)
        if let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchor) })?.visibleFrame {
            origin.x = min(max(origin.x, screen.minX + 4), screen.maxX - width - 4)
            if origin.y + height > screen.maxY { origin.y = anchor.minY - height - 6 }
        }
        panel.setFrame(NSRect(origin: origin, size: NSSize(width: width, height: height)), display: true)
        panel.orderFrontRegardless()
    }

    func hide() { panel.orderOut(nil) }
}
