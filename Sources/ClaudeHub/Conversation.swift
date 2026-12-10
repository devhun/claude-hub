import Foundation

/// 도구 실행 결과. 터미널의 "⎿" 아래 줄처럼 보여 준다
struct ToolOutput {
    enum Line {
        case text(String)
        /// diff 줄 (줄 번호, 내용)
        case added(Int, String)
        case removed(Int, String)
        case context(Int, String)
    }
    /// 첫 줄 요약 (예: Read 84 lines). 없으면 lines 만
    var summary: String?
    var lines: [Line] = []
    /// 줄여서 안 보인 줄 수
    var hidden = 0
    var error = false
}

/// 지난 대화 기록 파일에서 읽은 대화 한 줄
struct ConversationItem: Identifiable {
    enum Kind { case user, assistant, tool, command, summary }
    let id: Int
    let kind: Kind
    /// tool 이면 터미널 머리줄 (예: Bash(git status))
    let text: String
    var output: ToolOutput? = nil
}

/// 대화 기록(jsonl)에서 사람이 읽을 대화를 뽑아 Claude Code 터미널 화면처럼 꾸민다.
/// 요청·답변·도구 사용과 그 결과를 남기고, 생각·시스템 메시지·하위 에이전트 대화는 뺀다
enum Conversation {
    /// 끝에서 이만큼만 읽는다 (기록 파일은 수백 MB 까지 커진다)
    static let tailBytes = 4 * 1024 * 1024
    static let maxItems = 500
    /// 명령 출력은 앞 몇 줄만, diff 는 조금 더
    static let outputLines = 4
    static let diffLines = 40

    struct Result {
        let items: [ConversationItem]
        /// 파일이 커서 앞부분을 읽지 않았거나 항목이 많아 잘랐는지
        let truncated: Bool
    }

