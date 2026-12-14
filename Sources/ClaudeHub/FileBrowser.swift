import AppKit
import CoreServices

struct FileNode: Identifiable, Hashable {
    var id: String { path }
    let path: String
    let name: String
    let isDirectory: Bool
}

/// 오른쪽에 보여 줄 파일 내용
enum FileContent {
    case code(String)
    case markdown(String)
    /// 그림. SVG 는 원문도 볼 수 있다
    case image(NSImage, source: String?)
    case notice(String)

    var hasSource: Bool {
        switch self {
        case .markdown: true
        case .image(_, let s): s != nil
        default: false
        }
    }
}

/// 세션 하나의 파일 탭 상태: 펼친 폴더, 고른 파일과 그 내용. 폴더는 펼칠 때 읽는다
@MainActor
final class FileBrowser: ObservableObject {
    let root: String
    @Published private(set) var children: [String: [FileNode]] = [:]
    @Published private(set) var expanded: Set<String> = []
    @Published private(set) var selected: String?
    /// 다 읽은 파일과 그 내용 (다른 파일을 고른 직후에는 잠깐 앞의 파일이다)
    @Published private(set) var shown: (path: String, content: FileContent)?
    @Published private(set) var size = 0
    @Published private(set) var error: String?
    /// Markdown·SVG 를 원문으로 보는지
    @Published var source = false
    private var stamp: Stamp?
    private var loading: Task<Void, Never>?
    private var watcher: FolderWatcher?

    private struct Stamp: Equatable { let modified: Date?; let size: Int }

    init(root: String) { self.root = root }

    /// 펼친 줄 목록 (들여쓰기 수준 포함)
    var rows: [(node: FileNode, level: Int)] {
        func walk(_ dir: String, _ level: Int) -> [(FileNode, Int)] {
            (children[dir] ?? []).flatMap { n in
                [(n, level)] + (n.isDirectory && expanded.contains(n.path) ? walk(n.path, level + 1) : [])
            }
        }
        return walk(root, 0)
    }

    // MARK: 보이는 동안

