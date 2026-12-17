import AppKit
import PDFKit
import SwiftUI
import WebKit
import UniformTypeIdentifiers

/// 파일 탭 Markdown·HTML·PDF 보기의 찾기 (⌘F). 코드·원문은 편집기에 찾기가 따로 있다.
/// 찾은 곳을 모두 칠하고, 지금 곳으로 옮겨 "3/12" 처럼 보여 준다. 대소문자는 가리지 않는다
@MainActor
final class PreviewFind: ObservableObject {
    @Published var open = false
    @Published var query = ""
    /// 찾은 수와 지금 위치 (1 부터, 없으면 0)
    @Published private(set) var total = 0
    @Published private(set) var index = 0
    /// 찾기 칸에 포커스를 다시 줄 때 올린다
    @Published private(set) var focusTick = 0

    private weak var web: WKWebView?
    /// 찾기 스크립트가 도는 곳: Markdown 보기는 페이지, HTML 미리보기는 앱 전용 공간 (페이지 스크립트를 꺼도 돈다)
    private var world = WKContentWorld.page
    private weak var pdf: PDFView?
    private var hits: [PDFSelection] = []
    private var pending: DispatchWorkItem?

    func attach(web: WKWebView, world: WKContentWorld = .page) { self.web = web; self.world = world; pdf = nil; hits = [] }

    /// 번들의 find.js (HTML 미리보기에 넣는다)
    static let script: String? = MarkdownWebView.folder.flatMap { try? String(contentsOf: $0.appendingPathComponent("find.js"), encoding: .utf8) }
    func attach(pdf: PDFView) { self.pdf = pdf; web = nil; hits = [] }
    func detach(_ v: NSView) {
        if web === v { web = nil }
        if pdf === v { pdf = nil; hits = [] }
    }

    func show() {
        open = true
        focusTick += 1
        if !query.isEmpty { search(scroll: true) }
    }

    func close() {
        open = false
        pending?.cancel()
        clear()
        total = 0; index = 0
    }

    /// 칸에 친 글이 바뀌었다 (타자 중에는 조금 기다렸다 찾는다)
    func queryChanged() {
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.search(scroll: true) }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: w)
    }

    /// 보던 파일 내용이 바뀌었거나 다른 파일로 넘어갔을 때. 열려 있으면 다시 찾되 자리는 옮기지 않는다
    func refresh() {
        guard open, !query.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in self?.search(scroll: false) }
    }

    func search(scroll: Bool) {
        let q = query
        if let web {
            web.callAsyncJavaScript("return hubFind(q, scroll, keep)", arguments: ["q": q, "scroll": scroll, "keep": scroll ? 0 : index],
                                    in: nil, in: world) { [weak self] r in self?.take(r) }
        } else if let pdf, let doc = pdf.document {
            hits = q.isEmpty ? [] : doc.findString(q, withOptions: [.caseInsensitive])
            total = hits.count
            index = total == 0 ? 0 : scroll ? 1 : min(max(index, 1), total)
            showHit(scroll: scroll)
        } else {
            total = 0; index = 0
        }
    }

    /// 다음(1)·이전(-1). 끝에서는 처음으로 돌아간다
    func step(_ d: Int) {
        if !open { show(); return }
        guard total > 0 || web != nil else { return }
        if let web {
            web.callAsyncJavaScript("return hubFindStep(d)", arguments: ["d": d], in: nil, in: world) { [weak self] r in self?.take(r) }
        } else {
            index = (index - 1 + d + total) % total + 1
            showHit(scroll: true)
        }
    }

    /// 찾은 곳을 모두 칠하고 지금 곳은 주황으로 (Markdown·HTML 과 같은 색)
    private func showHit(scroll: Bool) {
        guard let pdf else { return }
        // 같은 선택의 색만 바꾸면 PDFKit 이 다시 그리지 않으므로 매번 새로 만들어 넘긴다
        let painted = hits.enumerated().compactMap { i, h -> PDFSelection? in
            guard let c = h.copy() as? PDFSelection else { return nil }
            c.color = i == index - 1 ? NSColor(red: 1, green: 0.59, blue: 0.2, alpha: 0.85) : NSColor.systemYellow.withAlphaComponent(0.45)
            return c
        }
        pdf.highlightedSelections = painted.isEmpty ? nil : painted
        if scroll, index > 0, index <= hits.count { pdf.go(to: hits[index - 1]) }
    }

    private func clear() {
        web?.callAsyncJavaScript("hubFindClear()", arguments: [:], in: nil, in: world, completionHandler: nil)
        if let pdf { pdf.highlightedSelections = nil; pdf.clearSelection() }
        hits = []
    }

    private func take(_ r: Result<Any, Error>) {
        guard case .success(let v) = r, let d = v as? [String: Any] else { return }
        total = (d["total"] as? NSNumber)?.intValue ?? 0
        index = (d["index"] as? NSNumber)?.intValue ?? 0
    }
}

