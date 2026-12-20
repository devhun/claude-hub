import SwiftUI
import PDFKit
import UniformTypeIdentifiers

/// 세션 화면의 파일 탭. 왼쪽: 세션을 연 폴더의 파일 트리, 오른쪽: 고른 파일의 내용 (코드는 고쳐서 ⌘S 로 저장)
struct SessionFilePane: View {
    @ObservedObject private var editor = CodeViewer.shared
    @ObservedObject var files: FileBrowser

    var body: some View {
        RatioSplit(fraction: 0.24, minLeft: 200, minRight: 420) { tree } right: { viewer }
            .background(FilePaneInput(files: files))
            .onAppear { FileDiag.start(); FileDiag.log("pane appear \((files.root as NSString).lastPathComponent) sel=\((files.selected as NSString?)?.lastPathComponent ?? "-")"); files.appear() }
            .onDisappear { FileDiag.log("pane disappear \((files.root as NSString).lastPathComponent)"); files.disappear() }
    }

    // MARK: 트리

    private var tree: some View {
        VStack(spacing: 0) {
            HStack {
                Text((files.root as NSString).lastPathComponent).font(.headline).lineLimit(1).help(files.root)
                    .contextMenu {
                        Button("경로 복사") { copy(files.root) }
                        if VSCode.app != nil { Button("VS Code 로 열기") { VSCode.open(files.root) } }
                    }
                Spacer()
                Button { files.collapseAll() } label: { Image(systemName: "arrow.down.right.and.arrow.up.left") }
                    .help("폴더 모두 접기").disabled(files.expanded.isEmpty)
                Button { files.refresh() } label: { Image(systemName: "arrow.clockwise") }.help("다시 읽기")
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
            if let e = files.error {
                center(e)
            } else if files.children[files.root]?.isEmpty == true {
                center("빈 폴더예요")
            } else {
                ScrollView {
                    ScrollViewReader { scroll in
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(files.rows, id: \.node.id) { row in line(row.node, row.level) }
                        }
                        .padding(6)
                        // 정의로 이동해 다른 파일이 열리면 트리도 따라간다 (펼친 폴더를 읽을 시간을 준다)
                        .onChange(of: files.target) { t in
                            guard let t else { return }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { scroll.scrollTo(t.path) }
                        }
                    }
                }
            }
        }
    }

