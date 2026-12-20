import PDFKit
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
    /// HTML. 웹 화면으로 미리 보거나 원문을 고친다
    case html(String)
    /// 그림. SVG 는 원문도 볼 수 있다
    case image(NSImage, source: String?)
    /// PDF. 쪽을 넘기며 본다
    case pdf(PDFDocument)
    /// 글이 아니거나 너무 큰 파일. 16진수로 보여 준다
    case binary
    case notice(String)

    var modes: [FileMode] {
        switch self {
        case .code: [.source, .hex]
        case .markdown, .html: [.view, .source, .hex]
        case .image(_, let s): s == nil ? [.view, .hex] : [.view, .source, .hex]
        case .pdf: [.view, .hex]
        case .binary: [.hex]
        case .notice: []
        }
    }
}

enum FileMode: String, CaseIterable {
    case view, source, hex
    var title: String { self == .view ? "보기" : self == .source ? "원문" : "Hex" }
}

/// 편집기에서 보여 줄 자리
struct FileTarget: Equatable {
    let path: String
    let line: Int
    let column: Int
    let id = UUID()
}

/// 세션 하나의 파일 탭 상태: 펼친 폴더, 고른 파일과 그 내용. 폴더는 펼칠 때 읽는다
@MainActor
final class FileBrowser: ObservableObject {
    let root: String
    @Published private(set) var children: [String: [FileNode]] = [:]
    @Published private(set) var expanded: Set<String> = []
    @Published private(set) var selected: String?
    /// 트리에서 강조할 줄: 마지막으로 누른 폴더나 보고 있는 파일
    @Published var focused: String?
    /// 다 읽은 파일과 그 내용 (다른 파일을 고른 직후에는 잠깐 앞의 파일이다)
    @Published private(set) var shown: (path: String, content: FileContent, stamp: Stamp)?
    @Published private(set) var error: String?
    /// 잠깐 띄우는 안내 (없는 파일로 가는 링크 등)
    @Published private(set) var notice: String?
    @Published var mode = FileMode.view { didSet { if let p = shown?.path { modes[p] = mode } } }
    /// Markdown·PDF 보기의 찾기 (⌘F)
    let find = PreviewFind()
    /// HTML 미리보기에서 페이지 스크립트를 실행할지 (기본은 끔. Quick Look 처럼 모양만 본다)
    @Published var htmlScripts = false
    /// 지금 화면에서 ⌘F 찾기를 쓸 수 있는가 (Markdown 보기·PDF. 코드·원문은 편집기의 찾기를 쓴다)
    var findable: Bool {
        guard let c = shown?.content, mode == .view else { return false }
        switch c {
        case .markdown: return MarkdownWebView.available
        case .html: return PreviewFind.script != nil
        case .pdf: return true
        default: return false
        }
    }
    /// 파일마다 고른 보기 방식 (탭을 오가도 지킨다)
    private var modes: [String: FileMode] = [:]
    /// 열린 파일 탭. 고정하지 않은 탭(미리보기)은 하나뿐이고 다음 파일이 그 자리를 쓴다
    struct OpenFile: Equatable, Identifiable { let path: String; var pinned = false; var id: String { path } }
    @Published private(set) var tabs: [OpenFile] = []
    /// 최근에 본 순서 (마지막이 지금 파일). 탭을 닫으면 바로 전에 보던 탭으로 간다
    private var recent: [String] = []
    /// 마우스가 올라간 탭 (가운데 버튼으로 닫을 때 쓴다)
    var hovered: String?
    /// 이동해 온 자리 (없으면 그 파일에서 보던 자리)
    @Published private(set) var target: FileTarget?
    /// 뒤로·앞으로
    private struct Place { let path: String; var line: Int?; var column: Int? }
    @Published private var places: [Place] = []
    @Published private var at = -1
    private var project: ScriptProject?
    private var projectTask: Task<Void, Never>?
    private var loading: Task<Void, Never>?
    private var watcher: FolderWatcher?
    /// Markdown 링크로 열 때 옮겨 갈 제목 (파일 경로 → #이름). 보기가 한 번 꺼내 쓴다
    private var anchors: [String: String] = [:]

