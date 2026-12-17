import AppKit
import SwiftUI
import WebKit

/// 파일 탭의 Markdown 보기: 앱에 넣어 둔 markdown-it·GitHub CSS 로 GitHub 의 README 와 같은 모양으로 그린다.
/// 섞인 HTML 은 DOMPurify 로 걸러 스크립트 등은 실행하지 않는다. 인터넷 그림(배지 등)은 받고,
/// 이 Mac 의 그림은 앱이 그림 파일만 골라 넘겨준다. 링크는 브라우저(인터넷) 또는 파일 탭(상대 경로)으로 연다
struct MarkdownWebView: NSViewRepresentable {
    let text: String
    let path: String
    @ObservedObject var files: FileBrowser

    /// 번들 없이 실행하면(swift run) 없다
    nonisolated static let folder: URL? = Bundle.main.resourceURL?.appendingPathComponent("markdown")
    static var available: Bool { folder.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent("index.html").path) } ?? false }
    fileprivate static let scheme = "claudehub-md"
    /// 지금 보이는 Markdown 화면 (시험용 제어 명령이 쓴다)
    @MainActor static weak var current: WKWebView?

    func makeCoordinator() -> Coordinator { Coordinator(files: files) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(MarkdownFiles(), forURLScheme: Self.scheme)
        config.userContentController.add(WeakHandler(context.coordinator), name: "md")
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.setValue(false, forKey: "drawsBackground")
        // 시험 인스턴스는 다른 창에 가려진 채로 찍으므로, 가려져도 계속 그리게 한다
        let keepDrawing = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        if Paths.isTest, web.responds(to: keepDrawing) { web.setValue(false, forKey: "windowOcclusionDetectionEnabled") }
        context.coordinator.web = web
        Self.current = web
        files.find.attach(web: web)
        web.load(URLRequest(url: URL(string: Self.scheme + "://app/index.html")!))
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        context.coordinator.files = files
        context.coordinator.show(text: text, path: path)
    }

    static func dismantleNSView(_ web: WKWebView, coordinator: Coordinator) {
        coordinator.files?.find.detach(web)
        web.configuration.userContentController.removeScriptMessageHandler(forName: "md")
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        weak var web: WKWebView?
        weak var files: FileBrowser?
        private var ready = false
        private var wanted: (text: String, path: String)?
        private var shown: (text: String, path: String)?

        init(files: FileBrowser) { self.files = files }

        func show(text: String, path: String) {
            wanted = (text, path)
            push()
        }

        private func push() {
            guard ready, let w = wanted, let web, shown?.text != w.text || shown?.path != w.path else { return }
            let keep = shown?.path == w.path
            shown = w
            // 다른 Markdown 의 #제목 링크로 왔으면 그 제목으로 옮긴다
            let anchor = files?.takeAnchor(for: w.path) ?? ""
            web.callAsyncJavaScript("render(text, path, anchor, keep)",
                                    arguments: ["text": w.text, "path": w.path, "anchor": anchor, "keep": keep],
                                    in: nil, in: .page, completionHandler: nil)
            // 찾기 칸이 열려 있으면 다시 그린 글에서 다시 찾는다
            files?.find.refresh()
        }

        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let m = message.body as? [String: Any] else { return }
            if m["ready"] != nil {
                ready = true
                push()
            } else if let s = m["open"] as? String, let url = URL(string: s), ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                NSWorkspace.shared.open(url)
            } else if let p = m["file"] as? String {
                files?.openLink(p, anchor: m["anchor"] as? String ?? "")
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            // 페이지 이동은 앱의 index.html 만. 링크는 위의 메시지로 받는다
            decisionHandler(action.request.url?.scheme == MarkdownWebView.scheme && action.targetFrame?.isMainFrame != false ? .allow : .cancel)
        }

        /// 메모리가 모자라 웹 화면이 꺼지면 다시 띄운다
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            ready = false
            shown = nil
            webView.load(URLRequest(url: URL(string: MarkdownWebView.scheme + "://app/index.html")!))
        }
    }
}

/// 메시지 받는 쪽을 약하게 잡는다 (웹 화면 설정이 받는 쪽을 강하게 잡아 서로 놓지 못하는 것을 막음)
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ t: WKScriptMessageHandler) { target = t }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        target?.userContentController(c, didReceive: m)
    }
}

/// claudehub-md://app/<경로> → 번들의 markdown 폴더, claudehub-md://file/<절대 경로> → 이 Mac 의 그림 파일 (그림만)
private final class MarkdownFiles: NSObject, WKURLSchemeHandler {
    private static let types = [
        "html": "text/html", "js": "text/javascript", "css": "text/css",
        "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "svg": "image/svg+xml",
        "webp": "image/webp", "bmp": "image/bmp", "ico": "image/x-icon", "avif": "image/avif",
        "tif": "image/tiff", "tiff": "image/tiff", "heic": "image/heic", "mp4": "video/mp4", "mov": "video/quicktime", "webm": "video/webm",
    ]
    private static let pictures: Set<String> = ["png", "jpg", "jpeg", "gif", "svg", "webp", "bmp", "ico", "avif", "tif", "tiff", "heic", "mp4", "mov", "webm"]

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return fail(task) }
        let ext = url.pathExtension.lowercased()
        let file: URL
        switch url.host {
        case "app":
            guard let root = MarkdownWebView.folder, !url.path.contains("..") else { return fail(task) }
            file = root.appendingPathComponent(String(url.path.dropFirst()))
        case "file":
            // 문서가 가리키는 그림만 읽어 준다 (다른 종류의 파일은 웹 화면에 넘기지 않음)
            guard Self.pictures.contains(ext) else { return fail(task) }
            file = URL(fileURLWithPath: url.path).resolvingSymlinksInPath()
            guard Self.pictures.contains(file.pathExtension.lowercased()) else { return fail(task) }
        default: return fail(task)
        }
        guard let data = try? Data(contentsOf: file) else { return fail(task) }
        let type = Self.types[ext] ?? "application/octet-stream"
        task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                        headerFields: ["Content-Type": type + (type.hasPrefix("text") ? "; charset=utf-8" : ""),
                                                       "Content-Length": String(data.count)])!)
        task.didReceive(data)
        task.didFinish()
    }

    private func fail(_ task: WKURLSchemeTask) { task.didFailWithError(URLError(.fileDoesNotExist)) }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}