    private func line(_ n: FileNode, _ level: Int) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                .rotationEffect(.degrees(files.expanded.contains(n.path) ? 90 : 0))
                .opacity(n.isDirectory ? 1 : 0)
                .frame(width: 10)
            Image(systemName: n.isDirectory ? "folder.fill" : FileIcon.symbol(n.name).0)
                .foregroundStyle(n.isDirectory ? SwiftUI.Color.accentColor : FileIcon.symbol(n.name).1)
                .frame(width: 16)
            Text(n.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .opacity(n.name.hasPrefix(".") ? 0.65 : 1)
        .padding(.leading, CGFloat(level) * 14 + 4).padding(.trailing, 6).padding(.vertical, 3)
        .background(n.path == files.focused ? SwiftUI.Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        .onTapGesture { FileDiag.log("tap row \(n.name)"); files.focused = n.path; if n.isDirectory { files.toggle(n.path) } else { files.select(n.path) } }
        .simultaneousGesture(TapGesture(count: 2).onEnded { if !n.isDirectory { files.select(n.path, pin: true) } })
        // 오른쪽 클릭하면 그 줄을 먼저 선택해 메뉴가 어느 항목의 것인지 보이게 한다 (FilePaneInput 이 이 표시로 줄을 찾는다)
        .background(RowMarker(path: n.path))
        .contextMenu {
            if n.isDirectory {
                Button("Finder 에서 열기") { NSWorkspace.shared.open(URL(fileURLWithPath: n.path)) }
                if VSCode.app != nil { Button("VS Code 로 열기") { VSCode.open(n.path) } }
            } else {
                // 기본 앱이 터미널이면 파일을 실행해 버리므로 "열기" 는 빼고 "다음으로 열기" 만 둔다
                if let app = OpenWithMenu.defaultApp(n.path), !OpenWithMenu.isTerminal(app) {
                    Button("열기 (\(OpenWithMenu.name(app)))") { NSWorkspace.shared.open(URL(fileURLWithPath: n.path)) }
                }
                OpenWithMenu(path: n.path)
                Button("Finder 에서 보기") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: n.path)]) }
            }
            Divider()
            Button("경로 복사") { copy(n.path) }
            Button("상대 경로 복사") { copy(relative(n.path)) }
        }
        .help(n.name)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private func relative(_ path: String) -> String {
        path.hasPrefix(files.root + "/") ? String(path.dropFirst(files.root.count + 1)) : path
    }

    // MARK: 내용

    private var viewer: some View {
        VStack(spacing: 0) {
            if !files.tabs.isEmpty { FileTabBar(files: files, relative: relative); Divider() }
            current
        }
        .overlay(alignment: .bottom) {
            if let n = files.notice {
                Text(n).font(.callout).padding(.horizontal, 12).padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 16)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: files.notice)
    }

    @ViewBuilder private var current: some View {
        if let (path, content, stamp) = files.shown {
            VStack(spacing: 0) {
                FileHeader(files: files, title: relative(path), content: content, size: stamp.size)
                Divider()
                if files.mode == .hex, content.modes.contains(.hex) { HexView(path: path, stamp: stamp) } else {
                    body(of: content, path: path)
                        .overlay(alignment: .topTrailing) { if files.findable { PreviewFindBar(find: files.find) } }
                }
            }
        } else {
            center(files.selected == nil ? "왼쪽에서 파일을 고르세요" : "읽는 중…")
        }
    }

    @ViewBuilder private func body(of content: FileContent, path: String) -> some View {
        switch content {
        case .code(let s): code(path, s)
        case .markdown(let s):
            if files.mode == .source { code(path, s) }
            else if MarkdownWebView.available { MarkdownWebView(text: s, path: path, files: files) }
            else { MarkdownFileView(text: s, path: path).id(path) }
        case .html(let s):
            if files.mode == .source { code(path, s) }
            else { HTMLFileView(path: path, text: s, root: files.root, scripts: files.htmlScripts, files: files).id(files.htmlScripts) }
        case .image(let img, let s):
            if files.mode == .source, let s { code(path, s) } else { ImageFileView(image: img) }
        case .pdf(let doc): PDFFileView(document: doc, find: files.find)
        case .binary: EmptyView()
        case .notice(let s): center(s)
        }
    }

    @ViewBuilder private func code(_ path: String, _ text: String) -> some View {
        if CodeViewer.available {
            VStack(spacing: 0) {
                if let s = editor.server { LanguageServerBar(server: s) }
                if editor.conflict == path { ConflictBar(editor: editor) }
                CodeView(path: path, text: text, files: files).background(SwiftUI.Color(nsColor: Theme.background))
            }
        } else {
            ScrollView([.horizontal, .vertical]) {
                Text(text).font(.system(size: 13, design: .monospaced)).textSelection(.enabled).padding(12)
            }
        }
    }

    private func center(_ s: String) -> some View {
        Text(s).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            .padding().frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 열린 파일 탭. 한 번 누른 파일은 기울임꼴(미리보기), 두 번 누르면 고정된다
private struct FileTabBar: View {
    @ObservedObject var files: FileBrowser
    let relative: (String) -> String
    @State private var hover: String?
    @ObservedObject private var editor = CodeViewer.shared

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) { ForEach(files.tabs) { tab($0) } }
            }
            .onChange(of: files.selected) { s in if let s { scroll.scrollTo(s) } }
            .onAppear { if let s = files.selected { scroll.scrollTo(s) } }
        }
        .frame(height: 34)
    }

    private func tab(_ t: FileBrowser.OpenFile) -> some View {
        let name = (t.path as NSString).lastPathComponent, active = t.path == files.selected
        // 이름이 같은 파일이 열려 있으면 폴더 이름을 붙인다
        let same = files.tabs.contains { $0.path != t.path && ($0.path as NSString).lastPathComponent == name }
        return HStack(spacing: 6) {
            Image(systemName: FileIcon.symbol(name).0).font(.system(size: 11)).foregroundStyle(FileIcon.symbol(name).1)
            (t.pinned ? Text(name) : Text(name).italic()).font(.callout).foregroundStyle(active ? .primary : .secondary)
            if same { Text(((t.path as NSString).deletingLastPathComponent as NSString).lastPathComponent).font(.caption).foregroundStyle(.secondary) }
            let unsaved = editor.dirty.contains(t.path)
            Button { files.close([t.path]) } label: {
                // 저장하지 않은 탭은 마우스를 올리기 전까지 ● 로 보여 준다
                Image(systemName: unsaved && hover != t.path ? "circle.fill" : "xmark")
                    .font(.system(size: unsaved && hover != t.path ? 7 : 9, weight: .semibold)).frame(width: 18, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.borderless).opacity(active || unsaved || hover == t.path ? 1 : 0)
            .help(active ? "닫기 (⌘W)" : "닫기").accessibilityLabel("\(name) 닫기")
        }
        .lineLimit(1).fixedSize()
        .padding(.leading, 12).padding(.trailing, 6).frame(maxHeight: .infinity)
        .background(active ? SwiftUI.Color(nsColor: Theme.background) : hover == t.path ? SwiftUI.Color.primary.opacity(0.05) : .clear)
        .overlay(alignment: .top) { if active { SwiftUI.Color.accentColor.frame(height: 2) } }
        .overlay(alignment: .trailing) { Divider() }
        .contentShape(Rectangle())
        .onTapGesture { FileDiag.log("tap tab \((t.path as NSString).lastPathComponent)"); files.select(t.path) }
        .simultaneousGesture(TapGesture(count: 2).onEnded { files.pin(t.path) })
        .onHover { inside in
            if inside { hover = t.path; files.hovered = t.path } else if hover == t.path { hover = nil; files.hovered = nil }
        }
        .contextMenu {
            Button("닫기") { files.close([t.path]) }
            Button("다른 탭 닫기") { files.close(files.tabs.map(\.path).filter { $0 != t.path }) }.disabled(files.tabs.count < 2)
            Button("오른쪽 탭 닫기") { files.close(after(t.path)) }.disabled(after(t.path).isEmpty)
            Button("모두 닫기") { files.close(files.tabs.map(\.path)) }
            Divider()
            if !t.pinned { Button("탭 고정") { files.pin(t.path) } }
            Button("경로 복사") { copy(t.path) }
            Button("상대 경로 복사") { copy(relative(t.path)) }
        }
        .help(relative(t.path))
        .id(t.path)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
    }

    private func after(_ path: String) -> [String] {
        files.tabs.map(\.path).drop { $0 != path }.dropFirst().map { $0 }
    }
}

