// GitHub Release 기반 업데이트.
//
// api.github.com 은 비인증 요청이 IP당 시간당 60회로 제한되므로 사용하지 않는다.
// 대신 https://github.com/<repo>/releases/latest 에 HEAD 요청을 보내
// 302 리다이렉트의 Location(/releases/tag/<tag>)에서 최신 태그를 읽는다.
// 에셋도 github.com/<repo>/releases/download/<tag>/<name> 으로 직접 받는다.
//
// 설치는 항상 사용자가 고른다. 앱을 다시 시작하면 실행 중인 claude 가 모두 꺼지므로
// 작업 중에 저절로 재시작되면 안 된다.

import AppKit
import CryptoKit

enum UpdateError: LocalizedError {
    case unexpectedRedirect(String)
    case http(Int, String)
    case checksumNotFound(String)
    case checksumMismatch
    case invalidBundle
    case notInstallable(String)

    var errorDescription: String? {
        switch self {
        case .unexpectedRedirect(let l): return "최신 릴리즈 정보를 읽지 못했습니다 (\(l))"
        case .http(let code, let url): return "HTTP \(code): \(url)"
        case .checksumNotFound(let name): return "checksums.txt 에 \(name) 항목이 없습니다"
        case .checksumMismatch: return "다운로드한 파일의 체크섬이 일치하지 않습니다"
        case .invalidBundle: return "다운로드한 앱 번들이 올바르지 않습니다"
        case .notInstallable(let why): return why
        }
    }
}

/// 릴리즈 확인·다운로드·교체 (네트워크 호출은 백그라운드 큐에서)
final class Updater: NSObject, URLSessionTaskDelegate {
    static let repo = "devhun/claude-hub"
    static let appName = "Claude Hub.app"

