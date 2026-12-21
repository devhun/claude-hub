import Foundation

/// 지난 대화 기록 (~/.claude/projects/*/<sessionId>.jsonl) 한 건
struct PastSession: Identifiable, Equatable {
    var id: String { sessionId }
    let sessionId: String
    var profileId = Profile.defaultId
    let cwd: String
    let title: String?
    /// 제목이 없을 때 대신 보여 줄 첫 요청 (같은 폴더의 세션이 모두 폴더 이름으로 보이지 않게)
    var firstRequest: String? = nil
    let modified: Date
    /// 기록 파일 (대화 내용 읽기용)
    let file: URL

    var displayName: String { title ?? firstRequest ?? (cwd as NSString).lastPathComponent }
}

enum History {
    /// 파일별로 읽어 둔 cwd·제목 (경로 → 수정 시각·크기가 같으면 다시 읽지 않는다)
    private struct Cached { let modified: Date; let size: Int; let cwd: String; let title: String?; let firstRequest: String? }
    private static var cache: [String: Cached] = [:]
    private static let lock = NSLock()

    /// 모든 대화 기록을 새것부터 돌려준다 (excluding 의 세션 ID 는 빼고)
    static func all(in root: URL, excluding: Set<String>) -> [PastSession] {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
        var result: [PastSession] = []
        for dir in dirs {
            guard let items = try? fm.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])
            else { continue }
            for url in items where url.pathExtension == "jsonl" {
                let sid = url.deletingPathExtension().lastPathComponent
                let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                guard let date = v?.contentModificationDate, let size = v?.fileSize, size > 2048,
                      !excluding.contains(sid)
                else { continue }
                lock.lock()
                var c = cache[url.path]
                lock.unlock()
                if c == nil || c!.modified != date || c!.size != size {
                    guard let info = read(url) else { continue }
                    c = Cached(modified: date, size: size, cwd: info.cwd, title: info.title,
                               firstRequest: info.title == nil ? HistorySearch.firstRequest(in: url) : nil)
                    lock.lock()
                    cache[url.path] = c
                    lock.unlock()
                }
                guard let c else { continue }
                result.append(PastSession(sessionId: sid, cwd: c.cwd, title: c.title, firstRequest: c.firstRequest, modified: date, file: url))
            }
        }
        return result.sorted { $0.modified > $1.modified }
    }

    /// 세션 ID 로 대화 제목을 찾는다
    static func title(sessionId: String, in root: URL) -> String? {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        else { return nil }
        for dir in dirs {
            let url = dir.appendingPathComponent(sessionId + ".jsonl")
            if fm.fileExists(atPath: url.path) { return read(url)?.title }
        }
        return nil
    }

    /// 파일 앞뒤 일부만 읽어 cwd 와 제목을 찾는다 (기록 파일은 수백 MB 까지 커진다).
    /// 줄을 문자열로 바꿔 JSON 으로 풀면 느려서(기록 400개에 10초) 바이트에서 값만 바로 찾는다
    private static func read(_ url: URL) -> (cwd: String, title: String?)? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        let chunk = 256 * 1024
        let head = h.readData(ofLength: chunk)
        let size = (try? h.seekToEnd()) ?? 0
        var tail = Data()
        if size > UInt64(chunk) {
            try? h.seek(toOffset: size - UInt64(chunk))
            tail = h.readData(ofLength: chunk)
        }
        guard let cwd = value(#""cwd":"#, in: head, last: false) ?? value(#""cwd":"#, in: tail, last: false)
        else { return nil }
        // 뒤에 나온 값이 최신이다. 직접 붙인 제목이 자동 제목보다 먼저
        func latest(_ key: String) -> String? {
            value(key, in: tail, last: true) ?? value(key, in: head, last: true)
        }
        let title = latest(#""customTitle":"#) ?? latest(#""aiTitle":"#)
        return (cwd, title?.isEmpty == true ? nil : title)
    }

    /// data 에서 key(예: "cwd":) 뒤 JSON 문자열 값을 꺼낸다. last 면 마지막 것. 콜론 뒤 공백은 건너뛴다
    private static func value(_ key: String, in data: Data, last: Bool) -> String? {
        let k = Data(key.utf8)
        guard !data.isEmpty, let r = data.range(of: k, options: last ? .backwards : [])
        else { return nil }
        var start = r.upperBound
        while start < data.endIndex, data[start] == UInt8(ascii: " ") { start += 1 }
        guard start < data.endIndex, data[start] == UInt8(ascii: "\"") else { return nil }
        start += 1
        var i = start
        var escaped = false
        while i < data.endIndex {
            let c = data[i]
            if escaped { escaped = false } else if c == UInt8(ascii: "\\") { escaped = true } else if c == UInt8(ascii: "\"") { break }
            i += 1
        }
        guard i < data.endIndex else { return nil }
        // 따옴표로 감싸 JSON 문자열로 풀면 \n·\u 같은 이스케이프가 처리된다
        var quoted = Data([UInt8(ascii: "\"")])
        quoted.append(data[start..<i])
        quoted.append(UInt8(ascii: "\""))
        return (try? JSONSerialization.jsonObject(with: quoted, options: .fragmentsAllowed)) as? String
    }
}