/// 파일 경로, 종류·크기, 보기/원문 전환
private struct FileHeader: View {
    @ObservedObject var files: FileBrowser
    @ObservedObject private var code = CodeViewer.shared
    @ObservedObject private var servers = LanguageServers.shared
    let title: String
    let content: FileContent
    let size: Int

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 2) {
                Button { files.go(-1) } label: { Image(systemName: "chevron.left").frame(width: 20, height: 20).contentShape(Rectangle()) }
                    .disabled(!files.canGoBack).keyboardShortcut("-", modifiers: .control).help("뒤로 (⌘[ · ⌃- · 마우스 뒤로 버튼)").accessibilityLabel("뒤로")
                Button { files.go(1) } label: { Image(systemName: "chevron.right").frame(width: 20, height: 20).contentShape(Rectangle()) }
                    .disabled(!files.canGoForward).keyboardShortcut("-", modifiers: [.control, .shift]).help("앞으로 (⌘] · ⌃⇧- · 마우스 앞으로 버튼)").accessibilityLabel("앞으로")
            }
            .buttonStyle(.borderless)
            Text(title).font(.callout).lineLimit(1).truncationMode(.head).textSelection(.enabled)
            Spacer()
            if files.mode == .source, let s = code.server, servers.running.contains(s.id) {
                HStack(spacing: 4) {
                    Circle().fill(servers.activity[s.id] == nil ? SwiftUI.Color.green : .orange).frame(width: 6, height: 6)
                    if let a = servers.activity[s.id] { Text(a).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                .help("\(s.name) 언어 서버: \(s.program)")
                .accessibilityLabel("\(s.name) 언어 서버 \(servers.activity[s.id] ?? "켜짐")")
            }
            if case .html = content, files.mode == .view {
                Toggle(isOn: $files.htmlScripts) { Label("스크립트", systemImage: "curlybraces") }
                    .toggleStyle(.button).controlSize(.small)
                    .help(files.htmlScripts ? "페이지 스크립트를 실행하고 있어요. 누르면 끕니다" : "페이지 스크립트는 꺼 두었어요 (모양만 보기). 누르면 실행합니다")
            }
            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            if content.modes.count > 1 {
                Picker("보기 방식", selection: $files.mode) {
                    ForEach(content.modes, id: \.self) { Text($0 == .source && !content.modes.contains(.view) ? "코드" : $0.title).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
        }
        .padding(.horizontal, 12).frame(height: 36)
    }

    private var detail: String {
        var parts: [String] = []
        switch content {
        case .code: if !code.language.isEmpty { parts.append(code.language) }
        case .markdown: parts.append("Markdown")
        case .html: parts.append("HTML")
        case .image(let img, _): if let s = ImageFileView.pixels(img) { parts.append("\(Int(s.width)) × \(Int(s.height))") }
        case .pdf(let doc): parts.append("PDF · \(doc.pageCount)쪽")
        case .binary: parts.append("바이너리")
        case .notice: break
        }
        parts.append(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
        return parts.joined(separator: " · ")
    }
}

/// 고치는 동안 디스크에서 파일이 바뀌었을 때 편집기 위에 띄운다
private struct ConflictBar: View {
    @ObservedObject var editor: CodeViewer

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text("고치는 동안 이 파일이 디스크에서 바뀌었어요 (Claude 등).").font(.callout)
            Spacer()
            Button("디스크 내용 불러오기") { editor.reloadFromDisk() }.help("고친 내용 대신 디스크 내용을 보여 줘요. ⌘Z 로 되돌릴 수 있어요")
            Button("내 것 유지") { editor.keepMine() }.help("고친 내용을 그대로 두고, 저장하면 디스크 내용을 덮어써요")
        }
        .controlSize(.small)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(SwiftUI.Color.orange.opacity(0.12))
        .overlay(alignment: .bottom) { Divider() }
    }
}

// MARK: - Markdown · 그림

private struct MarkdownFileView: View {
    let text: String
    let path: String

    var body: some View {
        ScrollView {
            MarkdownText(text: Markdown.plain(text), images: URL(fileURLWithPath: path).deletingLastPathComponent())
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(SwiftUI.Color(nsColor: Theme.foreground))
                .textSelection(.enabled)
                .frame(maxWidth: 900, alignment: .leading)
                .padding(20)
                .frame(maxWidth: .infinity)
        }
        .background(SwiftUI.Color(nsColor: Theme.background))
    }
}

/// 창보다 크면 줄여서, 작으면 원래 크기로 가운데에 보여 준다
private struct ImageFileView: View {
    let image: NSImage

    /// 화면 배율과 관계없는 실제 화소 수 (벡터 그림은 문서 크기)
    static func pixels(_ img: NSImage) -> NSSize? {
        let reps = img.representations.filter { $0.pixelsWide > 0 }
        guard let r = reps.max(by: { $0.pixelsWide < $1.pixelsWide }) else { return img.size }
        return NSSize(width: r.pixelsWide, height: r.pixelsHigh)
    }

    var body: some View {
        let s = Self.pixels(image) ?? image.size
        AnimatedImage(image: image)
            .aspectRatio(max(s.width, 1) / max(s.height, 1), contentMode: .fit)
            .frame(maxWidth: max(s.width, 1), maxHeight: max(s.height, 1))
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SwiftUI.Color(nsColor: Theme.background))
    }
}