    static func load(_ url: URL) -> Result {
        guard let h = try? FileHandle(forReadingFrom: url) else { return Result(items: [], truncated: false) }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        var truncated = false
        if size > UInt64(tailBytes) {
            try? h.seek(toOffset: size - UInt64(tailBytes))
            truncated = true
        } else {
            try? h.seek(toOffset: 0)
        }
        let data = h.readDataToEndOfFile()
        var lines = data.split(separator: UInt8(ascii: "\n"))
        // 중간부터 읽었으면 첫 줄은 잘린 줄이다
        if truncated, !lines.isEmpty { lines.removeFirst() }

        var items: [ConversationItem] = []
        // tool_use id → (items 위치, 도구 이름, 입력)
        var tools: [String: (index: Int, name: String, input: [String: Any])] = [:]
        for line in lines {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let type = o["type"] as? String, type == "user" || type == "assistant",
                  o["isSidechain"] as? Bool != true, o["isMeta"] as? Bool != true,
                  let message = o["message"] as? [String: Any]
            else { continue }
            let cwd = o["cwd"] as? String ?? ""
            // 컨텍스트가 넘쳐 대화를 압축할 때 Claude Code 가 user 메시지로 넣는 이전 대화 요약 (사람이 쓴 글이 아님)
            if o["isCompactSummary"] as? Bool == true {
                let text = (message["content"] as? String)
                    ?? (message["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined(separator: "\n")
                    ?? ""
                items.append(ConversationItem(id: items.count, kind: .summary, text: text))
                continue
            }
            if type == "user" {
                if let s = message["content"] as? String {
                    if let u = userText(s) { items.append(ConversationItem(id: items.count, kind: u.0, text: u.1)) }
                    continue
                }
                for b in message["content"] as? [[String: Any]] ?? [] {
                    switch b["type"] as? String {
                    case "text":
                        if let t = b["text"] as? String, let u = userText(t) {
                            items.append(ConversationItem(id: items.count, kind: u.0, text: u.1))
                        }
                    case "tool_result":
                        // 앞에서 나온 도구 사용 줄 아래에 결과를 붙인다
                        guard let id = b["tool_use_id"] as? String, let t = tools[id] else { continue }
                        items[t.index].output = output(name: t.name, input: t.input, cwd: cwd,
                                                       result: o["toolUseResult"], block: b)
                    default:
                        continue
                    }
                }
                continue
            }
            if let s = message["content"] as? String {
                if !s.isEmpty { items.append(ConversationItem(id: items.count, kind: .assistant, text: s)) }
                continue
            }
            for b in message["content"] as? [[String: Any]] ?? [] {
                switch b["type"] as? String {
                case "text":
                    if let t = (b["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                        items.append(ConversationItem(id: items.count, kind: .assistant, text: t))
                    }
                case "tool_use":
                    let name = b["name"] as? String ?? "Tool"
                    let input = b["input"] as? [String: Any] ?? [:]
                    if let id = b["id"] as? String { tools[id] = (items.count, name, input) }
                    items.append(ConversationItem(id: items.count, kind: .tool, text: header(name, input, cwd: cwd)))
                default:
                    continue  // thinking 등
                }
            }
        }
        if items.count > maxItems {
            // id 는 위치라서 잘라 낸 뒤 다시 매긴다
            items = items.suffix(maxItems).enumerated().map { i, it in
                var n = ConversationItem(id: i, kind: it.kind, text: it.text)
                n.output = it.output
                return n
            }
            truncated = true
        }
        return Result(items: items, truncated: truncated)
    }

    /// 사용자 메시지. 슬래시 명령은 짧게, 명령 출력·시스템 안내는 뺀다
    private static func userText(_ raw: String) -> (ConversationItem.Kind, String)? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.hasPrefix("<command-name>") || s.contains("<command-name>") {
            let name = between(s, "<command-name>", "</command-name>") ?? ""
            let args = between(s, "<command-args>", "</command-args>") ?? ""
            let cmd = (name + (args.isEmpty ? "" : " " + args)).trimmingCharacters(in: .whitespaces)
            return cmd.isEmpty ? nil : (.command, cmd)
        }
        for skip in ["<local-command-stdout>", "<local-command-stderr>", "<local-command-caveat>",
                     "<system-reminder>", "<bash-stdout>", "<bash-stderr>", "Caveat:", "[Request interrupted"] {
            if s.hasPrefix(skip) { return nil }
        }
        if let cmd = between(s, "<bash-input>", "</bash-input>") { return (.command, "! " + cmd) }
        return (.user, s)
    }

    // MARK: 도구 머리줄

    /// 터미널과 같은 모양: Bash(git status), Update(src/a.ts), Search(pattern: "x")
    static func header(_ name: String, _ input: [String: Any], cwd: String) -> String {
        func path(_ key: String = "file_path") -> String { relative(input[key] as? String ?? "", cwd: cwd) }
        func str(_ key: String) -> String? { (input[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        let title: String
        let arg: String
        switch name {
        case "Bash": title = "Bash"; arg = str("command") ?? ""
        case "Read": title = "Read"; arg = path()
        case "Edit", "MultiEdit": title = "Update"; arg = path()
        case "Write": title = "Write"; arg = path()
        case "NotebookEdit": title = "Edit Notebook"; arg = path("notebook_path")
        case "Grep", "Glob":
            title = "Search"
            var parts = ["pattern: \"\(str("pattern") ?? "")\""]
            if let p = str("path") { parts.append("path: \"\(relative(p, cwd: cwd))\"") }
            if let g = str("glob") { parts.append("glob: \"\(g)\"") }
            arg = parts.joined(separator: ", ")
        case "WebFetch": title = "Fetch"; arg = str("url") ?? ""
        case "WebSearch": title = "Web Search"; arg = "\"\(str("query") ?? "")\""
        case "Task", "Agent": title = str("subagent_type").map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? "Agent"
            arg = str("description") ?? ""
        case "TodoWrite": title = "Update Todos"; arg = ""
        case "Skill": title = "Skill"; arg = str("skill") ?? ""
        default:
            if name.hasPrefix("mcp__") {
                // mcp__server__tool → server - tool (MCP)
                let p = name.dropFirst(5).components(separatedBy: "__")
                title = p.count >= 2 ? "\(p[0]) - \(p.dropFirst().joined(separator: "__")) (MCP)" : name
            } else {
                title = name
            }
            arg = ["command", "file_path", "path", "pattern", "url", "query", "description", "prompt"]
                .lazy.compactMap { str($0) }.first ?? ""
        }
        var a = arg.replacingOccurrences(of: "\n", with: " ")
        if a.count > 200 { a = String(a.prefix(200)) + "…" }
        return a.isEmpty ? title : "\(title)(\(a))"
    }

    private static func relative(_ p: String, cwd: String) -> String {
        guard !cwd.isEmpty, p.hasPrefix(cwd + "/") else { return p }
        return String(p.dropFirst(cwd.count + 1))
    }

    // MARK: 도구 결과

    private static func output(name: String, input: [String: Any], cwd: String,
                               result: Any?, block: [String: Any]) -> ToolOutput {
        let r = result as? [String: Any] ?? [:]
        let text = resultText(block["content"])
        if block["is_error"] as? Bool == true {
            var o = clipped(text.replacingOccurrences(of: "<tool_use_error>", with: "")
                .replacingOccurrences(of: "</tool_use_error>", with: ""), limit: outputLines)
            o.error = true
            return o
        }
        switch name {
        case "Bash":
            if r["backgroundTaskId"] != nil, (r["stdout"] as? String ?? "").isEmpty {
                return ToolOutput(summary: "Running in the background")
            }
            if r["interrupted"] as? Bool == true { return ToolOutput(summary: "Interrupted", error: true) }
            let out = [r["stdout"] as? String, r["stderr"] as? String]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }.joined(separator: "\n")
            let body = r.isEmpty ? text : out
            return body.isEmpty ? ToolOutput(summary: "(No content)") : clipped(body, limit: outputLines)
        case "Read":
            if let f = r["file"] as? [String: Any] {
                if let n = f["numLines"] as? Int { return ToolOutput(summary: "Read \(n) line\(n == 1 ? "" : "s")") }
                if r["type"] as? String == "image" { return ToolOutput(summary: "Read image") }
            }
            return ToolOutput(summary: "Read file")
        case "Edit", "MultiEdit", "Write", "NotebookEdit":
            let hunks = r["structuredPatch"] as? [[String: Any]] ?? []
            let file = relative(r["filePath"] as? String ?? input["file_path"] as? String ?? "", cwd: cwd)
            if r["type"] as? String == "create" || (name == "Write" && hunks.isEmpty) {
                let content = r["content"] as? String ?? input["content"] as? String ?? ""
                let n = content.isEmpty ? 0 : content.components(separatedBy: "\n").count
                var o = clipped(content, limit: 10)
                o.summary = "Wrote \(n) line\(n == 1 ? "" : "s") to \(file)"
                return o
            }
            return diff(hunks, file: file)
        case "Grep", "Glob":
            if let n = r["numLines"] as? Int, r["mode"] as? String == "content" {
                return ToolOutput(summary: "Found \(n) line\(n == 1 ? "" : "s")")
            }
            if let n = r["numFiles"] as? Int { return ToolOutput(summary: "Found \(n) file\(n == 1 ? "" : "s")") }
            return clipped(text, limit: 3)
        case "WebFetch":
            if let b = r["bytes"] as? Int {
                let code = r["code"] as? Int ?? 0
                return ToolOutput(summary: "Received \(ByteCountFormatter.string(fromByteCount: Int64(b), countStyle: .file)) (\(code) \(r["codeText"] as? String ?? ""))")
            }
            return clipped(text, limit: 3)
        case "WebSearch":
            let n = r["searchCount"] as? Int ?? 1
            return ToolOutput(summary: "Did \(n) search\(n == 1 ? "" : "es")")
        case "Task", "Agent":
            if r["status"] as? String == "async_launched" { return ToolOutput(summary: "Running in the background") }
            return ToolOutput(summary: "Done")
        case "TodoWrite":
            let todos = r["newTodos"] as? [[String: Any]] ?? input["todos"] as? [[String: Any]] ?? []
            return ToolOutput(lines: todos.map { t in
                let done = t["status"] as? String == "completed"
                return .text((done ? "☒ " : "☐ ") + (t["content"] as? String ?? ""))
            })
        default:
            return text.isEmpty ? ToolOutput(summary: "Done") : clipped(text, limit: 3)
        }
    }

    /// 수정 결과: Updated a.ts with 3 additions and 1 removal + 줄 번호 붙은 diff
    private static func diff(_ hunks: [[String: Any]], file: String) -> ToolOutput {
        var lines: [ToolOutput.Line] = []
        var added = 0, removed = 0
        for (i, h) in hunks.enumerated() {
            if i > 0 { lines.append(.text("...")) }
            var old = h["oldStart"] as? Int ?? 1
            var new = h["newStart"] as? Int ?? 1
            for l in h["lines"] as? [String] ?? [] {
                let body = String(l.dropFirst())
                switch l.first {
                case "+": lines.append(.added(new, body)); new += 1; added += 1
                case "-": lines.append(.removed(old, body)); old += 1; removed += 1
                default: lines.append(.context(new, body)); old += 1; new += 1
                }
            }
        }
        func count(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }
        var parts: [String] = []
        if added > 0 { parts.append(count(added, "addition")) }
        if removed > 0 { parts.append(count(removed, "removal")) }
        let summary = parts.isEmpty ? "Updated \(file)" : "Updated \(file) with " + parts.joined(separator: " and ")
        let hidden = max(0, lines.count - diffLines)
        return ToolOutput(summary: summary, lines: Array(lines.prefix(diffLines)), hidden: hidden)
    }

    private static func clipped(_ s: String, limit: Int) -> ToolOutput {
        let all = s.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
        guard !(all.count == 1 && all[0].isEmpty) else { return ToolOutput() }
        return ToolOutput(lines: all.prefix(limit).map { .text($0.count > 300 ? String($0.prefix(300)) + "…" : $0) },
                          hidden: max(0, all.count - limit))
    }

    private static func resultText(_ content: Any?) -> String {
        if let s = content as? String { return s }
        return (content as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
    }

    private static func between(_ s: String, _ a: String, _ b: String) -> String? {
        guard let r1 = s.range(of: a), let r2 = s.range(of: b, range: r1.upperBound..<s.endIndex) else { return nil }
        return String(s[r1.upperBound..<r2.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
