import AppKit
import SwiftUI
import WebKit

/// 코드 보기: 앱에 넣어 둔 Monaco 편집기(VS Code 의 편집기 부분)를 웹 화면 하나에 띄운다.
/// 화면은 한 번에 하나만 보이므로 모든 세션이 같이 쓰고, 파일 탭을 처음 열 때 만든다.
/// 파일은 앱 번들에서만 읽고 밖으로는 아무것도 요청하지 않는다
@MainActor
final class CodeViewer: NSObject, ObservableObject {
    static let shared = CodeViewer()
    /// 번들 없이 실행하면(swift run) 없다
    nonisolated static let folder: URL? = Bundle.main.resourceURL?.appendingPathComponent("editor")
    static var available: Bool { folder.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent("monaco/VERSION").path) } ?? false }

    private static let scheme = "claudehub-editor"
    let web: WKWebView
    @Published private(set) var language = ""
    /// 지금 보는 파일의 언어를 맡을 서버 (설치 전이어도 있다)
    @Published private(set) var server: LanguageServer?
    private var languageID = ""
    @Published private(set) var error: String?
    private(set) var ready = false
    private var wanted: (path: String, text: String, target: FileTarget?)?
    private var revealed: UUID?
    /// 지금 편집기를 쓰는 파일 탭
    private weak var files: FileBrowser?
    private weak var projectOwner: FileBrowser?
    private var whenReady: (() -> Void)?

    private override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(EditorFiles(), forURLScheme: Self.scheme)
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        config.userContentController.add(self, name: "hub")
        config.userContentController.add(self, name: "lsp")
        config.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "read")
        web.navigationDelegate = self
        web.setValue(false, forKey: "drawsBackground")
        // 시험 인스턴스는 다른 창에 가려진 채로 찍으므로, 가려져도 계속 그리게 한다
        let keepDrawing = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        if Paths.isTest, web.responds(to: keepDrawing) { web.setValue(false, forKey: "windowOcclusionDetectionEnabled") }
        load()
    }

    private func load() {
        ready = false
        projectOwner?.forgetProject()
        // 편집기 화면이 다시 뜨면 서버와의 대화도 처음부터 한다
        LanguageServers.shared.stopAll()
        projectOwner = nil
        web.load(URLRequest(url: URL(string: Self.scheme + "://app/index.html")!))
    }

    func show(path: String, text: String, target: FileTarget?, in files: FileBrowser) {
        self.files = files
        if let w = wanted, w.path == path, w.text == text, w.target == target { return }
        wanted = (path, text, target?.path == path ? target : nil)
        push()
    }

    private func push() {
        guard ready, let w = wanted else { return }
        // 같은 자리로는 한 번만 옮긴다 (내용이 바뀌어 다시 보여 줄 때는 보던 곳을 지킨다)
        var at: [Int] = []
        if let t = w.target, t.id != revealed { revealed = t.id; at = [t.line, t.column] }
        Task {
            let r = try? await web.callAsyncJavaScript("return show(path, text, at)", arguments: ["path": w.path, "text": w.text, "at": at], contentWorld: .page)
            guard wanted?.path == w.path, let names = r as? [String], names.count == 2 else { return }
            languageID = names[0]
            language = names[1]
            server = LanguageServer.find(language: names[0])
            reattach()
        }
    }
}

extension CodeViewer {
    /// 보는 파일을 언어 서버에 맡긴다 (서버를 새로 설치했을 때도)
    func reattach() {
        guard ready, let w = wanted, let files else { return }
        let info = server.flatMap { LanguageServers.shared.attach($0, language: languageID, path: w.path, top: files.root) }
        if server == nil { LanguageServers.shared.detach() }
        call("attach(info)", ["info": info ?? NSNull()])
    }
    func receive(_ key: String, _ json: String) { call("lspReceive(key, json)", ["key": key, "json": json]) }
    func serverClosed(_ key: String) { call("lspClosed(key)", ["key": key]) }
    /// 디스크에서 바뀐 파일을 언어 서버에 알린다
    func filesChanged(_ paths: [String]) {
        guard ready, !LanguageServers.shared.running.isEmpty else { return }
        call("filesChanged(list)", ["list": paths.prefix(200).map { ["path": $0, "type": FileManager.default.fileExists(atPath: $0) ? 2 : 3] as [String: Any] }])
    }
    private func call(_ js: String, _ args: [String: Any]) { web.callAsyncJavaScript(js, arguments: args, in: nil, in: .page) }

