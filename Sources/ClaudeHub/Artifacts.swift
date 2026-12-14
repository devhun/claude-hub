import Foundation

/// 세션이 올린 아티팩트 링크를 기록 파일에서 찾는다.
/// - mcp__claude-artifacts__publish_files / publish_version / edit_version: 결과의 한 블록이 JSON (url·title), 뒤에 안내문 블록이 붙기도 한다
/// - 내장 Artifact 도구: 결과가 "Published <파일> at <URL>" 문장, 페이지 제목은 toolUseResult 의 title
enum Artifacts {
    struct Item: Identifiable, Equatable {
        var id: String { url.absoluteString }
        let url: URL
        var title: String
        /// 마지막으로 올린 시각
        var updated: Date?
    }

    /// 아티팩트를 올리는 도구 호출인지. 내장 Artifact 도구는 목록·읽기·quickstart 도 하므로 action 을 본다 (없으면 올리기)
    static func isPublish(_ name: String, _ input: [String: Any]) -> Bool {
        if name == "Artifact" { return (input["action"] as? String ?? "publish") == "publish" }
        guard name.hasPrefix("mcp__"), name.contains("artifact") else { return false }
        return name.hasSuffix("__publish_files") || name.hasSuffix("__publish_version") || name.hasSuffix("__edit_version")
    }

    /// 도구 결과에서 링크와 제목을 꺼낸다 (Conversation 에서도 쓴다).
    /// title 은 페이지 제목, 기록에 없으면 nil 이고 fallback(설명·파일 이름)을 대신 쓴다
    static func parse(name: String, input: [String: Any], result: Any?, content: Any?)
        -> (url: URL, title: String?, fallback: String?)? {
        if name == "Artifact" {
            let text = texts(content).joined(separator: "\n")
            guard let r = text.range(of: #"https://claude\.ai/[A-Za-z0-9/_-]*artifact/[A-Za-z0-9_-]+"#, options: .regularExpression),
                  let url = URL(string: String(text[r]))
            else { return nil }
            let desc = (input["description"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let file = (input["file_path"] as? String).map { ($0 as NSString).lastPathComponent }
            let title = (result as? [String: Any])?["title"] as? String
            return (url, title?.isEmpty == true ? nil : title, desc ?? file)
        }
        let found = texts(content).lazy.compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            .first { $0["url"] is String }
        guard let o = found, let s = o["url"] as? String, let url = URL(string: s) else { return nil }
        let title = (o["title"] as? String) ?? (input["title"] as? String)
        return (url, title?.isEmpty == true ? nil : title, nil)
    }

    static func find(in file: URL) -> [Item] { Scanner(file).read() }

    /// 파일 전체에서 찾고, 다시 부르면 그 뒤로 늘어난 줄만 이어 찾는다.
    /// 기록은 수백 MB 까지 커지므로 "rtifact" 가 든 줄만 JSON 으로 푼다.
    /// 한 번에 한 곳에서만 부른다 (앞의 read 가 끝난 뒤 다음 read)
    final class Scanner: @unchecked Sendable {
        private let file: URL
        /// 여기까지 읽었다 (늘 줄 처음)
        private var offset = 0
        private var tools: [String: (name: String, input: [String: Any])] = [:]
        private var items: [Item] = []
        private let iso = ISO8601DateFormatter()

        init(_ file: URL) {
            self.file = file
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        }

        /// 최근에 올린 것부터
        func read() -> [Item] {
            if let data = try? Data(contentsOf: file, options: .alwaysMapped) { scan(data) }
            return items.sorted { ($0.updated ?? .distantPast) > ($1.updated ?? .distantPast) }
        }

        private func scan(_ data: Data) {
            // 파일이 줄었으면 새로 쓴 것이라 처음부터 다시
            if data.count < offset { offset = 0; tools = [:]; items = [] }
            let needle = Array("rtifact".utf8)
            let newline = UInt8(ascii: "\n")
            data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                guard let base = raw.baseAddress else { return }
                // 줄바꿈이 아직 없는 끝줄은 쓰는 중일 수 있으니 다음에 읽는다
                var count = raw.count
                while count > offset, raw[count - 1] != newline { count -= 1 }
                while offset < count {
                    guard let hit = memmem(base + offset, count - offset, needle, needle.count) else { offset = count; break }
                    let at = base.distance(to: UnsafeRawPointer(hit))
                    var start = at
                    while start > offset, raw[start - 1] != newline { start -= 1 }
                    let end = memchr(base + at, Int32(newline), count - at).map { base.distance(to: UnsafeRawPointer($0)) } ?? count
                    offset = min(end + 1, count)
                    autoreleasepool { add(Data(bytes: base + start, count: end - start)) }
                }
            }
        }

        private func add(_ line: Data) {
            guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  o["isSidechain"] as? Bool != true,
                  let message = o["message"] as? [String: Any],
                  let blocks = message["content"] as? [[String: Any]]
            else { return }
            let date = (o["timestamp"] as? String).flatMap { iso.date(from: $0) }
            for b in blocks {
                switch b["type"] as? String {
                case "tool_use":
                    let input = b["input"] as? [String: Any] ?? [:]
                    guard let name = b["name"] as? String, isPublish(name, input), let id = b["id"] as? String else { continue }
                    tools[id] = (name, input)
                case "tool_result":
                    guard let id = b["tool_use_id"] as? String, let t = tools.removeValue(forKey: id),
                          b["is_error"] as? Bool != true,
                          let found = parse(name: t.name, input: t.input, result: o["toolUseResult"], content: b["content"])
                    else { continue }
                    // 같은 아티팩트를 고쳐 올리면 하나로 합치고 최신 시각·제목을 남긴다
                    if let i = items.firstIndex(where: { $0.url == found.url }) {
                        if let title = found.title { items[i].title = title }
                        items[i].updated = date ?? items[i].updated
                    } else {
                        items.append(Item(url: found.url, title: found.title ?? found.fallback ?? found.url.lastPathComponent, updated: date))
                    }
                default:
                    continue
                }
            }
        }
    }

    /// 결과의 글 블록들
    private static func texts(_ content: Any?) -> [String] {
        if let s = content as? String { return [s] }
        return (content as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
    }
}
