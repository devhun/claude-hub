import Foundation

/// 도구 실행 결과. 터미널의 "⎿" 아래 줄처럼 보여 준다
struct ToolOutput {
    enum Line {
        case text(String)
        /// diff 줄 (줄 번호, 내용)
        case added(Int, String)
        case removed(Int, String)
        case context(Int, String)
        /// 누르면 여는 링크 (아티팩트)
        case link(String, URL)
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
    /// 명령 출력은 앞 몇 줄만, diff 는 조금 더
    static let outputLines = 4
    static let diffLines = 40

    struct Result: @unchecked Sendable {
        let items: [ConversationItem]
    }

    static func load(_ url: URL) -> Result { Reader(url).read() }

    /// 기록 파일을 처음부터 끝까지 읽고, 다시 부르면 그 뒤로 늘어난 줄만 이어 읽는다.
    /// 한 번에 한 곳에서만 부른다 (앞의 read 가 끝난 뒤 다음 read)
    final class Reader: @unchecked Sendable {
        private let url: URL
        /// 여기까지 읽었다 (늘 줄 처음)
        private var offset = 0
        private var items: [ConversationItem] = []
        /// tool_use id → (items 위치, 도구 이름, 입력)
        private var tools: [String: (index: Int, name: String, input: [String: Any])] = [:]

        init(_ url: URL) { self.url = url }

        func read() -> Result {
            guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return Result(items: items) }
            // 파일이 줄었으면 새로 쓴 것이라 처음부터 다시
            if data.count < offset { offset = 0; items = []; tools = [:] }
            let newline = UInt8(ascii: "\n")
            data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                guard let base = raw.baseAddress else { return }
                while offset < raw.count {
                    // 줄바꿈이 아직 없는 끝줄은 쓰는 중일 수 있으니 다음에 읽는다
                    guard let nl = memchr(base + offset, Int32(newline), raw.count - offset) else { break }
                    let end = base.distance(to: UnsafeRawPointer(nl))
                    let line = UnsafeRawBufferPointer(rebasing: raw[offset..<end])
                    offset = end + 1
                    // 대화가 아닌 줄(요청 원문 등)이 파일의 대부분이라 JSON 으로 풀기 전에 거른다
                    guard Self.contains(line, "\"type\":\"user\"") || Self.contains(line, "\"type\":\"assistant\"")
                            || Self.contains(line, "\"type\": \"user\"") || Self.contains(line, "\"type\": \"assistant\"")
                    else { continue }
                    autoreleasepool { add(Data(line)) }
                }
            }
            return Result(items: items)
        }

        private static func contains(_ line: UnsafeRawBufferPointer, _ s: String) -> Bool {
            guard let base = line.baseAddress else { return false }
            return s.withCString { memmem(base, line.count, $0, strlen($0)) != nil }
        }

        private func append(_ kind: ConversationItem.Kind, _ text: String) {
            items.append(ConversationItem(id: items.count, kind: kind, text: text))
        }

        private func add(_ line: Data) {
            guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let type = o["type"] as? String, type == "user" || type == "assistant",
                  o["isSidechain"] as? Bool != true, o["isMeta"] as? Bool != true,
                  let message = o["message"] as? [String: Any]
            else { return }
            let cwd = o["cwd"] as? String ?? ""
            let blocks = message["content"] as? [[String: Any]] ?? []
            // 컨텍스트가 넘쳐 대화를 압축할 때 Claude Code 가 user 메시지로 넣는 이전 대화 요약 (사람이 쓴 글이 아님)
            if o["isCompactSummary"] as? Bool == true {
                append(.summary, (message["content"] as? String)
                    ?? blocks.compactMap { $0["text"] as? String }.joined(separator: "\n"))
                return
            }
            if type == "user" {
                if let s = message["content"] as? String {
                    if let u = userText(s) { append(u.0, u.1) }
                    return
                }
                for b in blocks {
                    switch b["type"] as? String {
                    case "text":
                        if let t = b["text"] as? String, let u = userText(t) { append(u.0, u.1) }
                    case "tool_result":
                        // 앞에서 나온 도구 사용 줄 아래에 결과를 붙인다
                        guard let id = b["tool_use_id"] as? String, let t = tools.removeValue(forKey: id) else { continue }
                        items[t.index].output = output(name: t.name, input: t.input, cwd: cwd,
                                                       result: o["toolUseResult"], block: b)
                    default:
                        continue
                    }
                }
                return
            }
            if let s = message["content"] as? String {
                if !s.isEmpty { append(.assistant, s) }
                return
            }
            for b in blocks {
                switch b["type"] as? String {
                case "text":
                    if let t = (b["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
                        append(.assistant, t)
                    }
                case "tool_use":
                    let name = b["name"] as? String ?? "Tool"
                    let input = b["input"] as? [String: Any] ?? [:]
                    if let id = b["id"] as? String { tools[id] = (items.count, name, input) }
                    append(.tool, header(name, input, cwd: cwd))
                default:
                    continue  // thinking 등
                }
            }
        }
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
        case _ where Artifacts.isPublish(name, input):
            // 아티팩트 올리기: 새로 만들면 제목, 고쳐 올리면 slug 만 있다
            title = name.hasSuffix("__edit_version") ? "Edit Artifact" : "Publish Artifact"
            arg = str("title") ?? str("description") ?? str("slug") ?? ""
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
        if Artifacts.isPublish(name, input), let a = Artifacts.parse(name: name, input: input, result: result, content: block["content"]) {
            return ToolOutput(lines: [.link(a.title ?? a.fallback ?? a.url.absoluteString, a.url)])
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
