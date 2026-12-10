import Foundation

/// 지난 대화 기록 (~/.claude/projects/*/<sessionId>.jsonl) 한 건
struct PastSession: Identifiable, Equatable {
    var id: String { sessionId }
    let sessionId: String
    var profileId = Profile.defaultId
    let cwd: String
    let title: String?
    let modified: Date

    var displayName: String { title ?? (cwd as NSString).lastPathComponent }
}

enum History {
    /// 최근에 쓴 대화 기록을 새것부터 돌려준다
    static func recent(in root: URL, days: Double = 7, limit: Int = 30, excluding: Set<String>) -> [PastSession] {
        let fm = FileManager.default
        let since = Date().addingTimeInterval(-days * 86400)
        guard let dirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }

        var files: [(url: URL, date: Date)] = []
        for dir in dirs {
            guard let items = try? fm.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])
            else { continue }
            for url in items where url.pathExtension == "jsonl" {
                let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                guard let date = v?.contentModificationDate, date > since,
                      (v?.fileSize ?? 0) > 2048,
                      !excluding.contains(url.deletingPathExtension().lastPathComponent)
                else { continue }
                files.append((url, date))
            }
        }
        files.sort { $0.date > $1.date }

        var result: [PastSession] = []
        for f in files {
            guard result.count < limit else { break }
            guard let info = read(f.url) else { continue }
            result.append(PastSession(
                sessionId: f.url.deletingPathExtension().lastPathComponent,
                cwd: info.cwd, title: info.title, modified: f.date))
        }
        return result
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

    /// 파일 앞뒤 일부만 읽어 cwd 와 제목을 찾는다 (기록 파일은 수 MB 까지 커진다)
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
        let lines = (String(decoding: head, as: UTF8.self) + "\n" + String(decoding: tail, as: UTF8.self))
            .split(separator: "\n")

        var cwd: String?
        var custom: String?
        var ai: String?
        for line in lines {
            let isTitle = line.contains("\"custom-title\"") || line.contains("\"ai-title\"")
            guard isTitle || (cwd == nil && line.contains("\"cwd\"")) else { continue }
            guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            if cwd == nil, let c = o["cwd"] as? String { cwd = c }
            // 뒤에 나온 값이 최신이다
            if let t = o["customTitle"] as? String, !t.isEmpty { custom = t }
            if let t = o["aiTitle"] as? String, !t.isEmpty { ai = t }
        }
        guard let cwd else { return nil }
        return (cwd, custom ?? ai)
    }
}
