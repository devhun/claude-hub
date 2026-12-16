import AppKit
// macOS 아이콘(1024, 타일 100…924)에서 원격 웹의 아이콘(Resources/web)을 만든다.
// - icon-192·512: macOS 아이콘을 그대로 줄인 것 (둥근 모양, 바깥 투명). 시작 화면·설치 안내에 그대로 나온다
// - apple-touch-icon: 꽉 찬 정사각형. 둘레의 투명한 여백을 잘라 내고 둥근 모서리 바깥은 타일 가장자리 색으로 채운다
//   (iOS 가 모양을 다시 잘라 쓴다). maskable 아이콘은 만들지 않는다 (삼성 인터넷이 시작 화면에 네모나게 그대로 씀)
//   iconutil -c iconset Resources/AppIcon.icns -o /tmp/a.iconset
//   swift Scripts/web-icons.swift /tmp/a.iconset/icon_512x512@2x.png Resources/web
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
let src = NSBitmapImageRep(data: NSImage(contentsOfFile: CommandLine.arguments[1])!.tiffRepresentation!)!.cgImage!
let out = CommandLine.arguments[2]
// 같은 색 공간에서 색을 뽑으려고 sRGB 로 먼저 그린다
let base = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 1024 * 4, space: srgb,
                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
base.draw(src, in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
let px = base.data!.assumingMemoryBound(to: UInt8.self)
// 위가 0 인 줄 번호의 왼쪽 가장자리 안쪽 색. 모서리라 비어 있으면 가장 가까운 채워진 줄
func pixel(_ x: Int, _ y: Int) -> (CGFloat, CGFloat, CGFloat, UInt8) {
    let i = (y * 1024 + x) * 4   // CGContext 메모리는 위 줄부터
    return (CGFloat(px[i]) / 255, CGFloat(px[i + 1]) / 255, CGFloat(px[i + 2]) / 255, px[i + 3])
}
var rows = [CGColor](repeating: CGColor(gray: 0, alpha: 1), count: 1024)
var filled: [Int] = []
for y in 100..<924 where pixel(110, y).3 == 255 { filled.append(y) }
for y in 0..<1024 {
    let near = filled.min(by: { abs($0 - y) < abs($1 - y) })!
    let p = pixel(110, near)
    rows[y] = CGColor(colorSpace: srgb, components: [p.0, p.1, p.2, 1])!
}
let tile = base.makeImage()!.cropping(to: CGRect(x: 106, y: 106, width: 812, height: 812))!
func make(_ size: Int, scale: CGFloat, _ name: String) {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let s = CGFloat(size) * scale, o = (CGFloat(size) - s) / 2
    for py in 0..<size {
        let t = (CGFloat(size - 1 - py) - o) / s           // 그림 좌표(아래가 0) → 타일 안 위치(위가 0)
        ctx.setFillColor(rows[Int(106 + min(max(t, 0), 1) * 811)])
        ctx.fill(CGRect(x: 0, y: py, width: size, height: 1))
    }
    ctx.interpolationQuality = .high
    ctx.draw(tile, in: CGRect(x: o, y: o, width: s, height: s))
    try! NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out + "/" + name))
}
make(180, scale: 1, "apple-touch-icon.png")
// 둥근 모양 그대로
for size in [192, 512] {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.draw(src, in: CGRect(x: 0, y: 0, width: size, height: size))
    try! NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out + "/icon-\(size).png"))
}