    /// 리다이렉트를 따라가지 않는 세션 (Location 헤더를 직접 읽기 위함)
    private lazy var noRedirectSession = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)
    private let session = URLSession(configuration: .ephemeral)

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    static var releasesPageURL: URL { URL(string: "https://github.com/\(repo)/releases/latest")! }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    // MARK: 버전 확인

    /// 최신 릴리즈 태그 (예: "v1.2.0")
    func fetchLatestTag() throws -> String {
        var req = URLRequest(url: Self.releasesPageURL, timeoutInterval: 30)
        req.httpMethod = "HEAD"
        req.setValue("ClaudeHub/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        let (_, response) = try sync(noRedirectSession, req)
        let location = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Location") ?? ""
        guard let range = location.range(of: "/releases/tag/") else {
            throw UpdateError.unexpectedRedirect(location)
        }
        return String(location[range.upperBound...])
    }

    /// "v1.2.3" / "1.2.3" → [1,2,3]. 형식이 다르면(개발 빌드 "0.0.0-dev" 등) nil
    static func parseVersion(_ v: String) -> [Int]? {
        let s = v.hasPrefix("v") ? String(v.dropFirst()) : v
        let parts = s.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 3, !parts.contains(where: { $0 == nil }) else { return nil }
        return parts.map { $0! }
    }

    static func isNewer(_ latest: String, than current: String) -> Bool {
        guard let l = parseVersion(latest) else { return false }
        // 개발 빌드는 어떤 릴리즈보다 오래된 것으로 본다
        guard let c = parseVersion(current) else { return true }
        return c.lexicographicallyPrecedes(l)
    }

    var isDevBuild: Bool { Self.parseVersion(currentVersion) == nil }

    // MARK: 설치 가능 여부

    /// 앱 번들로 실행 중이고, 앱이 들어 있는 폴더에 쓸 수 있어야 교체 가능
    func installBlocker() -> String? {
        guard Bundle.main.bundlePath.hasSuffix(".app") else {
            return "앱 번들로 실행 중이 아니어서 교체할 수 없습니다"
        }
        let parent = (Bundle.main.bundlePath as NSString).deletingLastPathComponent
        if !FileManager.default.isWritableFile(atPath: parent) {
            return "\(parent) 에 쓰기 권한이 없어 자동으로 교체할 수 없습니다"
        }
        return nil
    }

    // MARK: 다운로드 + 검증

    static func assetName(for tag: String) -> String { "ClaudeHub-\(tag)-macos-universal.zip" }

    private func assetURL(_ tag: String, _ name: String) -> URL {
        URL(string: "https://github.com/\(Self.repo)/releases/download/\(tag)/\(name)")!
    }

    /// zip 을 받아 checksums.txt 로 검증하고, 앱 옆 임시 폴더에 풀어 새 번들 경로를 반환
    func downloadAndStage(tag: String) throws -> URL {
        if let why = installBlocker() { throw UpdateError.notInstallable(why) }
        let name = Self.assetName(for: tag)

        let sums = String(decoding: try get(assetURL(tag, "checksums.txt")), as: UTF8.self)
        guard let expected = Self.findChecksum(sums, name: name) else { throw UpdateError.checksumNotFound(name) }

        let zip = try get(assetURL(tag, name), timeout: 300)
        let actual = SHA256.hash(data: zip).map { String(format: "%02x", $0) }.joined()
        guard actual == expected else { throw UpdateError.checksumMismatch }

        // 같은 볼륨에서 mv 할 수 있도록 앱이 있는 폴더 안에 스테이징
        let fm = FileManager.default
        let parent = URL(fileURLWithPath: Bundle.main.bundlePath).deletingLastPathComponent()
        let stage = parent.appendingPathComponent(".ClaudeHub-update")
        try? fm.removeItem(at: stage)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        let zipURL = stage.appendingPathComponent(name)
        try zip.write(to: zipURL)

        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zipURL.path, stage.path]
        try ditto.run()
        ditto.waitUntilExit()

        let newApp = stage.appendingPathComponent(Self.appName)
        guard ditto.terminationStatus == 0,
              let bundle = Bundle(url: newApp),
              bundle.bundleIdentifier == Bundle.main.bundleIdentifier,
              let v = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              Self.parseVersion(v) == Self.parseVersion(tag)
        else { throw UpdateError.invalidBundle }
        try? fm.removeItem(at: zipURL)
        return newApp
    }

    static func findChecksum(_ sums: String, name: String) -> String? {
        for line in sums.split(separator: "\n") {
            let f = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard f.count >= 2 else { continue }
            // 파일명에 공백이 없으므로 두 번째 칸이 이름 (shasum -b 형식의 * 접두어 허용)
            let file = f[1].hasPrefix("*") ? String(f[1].dropFirst()) : String(f[1])
            if file == name { return f[0].lowercased() }
        }
        return nil
    }

    // MARK: 교체 + 재실행

    /// 이 프로세스가 끝나기를 기다렸다가 번들을 교체하고 새 버전을 실행하는 셸을 띄운다.
    /// 호출 후 앱을 종료해야 한다.
    func launchInstaller(newApp: URL) throws {
        let dest = Bundle.main.bundlePath
        let script = """
        pid="$1"; dest="$2"; new="$3"; stage="$(dirname "$new")"
        # 앱이 정상 종료하기를 최대 60초 기다리고, 그래도 남아 있으면 강제 종료한다
        n=0
        while kill -0 "$pid" 2>/dev/null; do
            n=$((n + 1))
            if [ "$n" -ge 300 ]; then kill -9 "$pid" 2>/dev/null; sleep 0.5; break; fi
            sleep 0.2
        done
        rm -rf "$dest.old"
        if mv "$dest" "$dest.old" && mv "$new" "$dest"; then
            rm -rf "$dest.old"
        else
            [ -d "$dest" ] || mv "$dest.old" "$dest"
        fi
        rm -rf "$stage"
        /usr/bin/xattr -dr com.apple.quarantine "$dest" 2>/dev/null
        # 교체한 번들을 Launch Services 에 다시 등록해 알림·독 아이콘이 새 번들을 가리키게 한다
        /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$dest" 2>/dev/null
        /usr/bin/open "$dest"
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "sh", String(ProcessInfo.processInfo.processIdentifier), dest, newApp.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
    }

    // MARK: HTTP

    private func get(_ url: URL, timeout: TimeInterval = 30) throws -> Data {
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.setValue("ClaudeHub/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try sync(session, req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw UpdateError.http(code, url.absoluteString) }
        return data
    }

    private func sync(_ session: URLSession, _ req: URLRequest) throws -> (Data, URLResponse) {
        let sem = DispatchSemaphore(value: 0)
        var result: Result<(Data, URLResponse), Error>!
        session.dataTask(with: req) { data, response, error in
            if let error { result = .failure(error) }
            else { result = .success((data ?? Data(), response!)) }
            sem.signal()
        }.resume()
        sem.wait()
        return try result.get()
    }
}

/// 화면과 연결되는 업데이트 상태. 확인은 자동, 설치는 사용자가 누를 때만
@MainActor
final class UpdateController: ObservableObject {
    static let shared = UpdateController()
    static let notificationTarget = "__update__"
    static let checkInterval: TimeInterval = 60 * 60

    let updater = Updater()
    /// 새 버전 태그 (없으면 nil)
    @Published private(set) var available: String?
    @Published private(set) var busy = false
    @Published private(set) var status: String?
    @Published var autoCheck: Bool {
        didSet { defaults.set(autoCheck, forKey: "autoCheckUpdate") }
    }

    var currentVersion: String { updater.currentVersion }
    private let defaults = UserDefaults.standard
    private var timer: Timer?

    private init() {
        defaults.register(defaults: ["autoCheckUpdate": true])
        autoCheck = defaults.bool(forKey: "autoCheckUpdate")
    }

    /// 시작 15초 후 한 번, 이후 1시간마다 확인 (개발 빌드는 자동 확인하지 않음)
    func start() {
        guard !updater.isDevBuild else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.check(manual: false) }
        // 메인 런루프의 타이머라 메인 스레드에서 불린다
        timer = Timer.scheduledTimer(withTimeInterval: Self.checkInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check(manual: false) }
        }
    }

    /// manual == true 면 결과를 알림창으로 보여 주고, 새 버전이면 설치 여부를 묻는다
    func check(manual: Bool) {
        guard !busy, manual || autoCheck else { return }
        busy = true
        status = "확인 중…"
        DispatchQueue.global(qos: .utility).async {
            let result = Result { try self.updater.fetchLatestTag() }
            DispatchQueue.main.async {
                self.busy = false
                switch result {
                case .failure(let error):
                    self.status = "확인 실패: \(error.localizedDescription)"
                    if manual { Self.alert("업데이트 확인 실패", error.localizedDescription) }
                case .success(let tag):
                    let newer = Updater.isNewer(tag, than: self.currentVersion)
                    self.available = newer ? tag : nil
                    self.status = newer ? "새 버전 \(tag) 이(가) 있어요" : "최신 버전이에요 (최신 릴리즈 \(tag))"
                    if newer {
                        if manual { self.promptInstall() } else { self.notifyOnce(tag) }
                    } else if manual {
                        Self.alert("최신 버전입니다", "현재 버전 \(self.currentVersion)")
                    }
                }
            }
        }
    }

    /// 같은 버전은 한 번만 알린다
    private func notifyOnce(_ tag: String) {
        guard defaults.string(forKey: "notifiedUpdate") != tag else { return }
        defaults.set(tag, forKey: "notifiedUpdate")
        Notifier.shared.post(
            title: "Claude Hub \(tag) 업데이트",
            subtitle: nil,
            body: "작업을 마친 뒤 눌러서 설치하세요. 세션은 다시 시작할 때 이어서 열립니다.",
            tabId: Self.notificationTarget)
    }

    /// 설치 전에 확인을 받는다. 실행 중인 세션이 있으면 경고한다
    func promptInstall() {
        guard let tag = available, !busy else { return }
        NSApp.activate(ignoringOtherApps: true)
        let model = AppModel.shared
        let running = model.tabs.filter(\.running)
        let working = running.filter { $0.activity != .idle }

        let alert = NSAlert()
        alert.messageText = "Claude Hub \(tag) 을(를) 설치할까요?"
        var info = "현재 버전 \(currentVersion). 설치하면 앱을 다시 시작합니다."
        if !running.isEmpty {
            info += "\n\n실행 중인 세션 \(running.count)개를 종료했다가 다시 시작할 때 이어서 엽니다."
        }
        if !working.isEmpty {
            info += "\n\n⚠️ 작업 중이거나 입력을 기다리는 세션이 있어요: "
                + working.map(\.displayName).joined(separator: ", ")
                + "\n진행 중인 작업은 중단됩니다."
            alert.alertStyle = .warning
        }
        alert.informativeText = info
        alert.addButton(withTitle: "설치하고 다시 시작")
        alert.addButton(withTitle: "나중에")
        alert.addButton(withTitle: "릴리즈 노트 보기")
        switch alert.runModal() {
        case .alertFirstButtonReturn: install(tag)
        case .alertThirdButtonReturn: NSWorkspace.shared.open(Updater.releasesPageURL)
        default: break
        }
    }

    private func install(_ tag: String) {
        if let why = updater.installBlocker() {
            Self.alert("자동으로 설치할 수 없어요", why + "\n릴리즈 페이지에서 직접 받아 주세요.")
            NSWorkspace.shared.open(Updater.releasesPageURL)
            return
        }
        // 설치하려면 앱을 다시 켜야 하므로 저장하지 않은 파일은 받기 전에 묻는다
        guard CodeViewer.confirmQuit() else { return }
        CodeViewer.skipUnsavedCheck = true
        busy = true
        status = "\(tag) 받는 중…"
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try self.updater.downloadAndStage(tag: tag) }
            DispatchQueue.main.async {
                self.busy = false
                do {
                    let newApp = try result.get()
                    try self.updater.launchInstaller(newApp: newApp)
                    self.status = "다시 시작하는 중…"
                    // 정상 종료 경로: 세션 목록 저장 → claude 종료 → 교체 → 새 버전이 --resume 으로 복원
                    quitApp(force: true)
                } catch {
                    CodeViewer.skipUnsavedCheck = false
                    self.status = "설치 실패: \(error.localizedDescription)"
                    Self.alert("업데이트 설치 실패", error.localizedDescription)
                }
            }
        }
    }

    private static func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }
}
