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

    /// 세션 ID → 나온 횟수. 대화에 없어도 제목·폴더에 있으면 0 으로 넣는다. 그만두면 nil
    static func run(_ query: String, in sessions: [PastSession], tools: Bool, cancel: Cancel) -> [String: Int]? {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [:] }
        let key = (tools ? "1" : "0") + q
        lock.lock()
        var known = cache[key] ?? [:]
        lock.unlock()
        let needle = Array(escaped(q).lowercased().utf8)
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
                let n = autoreleasepool { count(needle, query: q, in: p.file, tools: tools, cancel: cancel) }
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
        while cacheOrder.count > 8 { cache[cacheOrder.removeFirst()] = nil }
        lock.unlock()

        var result: [String: Int] = [:]
        for (i, p) in sessions.enumerated() {
            if counts[i] > 0 || p.displayName.localizedCaseInsensitiveContains(q) || p.cwd.localizedCaseInsensitiveContains(q) {
                result[p.sessionId] = counts[i]
            }
        }
        return result
    }

    /// JSON 문자열 안에서는 따옴표와 역슬래시가 이스케이프되어 있다
    private static func escaped(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// 파일 하나에서 나온 횟수. 원문에서 검색어가 나온 줄만 풀어 본다
    private static func count(_ needle: [UInt8], query: String, in url: URL, tools: Bool, cancel: Cancel) -> Int {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return 0 }
        var total = 0
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            let end = raw.count
            var from = 0
            while from < end, !cancel.isCancelled {
                guard let hit = find(needle, base, from, end) else { break }
                // 그 줄 전체
                var s = hit
                while s > 0, base[s - 1] != 0x0A { s -= 1 }
                var e = hit
                while e < end, base[e] != 0x0A { e += 1 }
                let line = UnsafeRawBufferPointer(start: base + s, count: e - s)
                total += countInLine(line, needle: needle, query: query, tools: tools)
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

    /// 원문 줄에서 needle 이 몇 번 나오는지
    private static func rawCount(_ line: UnsafeRawBufferPointer, _ needle: [UInt8]) -> Int {
        guard let base = line.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
        var n = 0
        var from = 0
        while let i = find(needle, base, from, line.count) { n += 1; from = i + needle.count }
        return n
    }

    /// 대화 줄 하나에서 나온 횟수. 도구 포함이면 요청·답변 줄 원문 전체(도구 입력·결과 포함)에서 센다
    private static func countInLine(_ line: UnsafeRawBufferPointer, needle: [UInt8], query: String, tools: Bool) -> Int {
        guard let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
              let type = o["type"] as? String, type == "user" || type == "assistant",
              o["isSidechain"] as? Bool != true, o["isMeta"] as? Bool != true,
              o["isCompactSummary"] as? Bool != true,
              let message = o["message"] as? [String: Any]
        else { return 0 }
        if tools { return rawCount(line, needle) }
        var texts: [String] = []
        if let s = message["content"] as? String {
            texts.append(s)
        } else {
            for b in message["content"] as? [[String: Any]] ?? [] where b["type"] as? String == "text" {
                if let t = b["text"] as? String { texts.append(t) }
            }
        }
        var n = 0
        for t in texts {
            // 사용자 줄은 화면에 보이는 것만 (시스템 안내·명령 출력 빼고)
            let shown = type == "user" ? Conversation.userText(t)?.1 : t
            guard let shown else { continue }
            n += occurrences(of: query, in: shown)
        }
        return n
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
