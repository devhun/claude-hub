import SwiftUI

/// 세션 화면의 파일 탭. 왼쪽: 세션을 연 폴더의 파일 트리, 오른쪽: 고른 파일의 내용 (보기 전용)
struct SessionFilePane: View {
    @ObservedObject var files: FileBrowser

    var body: some View {
        RatioSplit(fraction: 0.24, minLeft: 200, minRight: 420) { tree } right: { viewer }
            .onAppear { files.appear() }
            .onDisappear { files.disappear() }
    }

    // MARK: 트리

    private var tree: some View {
        VStack(spacing: 0) {
            HStack {
                Text((files.root as NSString).lastPathComponent).font(.headline).lineLimit(1).help(files.root)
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
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(files.rows, id: \.node.id) { row in line(row.node, row.level) }
                    }
                    .padding(6)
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
        .background(n.path == files.selected ? SwiftUI.Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        .onTapGesture { if n.isDirectory { files.toggle(n.path) } else { files.select(n.path) } }
        .contextMenu {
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

    @ViewBuilder private var viewer: some View {
        if let (path, content) = files.shown {
            VStack(spacing: 0) {
                FileHeader(files: files, title: relative(path), content: content)
                Divider()
                body(of: content, path: path)
            }
        } else {
            center(files.selected == nil ? "왼쪽에서 파일을 고르세요" : "읽는 중…")
        }
    }

    @ViewBuilder private func body(of content: FileContent, path: String) -> some View {
        switch content {
        case .code(let s): code(path, s)
        case .markdown(let s):
            if files.source { code(path, s) } else { MarkdownFileView(text: s, path: path).id(path) }
        case .image(let img, let s):
            if files.source, let s { code(path, s) } else { ImageFileView(image: img) }
        case .notice(let s): center(s)
        }
    }

    @ViewBuilder private func code(_ path: String, _ text: String) -> some View {
        if CodeViewer.available {
            CodeView(path: path, text: text).background(SwiftUI.Color(nsColor: Theme.background))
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

/// 파일 경로, 종류·크기, 보기/원문 전환
private struct FileHeader: View {
    @ObservedObject var files: FileBrowser
    @ObservedObject private var code = CodeViewer.shared
    let title: String
    let content: FileContent

    var body: some View {
        HStack(spacing: 10) {
            Text(title).font(.callout).lineLimit(1).truncationMode(.head).textSelection(.enabled)
            Spacer()
            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            if content.hasSource {
                Picker("보기 방식", selection: $files.source) {
                    Text("보기").tag(false)
                    Text("원문").tag(true)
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
        case .image(let img, _): if let s = ImageFileView.pixels(img) { parts.append("\(Int(s.width)) × \(Int(s.height))") }
        case .notice: break
        }
        parts.append(ByteCountFormatter.string(fromByteCount: Int64(files.size), countStyle: .file))
        return parts.joined(separator: " · ")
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