/// 움직이는 GIF 도 재생되게 NSImageView 로 그린다
private struct AnimatedImage: NSViewRepresentable {
    let image: NSImage

    func makeNSView(context: Context) -> NSImageView {
        let v = NSImageView()
        v.imageScaling = .scaleProportionallyUpOrDown
        v.animates = true
        for axis in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            v.setContentCompressionResistancePriority(.init(1), for: axis)
            v.setContentHuggingPriority(.init(1), for: axis)
        }
        return v
    }
    func updateNSView(_ v: NSImageView, context: Context) { if v.image !== image { v.image = image } }
}

/// 파일 이름에 맞는 아이콘과 색
enum FileIcon {
    static func symbol(_ name: String) -> (String, SwiftUI.Color) {
        switch (name as NSString).pathExtension.lowercased() {
        case "md", "markdown", "txt", "rst": ("doc.text", .secondary)
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "tif", "tiff", "icns", "ico", "svg": ("photo", .purple)
        case "swift": ("swift", .orange)
        case "js", "mjs", "cjs", "jsx": ("chevron.left.forwardslash.chevron.right", .yellow)
        case "ts", "tsx", "py", "go", "rs", "java", "kt", "c", "h", "cpp", "cs", "rb", "php", "dart", "vue", "svelte", "sql": ("chevron.left.forwardslash.chevron.right", .blue)
        case "html", "css", "scss", "less", "xml": ("chevron.left.forwardslash.chevron.right", .orange)
        case "json", "jsonl", "yml", "yaml", "toml", "ini", "plist", "env", "conf", "lock": ("curlybraces", .green)
        case "sh", "zsh", "bash", "command": ("terminal", .green)
        case "zip", "gz", "tar", "dmg", "jar", "7z": ("doc.zipper", .secondary)
        case "pdf": ("doc.richtext", .red)
        default: ("doc", .secondary)
        }
    }
}

