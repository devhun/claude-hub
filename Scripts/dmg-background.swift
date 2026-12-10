// DMG 창 배경 이미지를 그린다. 1배·2배 PNG 를 만든다.
// 배경을 바꿀 때만 실행해 Resources/dmg-background.tiff 를 다시 만든다:
//   swift Scripts/dmg-background.swift /tmp/bg
//   tiffutil -cathidpicheck /tmp/bg/bg.png /tmp/bg/bg@2x.png -out Resources/dmg-background.tiff
import AppKit

let W: CGFloat = 660, H: CGFloat = 420
// Finder 아이콘 중심 (창 왼쪽 위 기준). make-dmg.sh 의 아이콘 위치와 같아야 한다
let appX: CGFloat = 170, appsX: CGFloat = 490, iconY: CGFloat = 215
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."

let coral = NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)

func draw(scale: CGFloat, to path: String) {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(W * scale), pixelsHigh: Int(H * scale),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: W, height: H)
    NSGraphicsContext.saveGraphicsState()
    // 글자가 뒤집히지 않도록 뒤집힌 좌표계 컨텍스트를 쓴다
    let base = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = NSGraphicsContext(cgContext: base.cgContext, flipped: true)
    // 위쪽 기준 좌표로 그린다
    let flip = NSAffineTransform()
    flip.translateX(by: 0, yBy: H)
    flip.scaleX(by: 1, yBy: -1)
    flip.concat()

    // 배경: 따뜻한 밝은 색 그라데이션
    NSGradient(colors: [
        NSColor(srgbRed: 0.99, green: 0.97, blue: 0.95, alpha: 1),
        NSColor(srgbRed: 0.95, green: 0.91, blue: 0.87, alpha: 1),
    ])!.draw(in: NSRect(x: 0, y: 0, width: W, height: H), angle: 90)

    // 은은한 원 장식
    coral.withAlphaComponent(0.07).setFill()
    NSBezierPath(ovalIn: NSRect(x: -120, y: 250, width: 320, height: 320)).fill()
    NSBezierPath(ovalIn: NSRect(x: 500, y: -140, width: 300, height: 300)).fill()

    func text(_ s: String, size: CGFloat, weight: NSFont.Weight, color: NSColor, y: CGFloat) {
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        let attr: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color, .paragraphStyle: para,
        ]
        NSAttributedString(string: s, attributes: attr).draw(in: NSRect(x: 0, y: y, width: W, height: size * 1.6))
    }
    text("Claude Hub", size: 26, weight: .bold, color: NSColor(white: 0.15, alpha: 1), y: 34)
    text("Applications 폴더로 끌어다 놓아 설치하세요", size: 14, weight: .regular,
         color: NSColor(white: 0.38, alpha: 1), y: 74)

    // 아이콘 사이 화살표
    let x0 = appX + 82, x1 = appsX - 82
    let line = NSBezierPath()
    line.move(to: NSPoint(x: x0, y: iconY))
    line.line(to: NSPoint(x: x1 - 14, y: iconY))
    line.lineWidth = 5
    line.lineCapStyle = .round
    line.setLineDash([2, 11], count: 2, phase: 0)
    coral.setStroke()
    line.stroke()
    let head = NSBezierPath()
    head.move(to: NSPoint(x: x1, y: iconY))
    head.line(to: NSPoint(x: x1 - 18, y: iconY - 13))
    head.line(to: NSPoint(x: x1 - 18, y: iconY + 13))
    head.close()
    coral.setFill()
    head.fill()

    // 처음 열 때 안내
    text("처음 열 때 막히면  시스템 설정 › 개인정보 보호 및 보안  에서 ‘그래도 열기’를 누르세요",
         size: 11, weight: .regular, color: NSColor(white: 0.45, alpha: 1), y: 372)

    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

draw(scale: 1, to: out + "/bg.png")
draw(scale: 2, to: out + "/bg@2x.png")
