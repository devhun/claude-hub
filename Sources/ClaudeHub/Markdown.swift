import SwiftUI

/// 대화 내용의 Markdown 을 블록(제목·문단·목록·표·코드·인용·구분선)으로 나눠 그린다.
/// 글자 꾸밈(굵게·기울임·`코드`·링크)은 SwiftUI 기본 해석을 쓴다
struct MarkdownText: View {
    let text: String
    /// 그림 경로의 기준 폴더. 있으면(파일 보기) 이 Mac 에 있는 그림을 그린다
    var images: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(Markdown.blocks(text, images: images != nil).enumerated()), id: \.offset) { _, block in
                view(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func view(_ block: Markdown.Block) -> some View {
        switch block {
        case .heading(let level, let s):
            // 본문(13pt)의 **굵게** 와 구분되게 단계마다 크기를 달리한다. 큰 제목 둘은 밑에 줄도 긋는다
            VStack(alignment: .leading, spacing: 5) {
                Text(Markdown.inline(s))
                    .font(.system(size: Self.headingSize(level), weight: .bold, design: .monospaced))
                if level <= 2 {
                    Rectangle().fill(SwiftUI.Color.primary.opacity(0.15)).frame(height: 1)
                }
            }
            .padding(.top, level <= 2 ? 12 : 8)
        case .paragraph(let s):
            InlineText(Markdown.inline(s))
        case .list(let items):
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(item.marker).foregroundStyle(.secondary)
                        InlineText(Markdown.inline(item.text))
                    }
                    .padding(.leading, CGFloat(item.level) * 16)
                }
            }
        case .code(let s):
            ScrollView(.horizontal) {
                Text(s).padding(10)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(SwiftUI.Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
        case .markdown(let source):
            VStack(alignment: .leading, spacing: 4) {
                MarkdownText(text: source)
                    .padding(10)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(SwiftUI.Color.primary.opacity(0.15)))
                CopyMarkdownButton(title: "원문 복사", source: source)
            }
        case .table(let header, let rows, let source):
            VStack(alignment: .leading, spacing: 4) {
                TableLayout(columns: header.count) {
                    ForEach(header.indices, id: \.self) { i in cell(header[i], row: 0) }
                    ForEach(rows.indices, id: \.self) { r in
                        ForEach(header.indices, id: \.self) { i in
                            cell(i < rows[r].count ? rows[r][i] : "", row: r + 1)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(SwiftUI.Color.primary.opacity(0.15)))
                CopyMarkdownButton(title: "표 복사", source: source)
            }
        case .quote(let s):
            InlineText(Markdown.inline(s))
                .foregroundStyle(.secondary)
                .padding(.leading, 10)
                .overlay(alignment: .leading) { Rectangle().fill(.tertiary).frame(width: 3) }
        case .image(let alt, let src):
            if let base = images, let img = Markdown.localImage(src, base) {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                    .frame(maxWidth: img.size.width, alignment: .leading)
                    .accessibilityLabel(alt)
            } else {
                Label(alt.isEmpty ? src : alt, systemImage: "photo").font(.caption).foregroundStyle(.secondary).help(src)
            }
        case .rule:
            Divider()
        }
    }

    private static func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: return 20
        case 2: return 17
        case 3: return 15
        default: return 14
        }
    }

    /// 표 한 칸. 칸을 꽉 채워 바탕과 윗줄을 그리므로 옆 칸과 이어져 보인다
    private func cell(_ s: String, row: Int) -> some View {
        InlineText(Markdown.inline(s))
            .fontWeight(row == 0 ? .semibold : .regular)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(SwiftUI.Color.primary.opacity(row == 0 ? 0.08 : 0))
            .overlay(alignment: .top) {
                if row > 0 { Rectangle().fill(SwiftUI.Color.primary.opacity(0.12)).frame(height: 1) }
            }
    }
}

