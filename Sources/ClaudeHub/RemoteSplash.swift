import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// iOS 홈 화면 웹앱의 시작 화면.
/// iOS 는 manifest 로 시작 화면을 만들지 않고, 페이지가 기기 화면에 정확히 맞는 이미지(apple-touch-startup-image)를
/// 기종별로 지정해야 한다. 홈 화면에 추가할 때 받아 저장해 두므로 이미지를 바꾸면 다시 추가해야 보인다.
/// 이미지는 파일로 두지 않고 요청받을 때 그린다 (가운데 앱 아이콘, 배경은 투명)
enum RemoteSplash {
    /// 세로 기준 화면 크기 (CSS 픽셀)와 배율. 최근 iPhone·iPad 위주. 목록에 없는 기종은 빈 시작 화면이 나온다
    private static let screens: [(w: Int, h: Int, scale: Int, pad: Bool)] = [
        (440, 956, 3, false),   // iPhone 16·17 Pro Max
        (430, 932, 3, false),   // iPhone 14 Pro Max, 15 Plus·Pro Max, 16 Plus
        (420, 912, 3, false),   // iPhone Air
        (402, 874, 3, false),   // iPhone 16 Pro, 17, 17 Pro
        (393, 852, 3, false),   // iPhone 14 Pro, 15, 15 Pro, 16
        (390, 844, 3, false),   // iPhone 12, 12 Pro, 13, 13 Pro, 14, 16e
        (428, 926, 3, false),   // iPhone 12·13 Pro Max, 14 Plus
        (375, 812, 3, false),   // iPhone X, XS, 11 Pro, 12·13 mini
        (414, 896, 3, false),   // iPhone XS Max, 11 Pro Max
        (414, 896, 2, false),   // iPhone XR, 11
        (414, 736, 3, false),   // iPhone 8 Plus
        (375, 667, 2, false),   // iPhone SE 2·3세대, 8
        (1032, 1376, 2, true),  // iPad Pro 13 (M4)
        (1024, 1366, 2, true),  // iPad Pro 12.9, iPad Air 13
        (834, 1210, 2, true),   // iPad Pro 11 (M4)
        (834, 1194, 2, true),   // iPad Pro 11, iPad Air 11
        (820, 1180, 2, true),   // iPad Air 10.9, iPad 10세대
        (834, 1112, 2, true),   // iPad Air 3세대
        (810, 1080, 2, true),   // iPad 7~9세대
        (768, 1024, 2, true),   // iPad mini 5세대 이전, iPad 6세대 이전
        (744, 1133, 2, true),   // iPad mini 6·7세대
    ]

    /// 페이지 머리에 넣을 링크. 세로는 모든 기종, 가로는 iPad 만 (iPhone 웹앱은 세로로 시작한다)
    static let links: String = {
        var out: [String] = []
        for s in screens {
            let shapes = s.pad ? [(s.w, s.h, "portrait"), (s.h, s.w, "landscape")] : [(s.w, s.h, "portrait")]
            for (w, h, o) in shapes {
                let media = "(device-width: \(s.w)px) and (device-height: \(s.h)px) and (-webkit-device-pixel-ratio: \(s.scale)) and (orientation: \(o))"
                out.append("<link rel=\"apple-touch-startup-image\" media=\"\(media)\" href=\"%BASE%/\(name(w * s.scale, h * s.scale))\">")
            }
        }
        return out.joined(separator: "\n    ")
    }()

    private static func name(_ w: Int, _ h: Int) -> String { "splash-\(w)x\(h).png" }

    /// 목록에 있는 크기만 그린다 (아무 크기나 그리게 두지 않는다)
    private static let allowed: Set<String> = Set(screens.flatMap { s -> [String] in
        let shapes = s.pad ? [(s.w, s.h), (s.h, s.w)] : [(s.w, s.h)]
        return shapes.map { w, h in name(w * s.scale, h * s.scale) }
    })

    private static var cache: [String: Data] = [:]
    private static let lock = NSLock()

    /// "splash-1179x2556.png" 같은 이름의 이미지. 목록에 없으면 nil
    static func image(_ file: String) -> Data? {
        guard allowed.contains(file) else { return nil }
        lock.lock(); defer { lock.unlock() }
        if let d = cache[file] { return d }
        let size = file.dropFirst("splash-".count).dropLast(".png".count).split(separator: "x").compactMap { Int($0) }
        guard size.count == 2, let d = draw(size[0], size[1]) else { return nil }
        cache[file] = d
        return d
    }

    private static func draw(_ w: Int, _ h: Int) -> Data? {
        // 배경은 그리지 않는다 (투명). 화면 모드에 맞는 배경을 iOS 가 깔아 주기를 기대한다
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        if let url = Bundle.main.resourceURL?.appendingPathComponent("web/icon-512.png"),
           let src = CGImageSourceCreateWithURL(url as CFURL, nil), let icon = CGImageSourceCreateImageAtIndex(src, 0, nil) {
            let side = CGFloat(min(w, h)) * 0.3
            ctx.interpolationQuality = .high
            ctx.draw(icon, in: CGRect(x: (CGFloat(w) - side) / 2, y: (CGFloat(h) - side) / 2, width: side, height: side))
        }
        guard let image = ctx.makeImage() else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }
}
