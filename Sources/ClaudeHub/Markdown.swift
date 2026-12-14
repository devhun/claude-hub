import SwiftUI

/// 대화 내용의 Markdown 을 블록(제목·문단·목록·표·코드·인용·구분선)으로 나눠 그린다.
/// 글자 꾸밈(굵게·기울임·`코드`·링크)은 SwiftUI 기본 해석을 쓴다
struct MarkdownText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(Markdown.blocks(text).enumerated()), id: \.offset) { _, block in
                view(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func view(_ block: Markdown.Block) -> some View {
        switch block {
        case .heading(let level, let s):
            // 바깥 글꼴(터미널 흉내면 고정폭)을 그대로 두고 굵게만
            Text(Markdown.inline(s))
                .bold()
                .underline(level == 1)
                .padding(.top, 4)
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
        case .table(let header, let rows, let source):
            VStack(alignment: .leading, spacing: 4) {
                ScrollView(.horizontal) {
                    Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                        GridRow {
                            ForEach(header.indices, id: \.self) { i in cell(header[i], bold: true) }
                        }
                        .background(SwiftUI.Color.primary.opacity(0.08))
                        ForEach(rows.indices, id: \.self) { r in
                            Divider().gridCellUnsizedAxes(.horizontal)
                            GridRow {
                                ForEach(header.indices, id: \.self) { i in
                                    cell(i < rows[r].count ? rows[r][i] : "", bold: false)
                                }
                            }
                        }
                    }
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(SwiftUI.Color.primary.opacity(0.15)))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                CopyTableButton(source: source)
            }
        case .quote(let s):
            InlineText(Markdown.inline(s))
                .foregroundStyle(.secondary)
                .padding(.leading, 10)
                .overlay(alignment: .leading) { Rectangle().fill(.tertiary).frame(width: 3) }
        case .rule:
            Divider()
        }
    }

    private func cell(_ s: String, bold: Bool) -> some View {
        InlineText(Markdown.inline(s))
            .fontWeight(bold ? .semibold : .regular)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .frame(maxWidth: 420, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// 표를 Markdown 원문으로 복사
private struct CopyTableButton: View {
    let source: String
    @State private var done = false

    var body: some View {
        Button {
            copy(source)
            done = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { done = false }
        } label: {
            Label(done ? "복사했어요" : "표 복사", systemImage: done ? "checkmark" : "doc.on.doc")
                .font(.caption).foregroundStyle(.secondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hint("Markdown 원문으로 복사해요")
    }
}

enum Markdown {
    enum Block {
        case heading(Int, String)
        case paragraph(String)
        case list([(level: Int, marker: String, text: String)])
        case code(String)
        /// 머리 칸, 줄, Markdown 원문
        case table([String], [[String]], String)
        case quote(String)
        case rule
    }

    static func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
    }

    static func blocks(_ text: String) -> [Block] {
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
                var code: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    code.append(lines[i]); i += 1
                }
                out.append(.code(code.joined(separator: "\n")))
                i += 1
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
        } else {
            Text(text)
        }
    }
}

/// 지난 대화 화면(고정폭 13pt·터미널 글자색) 기준으로 그린다
private struct LinkTextView: NSViewRepresentable {
    let text: AttributedString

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
        let width = proposal.width ?? 600
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container)
        return CGSize(width: width, height: ceil(used.height))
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
            var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Theme.foreground]
            if let link = run.link { attrs[.link] = link }
            out.append(NSAttributedString(string: String(s[run.range].characters), attributes: attrs))
        }
        return out
    }
}