/// 표 배치: 열 너비를 글 길이와 쓸 수 있는 너비로 나누고, 줄 높이는 그 줄에서 가장 높은 칸에 맞춘다.
/// (Grid 는 접히는 글의 높이를 한 줄로 계산해 줄이 겹쳤다)
private struct TableLayout: Layout {
    let columns: Int

    struct Cache {
        var ideal: [CGFloat] = []
        var width: CGFloat = -1
        var widths: [CGFloat] = []
        var heights: [CGFloat] = []
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }
    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache = Cache() }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        measure(proposal.width ?? .infinity, subviews, &cache)
        return CGSize(width: cache.widths.reduce(0, +), height: cache.heights.reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        measure(proposal.width ?? .infinity, subviews, &cache)
        var y = bounds.minY
        for (r, h) in cache.heights.enumerated() {
            var x = bounds.minX
            for (c, w) in cache.widths.enumerated() where r * columns + c < subviews.count {
                subviews[r * columns + c].place(at: CGPoint(x: x, y: y), anchor: .topLeading,
                                                proposal: ProposedViewSize(width: w, height: h))
                x += w
            }
            y += h
        }
    }

    private func measure(_ width: CGFloat, _ subviews: Subviews, _ cache: inout Cache) {
        guard columns > 0, cache.width != width else { return }
        if cache.ideal.isEmpty {
            cache.ideal = Array(repeating: 0, count: columns)
            for (i, v) in subviews.enumerated() {
                cache.ideal[i % columns] = max(cache.ideal[i % columns], ceil(v.sizeThatFits(.unspecified).width))
            }
        }
        cache.width = width
        cache.widths = Self.fit(cache.ideal, into: width)
        cache.heights = stride(from: 0, to: subviews.count, by: columns).map { start in
            (start..<min(start + columns, subviews.count)).map { i in
                ceil(subviews[i].sizeThatFits(ProposedViewSize(width: cache.widths[i - start], height: nil)).height)
            }.max() ?? 0
        }
    }

    /// 모두 들어가면 글 길이 그대로, 넘치면 짧은 열은 그대로 두고 긴 열끼리 남은 너비를 똑같이 나눈다
    static func fit(_ ideal: [CGFloat], into width: CGFloat) -> [CGFloat] {
        guard ideal.reduce(0, +) > width else { return ideal }
        var out = ideal
        var left = width
        var count = ideal.count
        for i in ideal.indices.sorted(by: { ideal[$0] < ideal[$1] }) {
            out[i] = min(ideal[i], max(40, floor(left / CGFloat(count))))
            left -= out[i]
            count -= 1
        }
        return out
    }
}

/// 표나 답변을 Markdown 원문으로 복사
struct CopyMarkdownButton: View {
    let title: String
    let source: String
    @State private var done = false
    @State private var hovering = false