    func appear() {
        refresh()
        guard watcher == nil else { return }
        watcher = FolderWatcher(root) { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.refresh() } }
        }
    }

    func disappear() { watcher = nil }

    /// 펼친 폴더와 보던 파일을 다시 읽는다 (바뀐 것만 화면에 반영)
    func refresh() {
        for dir in [root] + expanded { read(dir) }
        if let selected { load(selected, again: true) }
    }

    // MARK: 폴더

    func toggle(_ dir: String) {
        if expanded.remove(dir) == nil { expanded.insert(dir); read(dir) }
    }
    func collapseAll() { expanded = [] }

    private func read(_ dir: String) {
        Task {
            let found = await Task.detached(priority: .userInitiated) { Self.list(dir) }.value
            if let found {
                if children[dir] != found { children[dir] = found }
                if dir == root { error = nil }
            } else if dir == root {
                children[dir] = []
                error = "폴더를 읽지 못했어요"
            } else {
                // 지워진 폴더
                children[dir] = nil
                expanded.remove(dir)
            }
        }
    }

    /// 폴더 먼저, 이름순. 숨김 파일도 보여 주되 볼 일이 없는 것만 뺀다
    nonisolated static func list(_ dir: String) -> [FileNode]? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return nil }
        return names.filter { ![".git", ".DS_Store"].contains($0) }
            .map { name -> FileNode in
                let path = (dir as NSString).appendingPathComponent(name)
                var isDir: ObjCBool = false
                FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
                return FileNode(path: path, name: name, isDirectory: isDir.boolValue)
            }
            .sorted { $0.isDirectory != $1.isDirectory ? $0.isDirectory : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: 파일

    func select(_ path: String) {
        guard path != selected else { return }
        selected = path
        load(path, again: false)
    }

    private func load(_ path: String, again: Bool) {
        loading?.cancel()
        let old = again && shown?.path == path ? stamp : nil
        loading = Task {
            let r = await Task.detached(priority: .userInitiated) { Self.read(path, unless: old) }.value
            guard !Task.isCancelled, selected == path, let r else { return }
            stamp = r.stamp
            size = r.stamp.size
            if shown?.path != path { source = false }
            shown = (path, r.content)
        }
    }

    private nonisolated static let images: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "tif", "tiff", "icns", "ico", "svg"]
    private nonisolated static let maxText = 5 * 1024 * 1024
    private nonisolated static let maxImage = 50 * 1024 * 1024

    /// 바뀌지 않았으면 nil
    private nonisolated static func read(_ path: String, unless old: Stamp?) -> (stamp: Stamp, content: FileContent)? {
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey])
        let stamp = Stamp(modified: v?.contentModificationDate, size: v?.fileSize ?? 0)
        guard stamp != old else { return nil }
        // 파이프·장치 파일은 읽으면 끝나지 않을 수 있다
        guard let v, v.isRegularFile == true else { return (stamp, .notice(v == nil ? "파일이 없어요. 지워졌거나 옮겨졌을 수 있어요." : "보여 줄 수 없는 종류의 파일이에요.")) }
        let ext = url.pathExtension.lowercased()
        let isImage = images.contains(ext)
        let limit = isImage ? maxImage : maxText
        guard stamp.size <= limit else { return (stamp, .notice("파일이 너무 커서 보여 주지 않아요 (\(limit / 1024 / 1024)MB 까지).")) }
        guard let data = try? Data(contentsOf: url) else { return (stamp, .notice("파일을 읽지 못했어요. 권한이 없을 수 있어요.")) }
        if isImage, let img = NSImage(data: data), img.isValid {
            return (stamp, .image(img, source: ext == "svg" ? String(decoding: data, as: UTF8.self) : nil))
        }
        guard let text = decode(data) else { return (stamp, .notice("글이 아닌 파일이라 보여 줄 수 없어요.")) }
        return (stamp, ["md", "markdown"].contains(ext) ? .markdown(text) : .code(text))
    }

    /// UTF-8 이 아니면 UTF-16(표시가 있을 때)·한글 완성형(CP949)으로 읽어 본다
    nonisolated static func decode(_ d: Data) -> String? {
        if d.starts(with: [0xff, 0xfe]) || d.starts(with: [0xfe, 0xff]) { return String(data: d, encoding: .utf16) }
        if d.prefix(8192).contains(0) { return nil }
        if let s = String(data: d.starts(with: [0xef, 0xbb, 0xbf]) ? d.dropFirst(3) : d, encoding: .utf8) { return s }
        let cp949 = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosKorean.rawValue))
        return String(data: d, encoding: String.Encoding(rawValue: cp949))
    }
}

/// 폴더 아래에서 파일이 바뀌면 알려 준다 (.git 안의 변화는 무시)
final class FolderWatcher {
    private var stream: FSEventStreamRef?
    private final class Box { let call: () -> Void; init(_ c: @escaping () -> Void) { call = c } }

    init(_ path: String, _ onChange: @escaping () -> Void) {
        var ctx = FSEventStreamContext()
        ctx.info = Unmanaged.passRetained(Box(onChange)).toOpaque()
        ctx.release = { if let p = $0 { Unmanaged<Box>.fromOpaque(p).release() } }
        let callback: FSEventStreamCallback = { _, info, _, paths, _, _ in
            guard let info, let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String],
                  list.contains(where: { !$0.contains("/.git/") && !$0.hasSuffix("/.git") }) else { return }
            Unmanaged<Box>.fromOpaque(info).takeUnretainedValue().call()
        }
        guard let s = FSEventStreamCreate(nil, callback, &ctx, [path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5,
                                          FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes)) else { return }
        FSEventStreamSetDispatchQueue(s, DispatchQueue.global(qos: .utility))
        FSEventStreamStart(s)
        stream = s
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