    /// TypeScript 분석기에 프로젝트 파일을 넣는다. 다른 세션의 프로젝트가 들어 있었으면 비우고 새로 넣는다
    func setProject(_ p: ScriptProject, owner: FileBrowser, changed: [String: String], removed: [String], fresh: Bool) {
        // 아직 편집기가 뜨는 중이면 다 뜬 뒤에 넣는다
        guard ready else {
            whenReady = { [weak self, weak owner] in if let owner { self?.setProject(p, owner: owner, changed: changed, removed: removed, fresh: fresh) } }
            return
        }
        if let o = projectOwner, o !== owner { o.forgetProject() }
        projectOwner = owner
        guard fresh || !changed.isEmpty || !removed.isEmpty else { return }
        web.callAsyncJavaScript("setProject(root, options, changed, removed, fresh)", arguments: [
            "root": p.root, "options": p.options, "changed": changed, "removed": removed, "fresh": fresh,
        ], in: nil, in: .page)
    }
}

extension CodeViewer: WKScriptMessageHandlerWithReply {
    /// 미리보기 창에 띄울 다른 파일의 내용
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        guard let path = m.body as? String, (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]))
            .map({ $0.isRegularFile == true && $0.fileSize ?? 0 < 5 << 20 }) == true else { replyHandler(nil, "읽을 수 없는 파일"); return }
        replyHandler(FileManager.default.contents(atPath: path).flatMap(FileBrowser.decode), nil)
    }
}

extension CodeViewer: WKScriptMessageHandler, WKNavigationDelegate {
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let o = m.body as? [String: Any] else { return }
        if m.name == "lsp" {
            guard let key = o["key"] as? String else { return }
            if let json = o["json"] as? String { LanguageServers.shared.send(key, json) }
            else if let a = o["activity"] as? String { LanguageServers.shared.setActivity(key, a.isEmpty ? nil : a) }
            return
        }
        if o["ready"] != nil { 
            ready = true; error = nil; push()
            // 웹 화면이 다시 뜬 것이면 프로젝트도 다시 넣는다
            if let w = whenReady { whenReady = nil; w() } else { files?.refresh() }
        } 
        else if let e = o["error"] as? String { error = e }
        else if let p = o["open"] as? String, let at = o["at"] as? [Int], at.count == 2 {
            let from = o["from"] as? [Int] ?? []
            files?.jump(to: p, line: at[0], column: at[1], from: from.count == 2 ? (from[0], from[1]) : nil)
        }
    }

    /// 편집기 화면 밖으로는 이동하지 않는다. 코드 안의 링크(⌘클릭)는 브라우저로 연다
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url, url.scheme != Self.scheme else { decisionHandler(.allow); return }
        if action.navigationType == .linkActivated, ["http", "https"].contains(url.scheme ?? "") { NSWorkspace.shared.open(url) }
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, didFail n: WKNavigation!, withError e: Error) { error = e.localizedDescription }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { error = e.localizedDescription }

    /// 메모리가 모자라 웹 화면이 꺼지면 다시 띄우고 보던 파일을 다시 넣는다
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { load() }
}

/// claudehub-editor://app/<경로> → 번들의 editor 폴더
private final class EditorFiles: NSObject, WKURLSchemeHandler {
    private static let types = ["html": "text/html", "js": "text/javascript", "css": "text/css", "ttf": "font/ttf", "svg": "image/svg+xml"]

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let root = CodeViewer.folder, !url.path.contains(".."),
              let data = try? Data(contentsOf: root.appendingPathComponent(String(url.path.dropFirst()))) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let type = Self.types[url.pathExtension] ?? "application/octet-stream"
        task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                        headerFields: ["Content-Type": type + "; charset=utf-8", "Content-Length": String(data.count)])!)
        task.didReceive(data)
        task.didFinish()
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

/// 같이 쓰는 편집기 화면을 지금 보이는 자리에 끼운다
struct CodeView: NSViewRepresentable {
    let path: String
    let text: String
    @ObservedObject var files: FileBrowser

    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ v: NSView, context: Context) {
        let web = CodeViewer.shared.web
        if web.superview !== v {
            web.frame = v.bounds
            web.autoresizingMask = [.width, .height]
            v.addSubview(web)
        }
        CodeViewer.shared.show(path: path, text: text, target: files.target, in: files)
    }
    static func dismantleNSView(_ v: NSView, coordinator: ()) {
        v.subviews.forEach { $0.removeFromSuperview() }
    }
}
