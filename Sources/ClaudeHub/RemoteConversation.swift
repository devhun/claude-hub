import Foundation

/// 원격 접속(실험실) 웹 화면에 보낼 지난 세션 목록과 대화 내용.
/// 앱과 같은 해석(Conversation·Markdown·HistoryTree)을 써서 웹에서도 같은 모양이 나오게 한다
enum RemoteConversation {
    /// 한 번에 보내는 대화 줄 수 (긴 대화는 뒤쪽만)
    static let itemLimit = 600

    // MARK: 목록

    /// 최근 세션: 최근 것부터. 전체 세션: 앱과 같은 폴더 트리 (경로순 / 최근순)
    static func list(_ sessions: [PastSession], all: Bool, recent: Bool, artifacts: [String: Int] = [:]) -> [[String: Any]] {
        func with(_ p: PastSession, _ o: [String: Any]) -> [String: Any] {
            guard let n = artifacts[p.file.path] else { return o }
            return o.merging(["art": n]) { a, _ in a }
        }
        guard all else { return sessions.map { with($0, session($0, depth: 0, path: true)) } }
        return HistoryTree.rows(sessions, recent: recent, collapsed: []).map { r in
            switch r.kind {
            case .folder(let n):
                return ["f": 1, "d": r.depth, "name": n.name, "path": n.path, "n": n.count, "own": !n.sessions.isEmpty]
            case .session(let p):
                return with(p, session(p, depth: r.depth, path: false))
            }
        }
    }

    static func session(_ p: PastSession, depth: Int = 0, path: Bool = true) -> [String: Any] {
        var o: [String: Any] = ["d": depth, "id": p.sessionId, "name": p.displayName, "at": Int(p.modified.timeIntervalSince1970)]
        if path { o["cwd"] = shortPath(p.cwd) }
        return o
    }

    // MARK: 대화

    static func conversation(_ p: PastSession) -> [String: Any] {
        let r = Conversation.load(p.file)
        return items(r.items).merging(["t": "conv", "id": p.sessionId, "name": p.displayName, "cwd": shortPath(p.cwd),
                                       "at": Int(p.modified.timeIntervalSince1970),
                                       "arts": artifacts(Artifacts.find(in: p.file))]) { a, _ in a }
    }

    /// 세션이 올린 아티팩트 (웹에서 열 수 있는 주소만)
    static func artifacts(_ list: [Artifacts.Item]) -> [[String: Any]] {
        list.filter { ["http", "https"].contains($0.url.scheme?.lowercased() ?? "") }.map { a in
            ["title": a.title, "url": a.url.absoluteString, "at": a.updated.map { Int($0.timeIntervalSince1970) } ?? 0]
        }
    }

    /// 대화 줄 (긴 대화는 뒤쪽 itemLimit 개)
    static func items(_ all: [ConversationItem]) -> [String: Any] {
        let shown = all.suffix(itemLimit)
        return ["omitted": all.count - shown.count, "items": shown.map(item)]
    }

    private static func item(_ i: ConversationItem) -> [String: Any] {
        switch i.kind {
        case .user, .command: return ["k": "u", "s": i.text]
        case .assistant: return ["k": "a", "b": blocks(i.text), "src": i.text]
        case .summary: return ["k": "s", "b": blocks(i.text)]
        case .tool:
            var o: [String: Any] = ["k": "t", "s": i.text]
            if let out = i.output {
                o["o"] = ["sum": out.summary ?? "", "err": out.error, "hidden": out.hidden,
                          "lines": out.lines.map(line)] as [String: Any]
            }
            return o
        }
    }

    private static func line(_ l: ToolOutput.Line) -> [Any] {
        switch l {
        case .text(let s): return ["x", s]
        case .added(let n, let s): return ["+", n, s]
        case .removed(let n, let s): return ["-", n, s]
        case .context(let n, let s): return [" ", n, s]
        case .link(let title, let url): return ["l", title, url.absoluteString]
        }
    }

    /// Markdown 블록 → ["h", 단계, 글] / ["p", 글] / ["l", [[단계, 표식, 글]]] / ["c", 코드]
    /// / ["m", 블록들, 원문] / ["t", 머리 칸들, 줄들, 원문] / ["q", 글] / ["r"]. 글은 runs 꼴
    static func blocks(_ text: String) -> [[Any]] {
        Markdown.blocks(text).map { b -> [Any] in
            switch b {
            case .heading(let n, let s): return ["h", n, runs(s)]
            case .paragraph(let s): return ["p", runs(s)]
            case .list(let items): return ["l", items.map { [$0.level, $0.marker, runs($0.text)] as [Any] }]
            case .code(let s): return ["c", s]
            case .markdown(let s): return ["m", blocks(s), s]
            case .table(let head, let rows, let src): return ["t", head.map(runs), rows.map { $0.map(runs) }, src]
            case .quote(let s): return ["q", runs(s)]
            case .image(let alt, _): return ["p", runs(alt)]
            case .rule: return ["r"]
            }
        }
    }

    /// 한 줄 글 → [[글, 꾸밈(1 굵게·2 기울임·4 코드·8 취소선), 링크]]
    static func runs(_ s: String) -> [[Any]] {
        let a = (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
        return a.runs.map { run -> [Any] in
            let text = String(a[run.range].characters)
            var f = 0
            if let p = run.inlinePresentationIntent {
                if p.contains(.stronglyEmphasized) { f |= 1 }
                if p.contains(.emphasized) { f |= 2 }
                if p.contains(.code) { f |= 4 }
                if p.contains(.strikethrough) { f |= 8 }
            }
            // 웹에서 열 수 있는 링크만 남긴다
            let link = run.link.flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0.absoluteString : nil } ?? ""
            return [text, f, link]
        }
    }
}
