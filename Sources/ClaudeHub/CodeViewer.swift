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
    @Published private(set) var error: String?
    private(set) var ready = false
    private var wanted: (path: String, text: String)?

    private override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(EditorFiles(), forURLScheme: Self.scheme)
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        config.userContentController.add(self, name: "hub")
        web.navigationDelegate = self
        web.setValue(false, forKey: "drawsBackground")
        // 시험 인스턴스는 다른 창에 가려진 채로 찍으므로, 가려져도 계속 그리게 한다
        let keepDrawing = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        if Paths.isTest, web.responds(to: keepDrawing) { web.setValue(false, forKey: "windowOcclusionDetectionEnabled") }
        load()
    }

    private func load() {
        ready = false
        web.load(URLRequest(url: URL(string: Self.scheme + "://app/index.html")!))
    }

    func show(path: String, text: String) {
        wanted = (path, text)
        push()
    }

    private func push() {
        guard ready, let w = wanted else { return }
        Task {
            let r = try? await web.callAsyncJavaScript("return show(path, text)", arguments: ["path": w.path, "text": w.text], contentWorld: .page)
            if wanted?.path == w.path { language = r as? String ?? "" }
        }
    }
}

extension CodeViewer: WKScriptMessageHandler, WKNavigationDelegate {
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let o = m.body as? [String: Any] else { return }
        if o["ready"] != nil { ready = true; error = nil; push() } else if let e = o["error"] as? String { error = e }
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

    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ v: NSView, context: Context) {
        let web = CodeViewer.shared.web
        if web.superview !== v {
            web.frame = v.bounds
            web.autoresizingMask = [.width, .height]
            v.addSubview(web)
        }
        CodeViewer.shared.show(path: path, text: text)
    }
    static func dismantleNSView(_ v: NSView, coordinator: ()) {
        v.subviews.forEach { $0.removeFromSuperview() }
    }
}
