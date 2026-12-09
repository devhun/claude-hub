// 앱 아이콘 생성: 크기별 PNG 로 iconset 폴더를 만든다
//   ./Scripts/make-icon.sh   → Resources/AppIcon.icns
// 디자인: 둥근 사각형 바탕 + 가운데 허브와 둘레 세션 노드를 잇는 선
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let outDir = CommandLine.arguments.dropFirst().first ?? "AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
let cs = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

/// 1024 기준 좌표로 그리고 pixels 크기로 축소해 저장
func render(pixels: Int, to path: String) {
    let ctx = CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    ctx.interpolationQuality = .high
    // 그림자는 좌표 변환의 영향을 받지 않으므로 직접 비율을 곱한다
    let k = CGFloat(pixels) / 1024

    // 바탕: macOS 아이콘 격자(824pt 본체, 여백 100pt)에 맞춘 둥근 사각형
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12 * k), blur: 28 * k, color: color(0x000000, 0.35))
    ctx.addPath(shape)
    ctx.setFillColor(color(0x2A1A14))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    let gradient = CGGradient(
        colorsSpace: cs, colors: [color(0xF0956A), color(0xC9562F)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(
        gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    // 위쪽 은은한 광택
    let gloss = CGGradient(
        colorsSpace: cs, colors: [color(0xFFFFFF, 0.18), color(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gloss, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 560), options: [])
    ctx.restoreGState()

    // 허브와 세션 노드
    let center = CGPoint(x: 512, y: 512)
    let orbit: CGFloat = 250
    let count = 6
    let nodes = (0..<count).map { i -> CGPoint in
        let angle = CGFloat(i) / CGFloat(count) * 2 * .pi + .pi / 2
        return CGPoint(x: center.x + cos(angle) * orbit, y: center.y + sin(angle) * orbit)
}

ctx.setStrokeColor(color(0xFFFFFF, 0.75))
ctx.setLineWidth(22)
ctx.setLineCap(.round)
for p in nodes {
    ctx.move(to: center)
    ctx.addLine(to: p)
}
ctx.strokePath()

func dot(_ p: CGPoint, _ r: CGFloat, _ fill: CGColor) {
    ctx.setFillColor(fill)
    ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
}

ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -6 * k), blur: 14 * k, color: color(0x5A2010, 0.35))
for (i, p) in nodes.enumerated() {
    // 맨 위 노드 하나는 "작업 중" 초록으로 표시
    dot(p, 50, i == 0 ? color(0x6FE3A0) : color(0xFFFFFF))
}
dot(center, 104, color(0xFFFFFF))
ctx.restoreGState()
dot(center, 52, color(0xD8653A))

let image = ctx.makeImage()!
let dest = CGImageDestinationCreateWithURL(
    URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, image, nil)
CGImageDestinationFinalize(dest)
}

for base in [16, 32, 128, 256, 512] {
    render(pixels: base, to: "\(outDir)/icon_\(base)x\(base).png")
    render(pixels: base * 2, to: "\(outDir)/icon_\(base)x\(base)@2x.png")
}
print("생성: \(outDir)")
