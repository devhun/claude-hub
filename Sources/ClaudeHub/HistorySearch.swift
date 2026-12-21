import Foundation

/// 지난 대화 기록에서 문자열 찾기 (최근·전체 세션 화면의 검색창).
/// 기록 파일에는 도구 결과·파일 내용·시스템 안내가 대부분이라 원문을 그대로 찾으면 거의 모든 세션이 걸린다.
/// 그래서 파일에서 검색어가 나온 줄만 골라 JSON 으로 풀고, 사람이 쓴 요청과 Claude 답변 본문에서 다시 센다
enum HistorySearch {
    /// 찾다가 그만두기 (검색어가 바뀌면 앞의 검색을 멈춘다)
    final class Cancel: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return flag }
        func cancel() { lock.lock(); flag = true; lock.unlock() }
    }

    /// 파일 하나의 결과 (수정 시각·크기가 같으면 다시 찾지 않는다)
    private struct Cached { let modified: Date; let size: Int; let count: Int }
    /// 검색어(+도구 포함 여부) → 파일 경로 → 결과. 최근 검색어 몇 개만 남긴다
    private static var cache: [String: [String: Cached]] = [:]
    private static var cacheOrder: [String] = []
    private static let lock = NSLock()

    /// word 면 대소문자까지 같은 독립된 영문 단어만 센다 (US 가 status 에 걸리지 않게).
    /// 세션 ID → 나온 횟수. 대화에 없어도 제목·폴더에 있으면 0 으로 넣는다. 그만두면 nil
    static func run(_ query: String, in sessions: [PastSession], tools: Bool, word: Bool = false, cancel: Cancel) -> [String: Int]? {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [:] }
        let key = (tools ? "1" : "0") + (word ? "w" : "-") + q
        lock.lock()
        var known = cache[key] ?? [:]
        lock.unlock()
        let needle = Array((word ? q : escaped(q).lowercased()).utf8)
        var counts = [Int](repeating: 0, count: sessions.count)
        var fresh = [String: Cached]()
        let freshLock = NSLock()
        let before = known
        counts.withUnsafeMutableBufferPointer { out in
            DispatchQueue.concurrentPerform(iterations: sessions.count) { i in
                guard !cancel.isCancelled else { return }
                let p = sessions[i]
                let size = (try? p.file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                if let c = before[p.file.path], c.modified == p.modified, c.size == size {
                    out[i] = c.count
                    return
                }
                let n = autoreleasepool { count(needle, query: q, in: p.file, tools: tools, word: word, cancel: cancel) }
                out[i] = n
                freshLock.lock()
                fresh[p.file.path] = Cached(modified: p.modified, size: size, count: n)
                freshLock.unlock()
            }
        }
        guard !cancel.isCancelled else { return nil }
        known.merge(fresh) { $1 }
        lock.lock()
        cache[key] = known
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
        while cacheOrder.count > 16 { cache[cacheOrder.removeFirst()] = nil }
        lock.unlock()

        var result: [String: Int] = [:]
        for (i, p) in sessions.enumerated() {
            if counts[i] > 0 || !word && (p.displayName.localizedCaseInsensitiveContains(q) || p.cwd.localizedCaseInsensitiveContains(q)) {
                result[p.sessionId] = counts[i]
            }
        }
        return result
    }

    // MARK: 여러 검색어 한꺼번에 (자연어 검색)

    /// 기록 파일에서 뽑아 둔 본문 (파일 경로 → 수정 시각·크기가 같으면 그대로 쓴다)
    private struct Body { let modified: Date; let size: Int; let text: [UInt8] }
    private static var bodies: [String: Body] = [:]

    /// 검색어마다 세션 ID → 본문에서 나온 횟수 (나온 세션만). 본문을 한 번만 뽑아 검색어를 모두 찾는다. 그만두면 nil
    static func counts(_ words: [String], in sessions: [PastSession], cancel: Cancel) -> [String: [String: Int]]? {
        let needles = words.map { w -> (bytes: [UInt8], word: Bool) in
            let short = isShortWord(w)
            return (Array((short ? w : w.lowercased()).utf8), short)
        }
        lock.lock()
        let known = bodies
        lock.unlock()
        var fresh: [String: Body] = [:]
        var result = Dictionary(uniqueKeysWithValues: Set(words).map { ($0, [String: Int]()) })
        let mine = NSLock()
        DispatchQueue.concurrentPerform(iterations: sessions.count) { i in
            guard !cancel.isCancelled else { return }
            let p = sessions[i]
            let size = (try? FileManager.default.attributesOfItem(atPath: p.file.path)[.size] as? Int) ?? 0
            var body = known[p.file.path]
            let old = body.map { $0.modified == p.modified && $0.size == size } ?? false
            if !old { body = Body(modified: p.modified, size: size, text: bodyText(p.file, cancel: cancel)) }
            guard let body, !cancel.isCancelled else { return }
            let found = body.text.withUnsafeBufferPointer { b -> [Int] in
                guard let base = b.baseAddress else { return needles.map { _ in 0 } }
                return needles.map { n in
                    var c = 0, from = 0
                    while let at = n.word ? findWord(n.bytes, base, from, b.count) : find(n.bytes, base, from, b.count) {
                        c += 1
                        from = at + n.bytes.count
                    }
                    return c
                }
            }
            mine.lock()
            if !old { fresh[p.file.path] = body }
            for (w, c) in zip(words, found) where c > 0 { result[w]![p.sessionId] = c }
            mine.unlock()
        }
        guard !cancel.isCancelled else { return nil }
        lock.lock()
        bodies.merge(fresh) { $1 }
        lock.unlock()
        return result
    }

    /// 요청·답변 본문만 이어 붙인 글
    private static func bodyText(_ url: URL, cancel: Cancel) -> [UInt8] {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return [] }
        var out: [UInt8] = []
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var from = 0
            while from < raw.count, !cancel.isCancelled {
                let nl = memchr(base + from, 0x0A, raw.count - from).map { base.distance(to: UnsafeRawPointer($0)) } ?? raw.count
                let line = UnsafeRawBufferPointer(start: base + from, count: nl - from)
                from = nl + 1
                // 대화가 아닌 줄이 대부분이라 JSON 으로 풀기 전에 거른다
                guard ["\"user\"", "\"assistant\""].contains(where: { k in
                    line.count > 0 && k.withCString { memmem(line.baseAddress!, line.count, $0, strlen($0)) != nil }
                }) else { continue }
                autoreleasepool {
                    for t in texts(line) ?? [] { out.append(contentsOf: t.utf8); out.append(0x0A) }
                }
            }
        }
        return out
    }

    /// JSON 문자열 안에서는 따옴표와 역슬래시가 이스케이프되어 있다
    private static func escaped(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// 파일 하나에서 나온 횟수. 원문에서 검색어가 나온 줄만 풀어 본다
    private static func count(_ needle: [UInt8], query: String, in url: URL, tools: Bool, word: Bool, cancel: Cancel) -> Int {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return 0 }
        var total = 0
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            let end = raw.count
            var from = 0
            while from < end, !cancel.isCancelled {
                guard let hit = word ? findWord(needle, base, from, end) : find(needle, base, from, end) else { break }
                // 그 줄 전체
                var s = hit
                while s > 0, base[s - 1] != 0x0A { s -= 1 }
                var e = hit
                while e < end, base[e] != 0x0A { e += 1 }
                let line = UnsafeRawBufferPointer(start: base + s, count: e - s)
                total += countInLine(line, needle: needle, query: query, tools: tools, word: word)
                from = e + 1
            }
        }
        return total
    }

    /// 대소문자(영문)를 가리지 않고 찾는다. needle 은 소문자
    private static func find(_ needle: [UInt8], _ base: UnsafePointer<UInt8>, _ from: Int, _ end: Int) -> Int? {
        let n = needle.count
        guard n > 0, end - from >= n else { return nil }
        let first = needle[0]
        let firstUpper = (first >= 0x61 && first <= 0x7A) ? first - 0x20 : first
        var i = from
        let last = end - n
        return needle.withUnsafeBufferPointer { nd -> Int? in
            while i <= last {
                let c = base[i]
                if c == first || c == firstUpper {
                    var j = 1
                    while j < n {
                        var b = base[i + j]
                        if b >= 0x41 && b <= 0x5A { b += 0x20 }
                        if b != nd[j] { break }
                        j += 1
                    }
                    if j == n { return i }
                }
                i += 1
            }
            return nil
        }
    }

    /// 대소문자까지 같고 앞뒤에 영문·숫자·밑줄이 붙지 않은 곳을 찾는다
    private static func findWord(_ needle: [UInt8], _ base: UnsafePointer<UInt8>, _ from: Int, _ end: Int) -> Int? {
        func letter(_ c: UInt8) -> Bool {
            (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F
        }
        var from = from
        while from < end, let p = memmem(base + from, end - from, needle, needle.count) {
            let i = UnsafeRawPointer(base).distance(to: UnsafeRawPointer(p))
            let after = i + needle.count
            if (i == 0 || !letter(base[i - 1])) && (after >= end || !letter(base[after])) { return i }
            from = i + 1
        }
        return nil
    }

    /// 짧은 영문은 다른 단어 속에 흔히 들어 있다 (자연어 검색의 검색어용)
    static func isShortWord(_ s: String) -> Bool {
        s.utf8.count <= 3 && s.utf8.allSatisfy { ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) }
    }

    /// 원문 줄에서 needle 이 몇 번 나오는지
    private static func rawCount(_ line: UnsafeRawBufferPointer, _ needle: [UInt8]) -> Int {
        guard let base = line.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
        var n = 0
        var from = 0
        while let i = find(needle, base, from, line.count) { n += 1; from = i + needle.count }
        return n
    }

    /// 대화 줄 하나에서 나온 횟수. 도구 포함이면 요청·답변 줄 원문 전체(도구 입력·결과 포함)에서 센다
    private static func countInLine(_ line: UnsafeRawBufferPointer, needle: [UInt8], query: String, tools: Bool, word: Bool) -> Int {
        guard let texts = texts(line) else { return 0 }
        if tools { return rawCount(line, needle) }
        if word {
            return texts.reduce(0) { n, t in
                n + Array(t.utf8).withUnsafeBytes { raw in
                    guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
                    var c = 0, from = 0
                    while let i = findWord(needle, base, from, raw.count) { c += 1; from = i + needle.count }
                    return c
                }
            }
        }
        return texts.reduce(0) { $0 + occurrences(of: query, in: $1) }
    }

    /// 대화 줄에서 화면에 보이는 요청·답변 본문 (시스템 안내·명령 출력 빼고). 대화 줄이 아니면 nil
    private static func texts(_ line: UnsafeRawBufferPointer, only: String? = nil) -> [String]? {
        guard let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
              let type = o["type"] as? String, type == "user" || type == "assistant", only == nil || type == only,
              o["isSidechain"] as? Bool != true, o["isMeta"] as? Bool != true,
              o["isCompactSummary"] as? Bool != true,
              let message = o["message"] as? [String: Any]
        else { return nil }
        var texts: [String] = []
        if let s = message["content"] as? String {
            texts.append(s)
        } else {
            for b in message["content"] as? [[String: Any]] ?? [] where b["type"] as? String == "text" {
                if let t = b["text"] as? String { texts.append(t) }
            }
        }
        return type == "user" ? texts.compactMap { Conversation.userText($0)?.1 } : texts
    }

    /// 사람이 쓴 첫 요청 한 줄 (파일 앞부분에서만 찾는다)
    static func firstRequest(in url: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        for line in h.readData(ofLength: 256 * 1024).split(separator: 0x0A) {
            guard line.range(of: Data(#""user""#.utf8)) != nil else { continue }
            let found = Data(line).withUnsafeBytes { texts($0, only: "user") }?
                .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }.first { !$0.isEmpty }
            if let found { return String(found.prefix(80)) }
        }
        return nil
    }

    /// 검색어마다 처음 나온 곳 주변을 한 줄로 잘라 온다 (자연어 검색에서 Claude 에 보여 줄 발췌)
    static func snippets(_ queries: [String], in url: URL, max: Int = 5) -> [String] {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return [] }
        var result: [String] = []
        for q in queries where result.count < max {
            // 짧은 영문은 엉뚱한 곳이 잘리기 쉬워 발췌에는 쓰지 않는다
            if isShortWord(q) { continue }
            // 앞의 발췌에 이미 나온 말이면 넘어간다
            if result.contains(where: { $0.localizedCaseInsensitiveContains(q) }) { continue }
            let needle = Array(escaped(q).lowercased().utf8)
            data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                var from = 0
                while let hit = find(needle, base, from, raw.count) {
                    var s = hit, e = hit
                    while s > 0, base[s - 1] != 0x0A { s -= 1 }
                    while e < raw.count, base[e] != 0x0A { e += 1 }
                    let found = autoreleasepool { () -> String? in
                        for t in texts(UnsafeRawBufferPointer(start: base + s, count: e - s)) ?? [] {
                            guard let r = t.range(of: q, options: .caseInsensitive) else { continue }
                            let a = t.index(r.lowerBound, offsetBy: -80, limitedBy: t.startIndex) ?? t.startIndex
                            let b = t.index(r.upperBound, offsetBy: 120, limitedBy: t.endIndex) ?? t.endIndex
                            return t[a..<b].split(whereSeparator: \.isWhitespace).joined(separator: " ")
                        }
                        return nil
                    }
                    if let found { result.append(found); return }
                    from = e + 1
                }
            }
        }
        return result
    }

    static func occurrences(of q: String, in s: String) -> Int {
        var n = 0
        var range = s.startIndex..<s.endIndex
        while let r = s.range(of: q, options: .caseInsensitive, range: range) {
            n += 1
            range = r.upperBound..<s.endIndex
        }
        return n
    }
}