    var body: some View {
        Button {
            copy(source)
            done = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { done = false }
        } label: {
            // 마우스를 올리면 링크처럼 파란 글자와 밑줄
            Label {
                Text(done ? "복사했어요" : title).underline(hovering)
            } icon: {
                Image(systemName: done ? "checkmark" : "doc.on.doc")
            }
                .font(.caption)
                .foregroundStyle(hovering ? SwiftUI.Color(nsColor: .linkColor) : SwiftUI.Color.secondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .pointingHandCursor()
        .hint("Markdown 원문으로 복사해요")
    }
}

enum Markdown {
    enum Block {
        case heading(Int, String)
        case paragraph(String)
        case list([(level: Int, marker: String, text: String)])
        case code(String)
        /// ```markdown 코드블록 (원문)
        case markdown(String)
        /// 머리 칸, 줄, Markdown 원문
        case table([String], [[String]], String)
        case quote(String)
        /// 설명, 경로 (파일을 볼 때만 나온다)
        case image(String, String)
        case rule
    }

    /// 인터넷에 있는 그림은 받지 않는다 (파일을 여는 것만으로 밖에 요청이 나가지 않게)
    static func localImage(_ src: String, _ base: URL) -> NSImage? {
        guard !src.contains("://"), !src.hasPrefix("data:") else { return nil }
        let path = src.prefix { $0 != "?" && $0 != "#" }.removingPercentEncoding ?? src
        let url = path.hasPrefix("/") ? URL(fileURLWithPath: String(path)) : base.appendingPathComponent(String(path))
        guard (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
        return NSImage(contentsOf: url)
    }

    /// README 등에 섞인 HTML 을 Markdown 으로 바꾼다 (그림·링크·제목만 살리고 나머지 태그는 뺀다). 코드블록 안은 그대로 둔다
    static func plain(_ text: String) -> String {
        func sub(_ s: String, _ pattern: String, _ to: String) -> String {
            s.replacingOccurrences(of: pattern, with: to, options: [.regularExpression, .caseInsensitive])
        }
        func convert(_ part: String) -> String {
            var s = sub(part, "<!--[\\s\\S]*?-->", "")
            // 링크로 감싼 그림(배지)은 글자 링크로
            s = sub(s, #"\[!\[([^\]]*)\]\([^)]*\)\]\(([^)]*)\)"#, "[$1]($2)")
            s = sub(s, #"<img\b(?=[^>]*\balt="([^"]*)")(?=[^>]*\bsrc="([^"]*)")[^>]*>"#, "\n![$1]($2)\n")
            s = sub(s, #"<img\b[^>]*\bsrc="([^"]*)"[^>]*>"#, "\n![]($1)\n")
            s = sub(s, #"<a\b[^>]*\bhref="([^"]*)"[^>]*>\s*!\[([^\]]*)\]\([^)]*\)\s*</a>"#, "[$2]($1) ")
            s = sub(s, #"<a\b[^>]*\bhref="([^"]*)"[^>]*>([^<\n]*)</a>"#, "[$2]($1)")
            for n in 1...6 { s = sub(s, "<h\(n)\\b[^>]*>\\s*([^<\\n]*?)\\s*</h\(n)>", "\n" + String(repeating: "#", count: n) + " $1\n") }
            s = sub(s, #"<br\s*/?>"#, "\n")
            s = sub(s, #"</?(p|div|span|center|sub|sup|table|thead|tbody|tr|td|th|details|summary|picture|source|b|i|em|strong|kbd|a|ul|ol|li|font)\b[^>]*>"#, "")
            return s
        }
        // ``` 로 시작하는 줄을 경계로 코드블록 안팎을 나눈다
        var out: [String] = [], part: [String] = [], fence: String?
        for line in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if let f = fence {
                out.append(line)
                if t.hasPrefix(f), t.allSatisfy({ $0 == "`" }) { fence = nil }
            } else if t.hasPrefix("```") {
                out.append(convert(part.joined(separator: "\n"))); part = []
                fence = String(t.prefix { $0 == "`" })
                out.append(line)
            } else {
                part.append(line)
            }
        }
        out.append(convert(part.joined(separator: "\n")))
        return out.joined(separator: "\n")
    }

    static let codeColor = NSColor(srgbRed: 0.69, green: 0.73, blue: 0.98, alpha: 1)

    static func inline(_ s: String) -> AttributedString {
        var a = (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
        // 바탕 글꼴이 이미 고정폭이라 `코드` 는 터미널처럼 색으로 구분한다
        for run in a.runs where run.inlinePresentationIntent?.contains(.code) == true && run.link == nil {
            a[run.range].foregroundColor = SwiftUI.Color(nsColor: codeColor)
        }
        return a
    }

    static func blocks(_ text: String, images: Bool = false) -> [Block] {
        let lines = text.components(separatedBy: "\n")
        var out: [Block] = []
        var para: [String] = []
        var list: [(level: Int, marker: String, text: String)] = []
        func flush() {
            if !para.isEmpty { out.append(.paragraph(para.joined(separator: "\n"))); para = [] }
            if !list.isEmpty { out.append(.list(list)); list = [] }
        }
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let t = line.trimmingCharacters(in: .whitespaces)
            // 코드 블록
            if t.hasPrefix("```") {
                flush()
                // 닫는 줄은 여는 줄만큼 이상의 ` 로만 되어 있다 (````markdown 안의 ``` 는 내용)
                let ticks = t.prefix(while: { $0 == "`" }).count
                let language = t.dropFirst(ticks).trimmingCharacters(in: .whitespaces).lowercased()
                var code: [String] = []
                i += 1
                while i < lines.count {
                    let c = lines[i].trimmingCharacters(in: .whitespaces)
                    if c.count >= ticks, c.allSatisfy({ $0 == "`" }) { break }
                    code.append(lines[i]); i += 1
                }
                i += 1
                let source = code.joined(separator: "\n")
                if language == "markdown" || language == "md" {
                    // 복사하기 좋게 코드블록에 넣은 Markdown: 해석해서 그린다. 표 하나뿐이면 보통 표와 똑같이
                    let inner = blocks(source)
                    if inner.count == 1, case .table = inner[0] { out.append(inner[0]) } else { out.append(.markdown(source)) }
                } else {
                    out.append(.code(source))
                }
                continue
            }
            // 표: | 로 시작하는 줄 다음이 구분 줄(|---|)
            if t.hasPrefix("|"), i + 1 < lines.count, isSeparator(lines[i + 1]) {
                flush()
                let header = cells(t)
                let first = i
                var rows: [[String]] = []
                i += 2
                while i < lines.count {
                    let r = lines[i].trimmingCharacters(in: .whitespaces)
                    guard r.hasPrefix("|") else { break }
                    rows.append(cells(r)); i += 1
                }
                let source = lines[first..<i].map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
                out.append(.table(header, rows, source))
                continue
            }
            if t.isEmpty { flush(); i += 1; continue }
            if images, t.hasPrefix("!["), t.hasSuffix(")"), let mid = t.range(of: "]("), !t[mid.upperBound...].dropLast().contains(")") {
                flush()
                // 경로 뒤의 "제목" 은 뺀다
                let src = t[mid.upperBound...].dropLast().split(separator: " ").first.map(String.init) ?? ""
                out.append(.image(String(t[t.index(t.startIndex, offsetBy: 2)..<mid.lowerBound]), src))
                i += 1; continue
            }
            if t == "---" || t == "***" || t == "___" { flush(); out.append(.rule); i += 1; continue }
            if let h = heading(t) { flush(); out.append(.heading(h.0, h.1)); i += 1; continue }
            if t.hasPrefix(">") {
                flush()
                var q: [String] = []
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    q.append(String(lines[i].trimmingCharacters(in: .whitespaces).dropFirst()).trimmingCharacters(in: .whitespaces))
                    i += 1
                }
                out.append(.quote(q.joined(separator: "\n")))
                continue
            }
            if let item = listItem(line) {
                if !para.isEmpty { out.append(.paragraph(para.joined(separator: "\n"))); para = [] }
                list.append(item); i += 1; continue
            }
            // 목록 바로 아래 들여쓴 줄은 앞 항목에 붙인다
            if !list.isEmpty, line.hasPrefix("  ") {
                list[list.count - 1].text += "\n" + t; i += 1; continue
            }
            if !list.isEmpty { out.append(.list(list)); list = [] }
            para.append(line)
            i += 1
        }
        flush()
        return out
    }

    private static func heading(_ t: String) -> (Int, String)? {
        let n = t.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(n), t.dropFirst(n).first == " " else { return nil }
        return (n, String(t.dropFirst(n + 1)))
    }

    private static func listItem(_ line: String) -> (level: Int, marker: String, text: String)? {
        let indent = line.prefix(while: { $0 == " " }).count
        let t = line.dropFirst(indent)
        for m in ["- ", "* ", "+ "] where t.hasPrefix(m) {
            return (indent / 2, "•", String(t.dropFirst(2)))
        }
        let digits = t.prefix(while: { $0.isNumber })
        if !digits.isEmpty, digits.count <= 3, t.dropFirst(digits.count).hasPrefix(". ") {
            return (indent / 2, digits + ".", String(t.dropFirst(digits.count + 2)))
        }
        return nil
    }

    private static func isSeparator(_ line: String) -> Bool {
        let c = cells(line.trimmingCharacters(in: .whitespaces))
        return !c.isEmpty && c.allSatisfy { cell in
            let s = cell.trimmingCharacters(in: .whitespaces)
            return !s.isEmpty && s.allSatisfy { $0 == "-" || $0 == ":" } && s.contains("-")
        }
    }

    /// | a | b | → ["a", "b"] (\| 는 칸 나눔이 아님)
    private static func cells(_ t: String) -> [String] {
        var s = t
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") && !s.hasSuffix("\\|") { s.removeLast() }
        var out: [String] = []
        var cur = ""
        var prev: Character = " "
        for ch in s {
            if ch == "|" && prev != "\\" { out.append(cur); cur = "" } else { cur.append(ch) }
            prev = ch
        }
        out.append(cur)
        return out.map { $0.replacingOccurrences(of: "\\|", with: "|").trimmingCharacters(in: .whitespaces) }
    }
}

/// 글 한 덩이. 링크가 있으면 NSTextView 로 그려 링크 위에서 손가락 커서가 나오게 한다
/// (SwiftUI Text 는 링크 위 커서를 바꿀 수 없다). 링크가 없으면 그냥 Text
struct InlineText: View {
    let text: AttributedString
    init(_ text: AttributedString) { self.text = text }

    var body: some View {
        if text.runs.contains(where: { $0.link != nil }) {
            LinkTextView(text: text)
                // NSTextView 는 글자 기준선을 알려 주지 않아 앞의 점·목록 기호가 어긋난다
                .alignmentGuide(.firstTextBaseline) { _ in LinkTextView.baseline }
        } else {
            Text(text)
        }
    }
}

/// 지난 대화 화면(고정폭 13pt·터미널 글자색) 기준으로 그린다
private struct LinkTextView: NSViewRepresentable {
    let text: AttributedString
    static let baseline = NSLayoutManager().defaultBaselineOffset(for: .monospacedSystemFont(ofSize: 13, weight: .regular))

    func makeNSView(context: Context) -> NSTextView {
        let v = NSTextView()
        v.isEditable = false
        v.isSelectable = true
        v.drawsBackground = false
        v.textContainerInset = .zero
        v.textContainer?.lineFragmentPadding = 0
        v.textContainer?.widthTracksTextView = true
        v.isVerticallyResizable = false
        v.linkTextAttributes = [
            .foregroundColor: NSColor.linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand,
        ]
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return v
    }

    func updateNSView(_ v: NSTextView, context: Context) {
        v.textStorage?.setAttributedString(Self.convert(text))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView v: NSTextView, context: Context) -> CGSize? {
        guard let container = v.textContainer, let layout = v.layoutManager else { return nil }
        let width = proposal.width ?? 100_000
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container)
        return CGSize(width: min(width, ceil(used.width) + 1), height: ceil(used.height))
    }

    /// 굵게·기울임·코드·링크만 옮긴다
    static func convert(_ s: AttributedString) -> NSAttributedString {
        let base = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let out = NSMutableAttributedString()
        for run in s.runs {
            var font = base
            let intent = run.inlinePresentationIntent ?? []
            if intent.contains(.stronglyEmphasized) {
                font = NSFont.monospacedSystemFont(ofSize: 13, weight: .bold)
            }
            if intent.contains(.emphasized) {
                font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
            }
            var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: intent.contains(.code) ? Markdown.codeColor : Theme.foreground]
            if let link = run.link { attrs[.link] = link }
            out.append(NSAttributedString(string: String(s[run.range].characters), attributes: attrs))
        }
        return out
    }
}