/// 파일 탭이 보이는 동안의 마우스 버튼과 단축키: 뒤로·앞으로(엄지 버튼, ⌘[ · ⌘]), 탭 닫기(가운데 버튼, ⌘W), 탭 이동(⌃Tab).
/// 마우스 드라이버(Logi Options+ 등)는 설정에 따라 엄지 버튼을 신호 그대로, 스와이프, ⌘[ 중 하나로 보내므로 셋 다 받는다
private struct FilePaneInput: NSViewRepresentable {
    let files: FileBrowser

    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ v: Catcher, context: Context) { v.files = files }
    static func dismantleNSView(_ v: Catcher, coordinator: ()) { v.stop() }

    final class Catcher: NSView {
        weak var files: FileBrowser?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            FileDiag.log("catcher \(window == nil ? "off" : "on") \(files.map { ($0.root as NSString).lastPathComponent } ?? "-")")
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown, .otherMouseDown, .otherMouseUp, .swipe, .keyDown]) { [weak self] e in
                guard let self, let w = self.window, e.window === w, w.attachedSheet == nil, let files = self.files else { return e }
                return self.handle(e, files, w) ? nil : e
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        /// 처리했으면 true (다른 곳으로 보내지 않는다)
        private func handle(_ e: NSEvent, _ files: FileBrowser, _ w: NSWindow) -> Bool {
            switch e.type {
            case .rightMouseDown, .leftMouseDown:
                // 메뉴가 뜨기 전에 오른쪽 클릭(control 클릭)한 트리 줄을 선택한다. 클릭은 그대로 흘려보낸다
                let menuClick = e.type == .rightMouseDown || e.modifierFlags.contains(.control)
                if menuClick, let root = w.contentView, let p = RowMarker.path(at: e.locationInWindow, in: root) { files.focused = p }
                return false
            case .otherMouseDown:
                if e.buttonNumber == 2, let p = files.hovered { files.close([p]); return true }
                guard e.buttonNumber == 3 || e.buttonNumber == 4 else { return false }
                files.go(e.buttonNumber == 3 ? -1 : 1)
            case .otherMouseUp:
                return e.buttonNumber == 3 || e.buttonNumber == 4
            case .swipe:
                guard e.deltaX != 0 else { return false }
                files.go(e.deltaX > 0 ? -1 : 1)
            case .keyDown:
                // 한글 입력 중에도 되도록 글자가 아니라 자판 위치로 본다
                switch (e.modifierFlags.intersection([.command, .shift, .option, .control]), e.keyCode) {
                case (.command, 33): files.go(-1)                        // ⌘[
                case (.command, 30): files.go(1)                         // ⌘]
                case (.command, 3) where files.findable: files.find.show()          // ⌘F (Markdown·PDF 보기)
                case (.command, 5) where files.findable: files.find.step(1)         // ⌘G
                case ([.command, .shift], 5) where files.findable: files.find.step(-1) // ⇧⌘G
                case (.control, 48): files.step(1)                       // ⌃Tab
                case ([.control, .shift], 48): files.step(-1)            // ⌃⇧Tab
                case (.command, 13):                                     // ⌘W. 열린 탭이 없으면 원래대로 창을 닫는다
                    // 누르고 있다가 창까지 닫히지 않게 반복 입력은 버린다
                    if e.isARepeat { return true }
                    guard let s = files.selected else { return false }
                    files.close([s])
                default: return false
                }
            default: return false
            }
            return true
        }
    }
}