/// 보기 오른쪽 위에 뜨는 찾기 칸
struct PreviewFindBar: View {
    @ObservedObject var find: PreviewFind
    @FocusState private var focused: Bool

    var body: some View {
        if find.open {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("찾기", text: $find.query)
                    .textFieldStyle(.plain).frame(width: 180)
                    .focused($focused)
                    .onSubmit { find.step(NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? -1 : 1); focused = true }
                    .onExitCommand { find.close() }
                    .onChange(of: find.query) { _ in find.queryChanged() }
                Text(find.query.isEmpty ? "" : find.total == 0 ? "없음" : "\(find.index)/\(find.total)")
                    .font(.caption.monospacedDigit()).foregroundStyle(find.total == 0 ? .red : .secondary)
                    .frame(minWidth: 44, alignment: .trailing)
                Divider().frame(height: 14)
                Button { find.step(-1) } label: { Image(systemName: "chevron.up") }
                    .help("이전 (⇧⏎ · ⇧⌘G)").disabled(find.total == 0).accessibilityLabel("이전 찾기")
                Button { find.step(1) } label: { Image(systemName: "chevron.down") }
                    .help("다음 (⏎ · ⌘G)").disabled(find.total == 0).accessibilityLabel("다음 찾기")
                Button { find.close() } label: { Image(systemName: "xmark") }
                    .help("닫기 (esc)").accessibilityLabel("찾기 닫기")
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 10).padding(.vertical, 6)
            // 흰 문서 위에서도 글자가 보이게 불투명한 창 배경을 쓴다
            .background(SwiftUI.Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(SwiftUI.Color.primary.opacity(0.12)))
            .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
            .padding(.top, 10).padding(.trailing, 22)
            .onAppear { focused = true }
            .onChange(of: find.focusTick) { _ in focused = true }
        }
    }
}

/// 파일 탭의 HTML 미리보기. 옆의 CSS·그림도 읽는다 (세션 폴더 안, 바깥 파일이면 그 폴더).
/// 앱이 읽어 둔 글을 UTF-8 로 넘겨 <meta charset> 이 없는 조각 파일도 한글이 깨지지 않게 한다.
/// 페이지 스크립트는 기본으로 끄고, 링크는 브라우저(인터넷) 또는 파일 탭(이 Mac 의 파일)으로 연다
struct HTMLFileView: NSViewRepresentable {
    let path: String
    let text: String
    let root: String
    let scripts: Bool
    let files: FileBrowser