    struct Stamp: Equatable { let modified: Date?; let size: Int }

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
        watcher = FolderWatcher(root) { [weak self] paths in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                self?.refresh()
                if CodeViewer.available { CodeViewer.shared.filesChanged(paths) }
            } }
        }
    }

    func disappear() { watcher = nil }

    /// 펼친 폴더와 보던 파일을 다시 읽는다 (바뀐 것만 화면에 반영)
    func refresh() {
        for dir in [root] + expanded { read(dir) }
        if let selected { load(selected, again: true); updateProject(selected) }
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

    func select(_ path: String, pin: Bool = false) {
        FileDiag.log("select \((path as NSString).lastPathComponent) in \((root as NSString).lastPathComponent)")
        defer { if pin { self.pin(path) } }
        focused = path
        guard path != selected else { return }
        visit(Place(path: path))
        show(path, nil)
    }

    /// 편집기에서 정의·참조로 이동. from 은 떠나는 자리 (뒤로 가면 돌아온다)
    func jump(to path: String, line: Int, column: Int, from: (line: Int, column: Int)?) {
        if at >= 0, let from { places[at].line = from.line; places[at].column = from.column }
        visit(Place(path: path, line: line, column: column))
        show(path, FileTarget(path: path, line: line, column: column))
    }

    func pin(_ path: String) {
        if let i = tabs.firstIndex(where: { $0.path == path }), !tabs[i].pinned { tabs[i].pinned = true }
    }

    /// 탭들을 닫는다. 저장하지 않은 파일이 있으면 먼저 묻는다
    func close(_ paths: [String]) {
        guard CodeViewer.available, paths.contains(where: CodeViewer.shared.dirty.contains) else { closeTabs(paths); return }
        Task { if await CodeViewer.shared.confirmClose(paths, what: "탭 닫기") { closeTabs(paths) } }
    }

    /// 탭들을 닫는다. 보던 탭이 닫히면 남은 탭 가운데 가장 최근에 본 것을 보여 준다
    private func closeTabs(_ paths: [String]) {
        tabs.removeAll { paths.contains($0.path) }
        recent.removeAll { paths.contains($0) }
        paths.forEach { modes[$0] = nil }
        hovered = nil
        guard let s = selected, paths.contains(s) else { return }
        if let next = recent.last ?? tabs.last?.path { select(next); return }
        loading?.cancel()
        selected = nil; shown = nil; target = nil
    }

    /// 옆 탭으로 (끝에서는 반대쪽 끝으로)
    func step(_ n: Int) {
        guard tabs.count > 1, let i = tabs.firstIndex(where: { $0.path == selected }) else { return }
        select(tabs[(i + n + tabs.count) % tabs.count].path)
    }

    private func openTab(_ path: String) {
        recent.removeAll { $0 == path }
        recent.append(path)
        guard !tabs.contains(where: { $0.path == path }) else { return }
        if let i = tabs.firstIndex(where: { !$0.pinned }) {
            recent.removeAll { [old = tabs[i].path] in $0 == old }
            tabs[i] = OpenFile(path: path)
        } else {
            tabs.insert(OpenFile(path: path), at: (tabs.firstIndex { $0.path == selected } ?? tabs.count - 1) + 1)
        }
    }

    private func visit(_ p: Place) {
        places = Array((places.prefix(at + 1) + [p]).suffix(100))
        at = places.count - 1
    }

    var canGoBack: Bool { at > 0 }
    var canGoForward: Bool { at < places.count - 1 }
    func go(_ step: Int) {
        // 탭을 모두 닫은 뒤의 뒤로는 마지막에 보던 파일을 다시 연다
        let step = selected == nil && step < 0 ? 0 : step
        guard places.indices.contains(at + step) else { return }
        at += step
        let p = places[at]
        show(p.path, p.line.map { FileTarget(path: p.path, line: $0, column: p.column ?? 1) })
    }

    private func show(_ path: String, _ target: FileTarget?) {
        self.target = target
        if path == selected {
            if target != nil, shown?.content.modes.contains(.source) == true { mode = .source }
            return
        }
        openTab(path)
        selected = path
        focused = path
        reveal(path)
        load(path, again: false)
        updateProject(path)
    }

    /// 내용 아래에 잠깐 알림을 띄운다
    func flash(_ text: String, seconds: Double = 3) {
        notice = text
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if self?.notice == text { self?.notice = nil }
        }
    }

    /// Markdown 안의 상대 경로 링크: 파일은 고정 탭으로 열고(#제목이 있으면 그리로), 폴더는 트리에서 펼친다
    func openLink(_ path: String, anchor: String) {
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &dir) else {
            flash("링크한 파일이 없어요: " + relativeToRoot(path))
            return
        }
        if dir.boolValue {
            reveal(path + "/")
            if path != root, !expanded.contains(path) { expanded.insert(path); read(path) }
            focused = path
            return
        }
        if !anchor.isEmpty { anchors[path] = anchor }
        select(path, pin: true)
    }

    func takeAnchor(for path: String) -> String? { anchors.removeValue(forKey: path) }

    private func relativeToRoot(_ path: String) -> String {
        path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : path
    }

    /// 트리에서 파일이 보이게 위 폴더들을 펼친다
    private func reveal(_ path: String) {
        guard path.hasPrefix(root + "/") else { return }
        for d in ScriptProject.parents(of: path, upTo: root) where d != root && !expanded.contains(d) { expanded.insert(d); read(d) }
    }

    /// TypeScript·JavaScript 를 보는 동안 프로젝트의 다른 파일을 편집기에 넣어 둔다 (바뀐 것만)
    private func updateProject(_ path: String) {
        guard ScriptProject.handles(path), CodeViewer.available, projectTask == nil else { return }
        let top = root, old = project
        projectTask = Task {
            let (new, changed, removed) = await Task.detached(priority: .utility) { () -> (ScriptProject, [String: String], [String]) in
                let root = ScriptProject.root(for: path, in: top)
                // node_modules 안으로 이동했으면 보던 프로젝트를 그대로 쓴다
                let new = ScriptProject.scan(path.contains("/node_modules/") ? old?.root ?? root : root, top: top)
                let before = old?.root == new.root ? old?.files ?? [:] : [:]
                var changed: [String: String] = [:]
                for (f, s) in new.files where before[f] != s { changed[f] = FileManager.default.contents(atPath: f).flatMap(Self.decode) }
                return (new, changed, before.keys.filter { new.files[$0] == nil })
            }.value
            let fresh = project?.root != new.root
            project = new
            CodeViewer.shared.setProject(new, owner: self, changed: changed, removed: removed, fresh: fresh)
            // 잦은 변경은 묶어서 반영
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            projectTask = nil
            if let s = selected, s != path, ScriptProject.handles(s), ScriptProject.root(for: s, in: top) != new.root, !s.contains("/node_modules/") { updateProject(s) }
        }
    }

    /// 다른 세션이 편집기를 쓰고 돌아왔을 때 프로젝트를 처음부터 다시 넣는다
    func forgetProject() { project = nil }

    private func load(_ path: String, again: Bool) {
        loading?.cancel()
        let old = again && shown?.path == path ? shown?.stamp : nil
        loading = Task {
            let r = await Task.detached(priority: .userInitiated) { Self.read(path, unless: old) }.value
            guard !Task.isCancelled, selected == path, let r else { return }
            let modes = r.content.modes
            var next = shown?.path == path ? mode : self.modes[path] ?? .view
            if target?.path == path, modes.contains(.source) { next = .source }
            else if !modes.contains(next) { next = modes.first ?? .view }
            shown = (path, r.content, r.stamp)
            if mode != next { mode = next }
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
        // PDF 는 필요한 쪽만 그때그때 읽으므로 크기를 따지지 않는다
        if ext == "pdf" {
            if let doc = PDFDocument(url: url) { return (stamp, doc.isLocked ? .notice("암호가 걸린 PDF 는 열 수 없어요.") : .pdf(doc)) }
            return (stamp, .binary)
        }
        let isImage = images.contains(ext)
        let limit = isImage ? maxImage : maxText
        guard stamp.size <= limit else { return (stamp, .binary) }
        guard let data = try? Data(contentsOf: url) else { return (stamp, .notice("파일을 읽지 못했어요. 권한이 없을 수 있어요.")) }
        if isImage, let img = NSImage(data: data), img.isValid {
            return (stamp, .image(img, source: ext == "svg" ? String(decoding: data, as: UTF8.self) : nil))
        }
        guard let text = decode(data) else { return (stamp, .binary) }
        if ["md", "markdown"].contains(ext) { return (stamp, .markdown(text)) }
        if ["html", "htm", "xhtml"].contains(ext) { return (stamp, .html(text)) }
        return (stamp, .code(text))
    }

    /// decode 의 반대: 원래 데이터와 같은 인코딩으로 바꾼다. 원래 파일이 없거나 비었으면 UTF-8. 그 인코딩으로 못 쓰면 nil
    nonisolated static func encode(_ text: String, like old: Data?) -> Data? {
        guard let d = old, !d.isEmpty else { return Data(text.utf8) }
        if d.starts(with: [0xff, 0xfe]) { return text.data(using: .utf16LittleEndian).map { Data([0xff, 0xfe]) + $0 } }
        if d.starts(with: [0xfe, 0xff]) { return text.data(using: .utf16BigEndian).map { Data([0xfe, 0xff]) + $0 } }
        if d.starts(with: [0xef, 0xbb, 0xbf]) { return Data([0xef, 0xbb, 0xbf]) + Data(text.utf8) }
        if String(data: d, encoding: .utf8) != nil { return Data(text.utf8) }
        let cp949 = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosKorean.rawValue))
        return text.data(using: String.Encoding(rawValue: cp949), allowLossyConversion: false)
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
    private final class Box { let call: ([String]) -> Void; init(_ c: @escaping ([String]) -> Void) { call = c } }

    init(_ path: String, _ onChange: @escaping ([String]) -> Void) {
        var ctx = FSEventStreamContext()
        ctx.info = Unmanaged.passRetained(Box(onChange)).toOpaque()
        ctx.release = { if let p = $0 { Unmanaged<Box>.fromOpaque(p).release() } }
        let callback: FSEventStreamCallback = { _, info, _, paths, _, _ in
            guard let info, let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] else { return }
            let changed = list.filter { !$0.contains("/.git/") && !$0.hasSuffix("/.git") }
            guard !changed.isEmpty else { return }
            Unmanaged<Box>.fromOpaque(info).takeUnretainedValue().call(changed)
        }
        guard let s = FSEventStreamCreate(nil, callback, &ctx, [path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5,
                                          FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents)) else { return }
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