/// 트리 줄 뒤에 까는 표시. 클릭은 받지 않고, 오른쪽 클릭한 자리가 어느 줄인지 찾는 데만 쓴다
private struct RowMarker: NSViewRepresentable {
    let path: String

    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ v: Marker, context: Context) { v.path = path }

    final class Marker: NSView {
        var path = ""
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    /// 창 좌표 p 에 있는 줄의 경로
    static func path(at p: NSPoint, in view: NSView) -> String? {
        if let m = view as? Marker, !m.isHiddenOrHasHiddenAncestor, m.bounds.contains(m.convert(p, from: nil)),
           m.visibleRect.contains(m.convert(p, from: nil)) { return m.path }
        for v in view.subviews { if let found = path(at: p, in: v) { return found } }
        return nil
    }
}

/// PDF 를 쪽을 이어 보여 준다. 창 너비에 맞추고, 확대·축소·글 선택·찾기(⌘F, PreviewFind)가 된다
private struct PDFFileView: NSViewRepresentable {
    let document: PDFDocument
    let find: PreviewFind

    func makeNSView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.displayMode = .singlePageContinuous
        v.displaysPageBreaks = true
        v.backgroundColor = .windowBackgroundColor
        v.document = document
        find.attach(pdf: v)
        find.refresh()
        return v
    }

    func updateNSView(_ v: PDFView, context: Context) {
        guard v.document !== document else { return }
        // 파일이 바뀌어 다시 읽었으면 보던 쪽을 지킨다
        let page = v.currentPage.flatMap { v.document?.index(for: $0) } ?? 0
        v.document = document
        if let p = document.page(at: min(page, max(document.pageCount - 1, 0))) { v.go(to: p) }
        find.refresh()
    }
}

/// Finder 의 "다음으로 열기": 이 파일을 열 수 있는 앱 목록. 기본 앱을 맨 위에 둔다
private struct OpenWithMenu: View {
    let path: String

    var body: some View {
        let url = URL(fileURLWithPath: path)
        let apps = Self.apps(for: url)
        Menu("다음으로 열기") {
            ForEach(Array(apps.enumerated()), id: \.element) { i, app in
                Button {
                    NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
                } label: {
                    Label { Text(Self.name(app) + (i == 0 ? " (기본)" : "") + (Self.isTerminal(app) ? " — 실행" : "")) } icon: { Image(nsImage: Self.icon(app)) }
                }
                if i == 0 && apps.count > 1 { Divider() }
            }
            if !apps.isEmpty { Divider() }
            Button("다른 앱…") { Self.choose(url) }
        }
    }

    private static func apps(for url: URL) -> [URL] {
        let all = NSWorkspace.shared.urlsForApplications(toOpen: url)
        guard let main = NSWorkspace.shared.urlForApplication(toOpen: url) else { return all }
        var seen = Set<String>([main.path])
        // 같은 앱이 여러 곳에 깔려 있으면 이름이 겹쳐 보이므로 하나만 남긴다
        var names = Set<String>([name(main)])
        return [main] + all.filter { seen.insert($0.path).inserted && names.insert(name($0)).inserted }
            .sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }
    }

    static func defaultApp(_ path: String) -> URL? { NSWorkspace.shared.urlForApplication(toOpen: URL(fileURLWithPath: path)) }

    /// 파일을 열면 실행해 버리는 앱 (터미널)
    static func isTerminal(_ app: URL) -> Bool {
        let id = Bundle(url: app)?.bundleIdentifier ?? ""
        return ["com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty", "net.kovidgoyal.kitty", "io.alacritty"].contains(id)
    }

    static func name(_ app: URL) -> String { FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "") }

    private static func icon(_ app: URL) -> NSImage {
        let i = NSWorkspace.shared.icon(forFile: app.path)
        i.size = NSSize(width: 16, height: 16)
        return i
    }

    /// 목록에 없는 앱을 골라 연다
    private static func choose(_ url: URL) {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.prompt = "열기"
        panel.message = "‘\(url.lastPathComponent)’ 을 열 앱을 고르세요"
        guard panel.runModal() == .OK, let app = panel.url else { return }
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// 설치된 VS Code 로 폴더를 연다
enum VSCode {
    static var app: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.VSCode")
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.VSCodeInsiders")
    }
    static func open(_ path: String) {
        guard let app else { return }
        NSWorkspace.shared.open([URL(fileURLWithPath: path)], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }
}