    fileprivate static let scheme = "claudehub-html"

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = scripts
        config.setURLSchemeHandler(context.coordinator.server, forURLScheme: Self.scheme)
        // 찾기 스크립트는 페이지와 떨어진 곳에서 돈다 (페이지 스크립트를 꺼도 되고, 페이지가 건드리지 못한다)
        if let s = PreviewFind.script {
            config.userContentController.addUserScript(WKUserScript(source: s, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        }
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        context.coordinator.files = files
        files.find.attach(web: web, world: .defaultClient)
        load(web, context.coordinator)
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        context.coordinator.files = files
        if context.coordinator.path != path || context.coordinator.text != text { load(web, context.coordinator) }
    }

    static func dismantleNSView(_ web: WKWebView, coordinator: Coordinator) {
        coordinator.files?.find.detach(web)
    }

    /// claudehub-html://file/<절대 경로>
    fileprivate static func url(_ path: String) -> URL {
        var c = URLComponents()
        c.scheme = scheme
        c.host = "file"
        c.path = path
        return c.url!
    }

    private func load(_ web: WKWebView, _ c: Coordinator) {
        let file = URL(fileURLWithPath: path).standardizedFileURL.path
        // 같은 파일을 다시 읽으면(내용이 바뀜) 보던 자리를 지킨다
        let keep = c.path == path
        c.path = path
        c.text = text
        c.file = file
        let inRoot = file.hasPrefix(URL(fileURLWithPath: root).standardizedFileURL.path + "/")
        c.server.set(page: file, html: Data(text.utf8),
                     folder: inRoot ? URL(fileURLWithPath: root).standardizedFileURL.path : (file as NSString).deletingLastPathComponent)
        let go = { web.load(URLRequest(url: Self.url(file))) }
        guard keep else { c.scroll = nil; go(); return }
        web.evaluateJavaScript("[scrollX, scrollY]", in: nil, in: .defaultClient) { r in
            if case .success(let v) = r, let a = v as? [NSNumber], a.count == 2 { c.scroll = (a[0].doubleValue, a[1].doubleValue) }
            go()
        }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        weak var files: FileBrowser?
        let server = HTMLFiles()
        var path = "", text = ""
        var file = ""
        var scroll: (Double, Double)?

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url else { return decisionHandler(.cancel) }
            // iframe 은 그대로 둔다 (읽을 수 있는 파일은 HTMLFiles 가 막는다)
            if action.targetFrame?.isMainFrame == false { return decisionHandler(.allow) }
            let local = url.scheme == HTMLFileView.scheme && url.host == "file"
            if local, url.path == file { return decisionHandler(.allow) }    // 처음 열기·#제목 이동
            decisionHandler(.cancel)
            // 사용자가 누른 링크만 연다 (스크립트가 옮겨 가는 것은 막기만 한다)
            guard action.navigationType == .linkActivated else { return }
            if local || url.isFileURL {
                files?.openLink(url.path, anchor: url.fragment ?? "")
            } else if ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                NSWorkspace.shared.open(url)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if let (x, y) = scroll { webView.evaluateJavaScript("scrollTo(\(x), \(y))", in: nil, in: .defaultClient) { _ in } }
            scroll = nil
            files?.find.refresh()
        }

        /// 메모리가 모자라 웹 화면이 꺼지면 다시 띄운다
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }
    }
}

/// HTML 미리보기의 파일 공급: 그 문서는 앱이 읽은 글(UTF-8)로, 나머지(CSS·그림 등)는 허용한 폴더 안의 파일만 준다
final class HTMLFiles: NSObject, WKURLSchemeHandler {
    private let lock = NSLock()
    private var page = "", html = Data(), folder = "/nonexistent"

    func set(page: String, html: Data, folder: String) {
        lock.lock(); defer { lock.unlock() }
        self.page = page; self.html = html; self.folder = folder
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, url.host == "file" else { return fail(task) }
        let path = URL(fileURLWithPath: url.path).standardizedFileURL.path
        lock.lock(); let (page, html, folder) = (self.page, self.html, self.folder); lock.unlock()
        let data: Data, type: String
        if path == page {
            data = html
            type = "text/html; charset=utf-8"
        } else {
            // 허용한 폴더 밖은 주지 않는다 (링크로 건너뛰는 것도 막음)
            let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            let base = URL(fileURLWithPath: folder).resolvingSymlinksInPath().path
            guard real.hasPrefix(base + "/"), let d = try? Data(contentsOf: URL(fileURLWithPath: real)) else { return fail(task) }
            data = d
            let ext = (real as NSString).pathExtension
            type = UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
        }
        task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                        headerFields: ["Content-Type": type, "Content-Length": String(data.count)])!)
        task.didReceive(data)
        task.didFinish()
    }

    private func fail(_ task: WKURLSchemeTask) { task.didFailWithError(URLError(.fileDoesNotExist)) }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}
