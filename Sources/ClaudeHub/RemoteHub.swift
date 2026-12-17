import AppKit
import CryptoKit
import os
import SwiftTerm

/// 원격 접속(실험실): 웹에서 세션 목록을 보고, 지난 세션을 열고, 터미널을 쓴다.
///
/// 들어온 사람은 이 Mac 에서 무슨 명령이든 실행할 수 있으므로
/// - 사용자가 켜 둔 동안에만 열고 127.0.0.1 로만 받는다 (켜 둔 채 앱을 끄면 다음에 켤 때 다시 연다)
/// - 기기는 한 번만 쓰는 등록 주소(QR)로 요청하고, 이 Mac 에서 허용해야 등록된다
/// - 기기 토큰은 해시만 저장하고, 목록에서 지우면 바로 끊는다
@MainActor
final class RemoteHub: ObservableObject {
    static let shared = RemoteHub()

    struct Device: Codable, Identifiable {
        let id: String
        var name: String
        let tokenHash: String
        let created: Date
        var lastSeen: Date
        /// 등록한 주소·방법·브라우저 (이 표시가 생기기 전에 등록한 기기는 다음에 접속할 때 채운다)
        var address: String?
        var via: String?
        var browser: String?
        /// 이 기기로 보낼 푸시 알림 구독 (켜지 않았으면 nil)
        var push: RemotePush.Subscription?
        /// 이 기기에서 알림을 켜다 실패한 이유 (웹이 알려 준 것. 켜지면 지운다)
        var pushNote: String?
    }

    struct Pending: Identifiable {
        let id: String
        let name: String
        /// 폰과 Mac 화면에 같이 보여 주는 확인 숫자
        let number: String
        let at: Date
        let address: String
        let via: String
        let browser: String
    }

    @Published private(set) var running = false
    @Published private(set) var error: String?
    @Published private(set) var devices: [Device] = []
    @Published private(set) var pending: Pending?
    @Published private(set) var code: String?
    @Published private(set) var codeExpires = Date.distantPast
    /// 지금 접속해 있는 기기
    @Published private(set) var online: Set<String> = []
    /// 기기별 마지막 푸시 실패 이유 (보내지면 지운다)
    @Published private(set) var pushError: [String: String] = [:]
    /// 등록 코드를 이 Mac 브라우저용으로 만들었는지
    @Published private(set) var codeIsLocal = false
    /// QR 을 찍을 수 없는 컴퓨터에서 직접 입력하는 8자리 코드. 다섯 번 틀리면 막는다 (QR 은 계속 쓸 수 있다)
    @Published private(set) var typedCode: String?
    private var typedLeft = 0
    /// 켜 둔 상태. 앱을 껐다 켜도 유지한다
    private var enabled = false
    /// 고른 방법으로 밖에 열어 둔 상태. 서버를 껐다 켜도 유지한다
    @Published private(set) var tunnelOn = false
    /// 밖에서 들어오는 길 (Tailscale·Cloudflare)
    let tunnel = RemoteTunnel(port: port)
    /// 켤 때마다 새로 만드는 값. 주소로 받아 온 값이 같으면 이 Mac 의 서버에 닿은 것이다
    private var probeId = ""

    nonisolated static let port: UInt16 = ProcessInfo.processInfo.environment["CLAUDE_HUB_REMOTE_PORT"].flatMap(UInt16.init) ?? 8799
    private static let codeLife: TimeInterval = 5 * 60
    /// 이만큼 접속하지 않으면 등록이 끝난다. 접속하면 다시 늘어난다 (https 에서 계속 쓰는 기기는 끝나지 않는다. 막으려면 Mac 에서 지운다)
    private static let idleLife: TimeInterval = 30 * 86400
    /// http 주소는 쿠키가 암호화되지 않은 채 오가므로, 계속 쓰더라도 등록한 지 이만큼 지나면 다시 등록한다
    private static let httpDeviceLife: TimeInterval = 180 * 86400

    private var server: RemoteServer?
    private var clients: [ObjectIdentifier: RemoteClient] = [:]
    /// 허용한 요청 → 폰이 가져갈 토큰
    private var granted: [String: (token: String, at: Date)] = [:]
    private var listTimer: Timer?
    private var file: URL { Paths.supportDir.appendingPathComponent("remote.json") }

    /// remote.json: 등록한 기기와 연결 방법 (시험 인스턴스는 CLAUDE_HUB_HOME 아래라 실제 앱과 섞이지 않는다)
    private struct Store: Codable {
        var devices: [Device]
        var enabled: Bool?
        var tunnelOn: Bool?
        var tunnel: RemoteTunnel.Settings?
        // 앞선 시험판이 남긴 값
        var method: String?
        var domain: String?
        var funnel: Bool?
    }

    private init() {
        if let d = try? Data(contentsOf: file) {
            if let s = try? JSONDecoder().decode(Store.self, from: d) {
                devices = s.devices
                enabled = s.enabled ?? false
                tunnelOn = s.tunnelOn ?? enabled
                tunnel.settings = s.tunnel ?? .init(method: s.method ?? "", domain: s.domain ?? "", funnel: s.funnel ?? false)
            } else if let list = try? JSONDecoder().decode([Device].self, from: d) {
                devices = list
            }
        }
        if tunnel.method == .tailscale, tunnel.settings.funnel == true { tunnel.method = .funnel }
        tunnel.settings.funnel = nil
        tunnel.onChange = { [weak self] in self?.save() }
        // 주소가 바뀌면 이미 만든 QR 은 다른 곳을 가리킨다
        tunnel.onHost = { [weak self] in if let self, self.code != nil, !self.codeIsLocal { self.cancelCode() } }
    }

    // MARK: 켜고 끄기

    /// 지금 밖으로 열어 둔 방법
    var active: RemoteTunnel.Method? { running && tunnelOn ? tunnel.method : nil }

    /// 서버를 켜고 끈다. 끄면 터널도 같이 끊고, 다시 켜면 열어 뒀던 방법을 다시 연다
    func setEnabled(_ on: Bool) {
        enabled = on
        save()
        if on { start() } else { stop() }
    }

    /// 이 방법으로 밖에 연다. 한 번에 하나만 쓰므로 다른 방법이 열려 있으면 그것을 끄고 바꾼다
    func turnOn(_ method: RemoteTunnel.Method) {
        guard active != method else { return }
        clients.values.forEach { $0.close() }
        tunnel.method = method
        tunnelOn = true
        enabled = true
        save()
        if running { tunnel.start(probeId: probeId) } else { start() }
    }

    /// 밖으로 여는 길만 닫는다 (이 Mac 브라우저로는 계속 쓸 수 있다)
    func turnOff() {
        tunnelOn = false
        save()
        tunnel.stop()
        clients.values.forEach { $0.close() }
    }

    /// 앱을 켤 때: 켜 둔 채로 껐으면 다시 연다
    func resumeIfEnabled() { if enabled { start() } }

    /// 앱을 끌 때: 접속과 터널을 끊는다. 켜 둔 상태는 그대로 남긴다
    func shutdown() { stop() }
    /// 터널 프로세스가 아직 끝나지 않았는지
    var closing: Bool { tunnel.running }

    private func start() {
        guard server == nil else { return }
        error = nil
        let s = RemoteServer { [weak self] request in
            MainActor.assumeIsolated { self?.handle(request) ?? .respond(.error(503, "꺼져 있어요")) }
        }
        server = s
        probeId = Self.random(16)
        s.start(port: Self.port) { [weak self] failure in
            MainActor.assumeIsolated {
                guard let self, self.server === s else { return }
                self.running = failure == nil
                self.error = failure
                if failure != nil { self.stop(keepError: true) } else if self.tunnelOn { self.tunnel.start(probeId: self.probeId) }
            }
        }
        listTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // Mac 앱 터미널에 입력하면 Mac 크기로 되돌린다
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            MainActor.assumeIsolated { self?.typedOnMac(e) }
            return e
        }
    }

    private func typedOnMac(_ e: NSEvent) {
        // ⌘ 단축키는 붙여넣기만 입력으로 본다
        guard !sizers.isEmpty, !e.modifierFlags.contains(.command) || e.charactersIgnoringModifiers?.lowercased() == "v",
              let v = e.window?.firstResponder as? NSView,
              let t = AppModel.shared.tabs.first(where: { v.isDescendant(of: $0.terminal) }), sizers[t.id] != nil else { return }
        sizers[t.id] = nil
        restoreSize(t)
        resolveSizes(by: "Mac")
    }

    private func stop(keepError: Bool = false) {
        clients.values.forEach { $0.close() }
        tunnel.stop()
        server?.stop()
        server = nil
        listTimer?.invalidate()
        listTimer = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        running = false
        probeId = ""
        cancelCode()
        granted = [:]
        if !keepError { error = nil }
    }

    // MARK: 기기 등록

    func newCode(local: Bool = false) {
        pending = nil
        codeIsLocal = local
        code = Self.random(16)
        typedCode = local ? nil : String(format: "%08d", Int.random(in: 0...99_999_999))
        typedLeft = 5
        codeExpires = Date().addingTimeInterval(Self.codeLife)
    }

    func cancelCode() {
        code = nil
        typedCode = nil
        pending = nil
    }

    /// 등록 코드는 # 뒤에 둔다 (서버 요청에 실리지 않아 중간 기록에 남지 않는다)
    var pairURL: String? {
        guard let code else { return nil }
        if codeIsLocal { return "http://localhost:\(Self.port)/#pair=" + code }
        return tunnel.address.map { $0.url + "#pair=" + code }
    }

    func approve() {
        guard let p = pending else { return }
        let token = Self.random(32)
        devices.append(Device(id: UUID().uuidString, name: p.name, tokenHash: Self.hash(token), created: Date(), lastSeen: Date(),
                              address: p.address, via: p.via, browser: p.browser))
        granted[p.id] = (token, Date())
        pending = nil
        save()
    }

    func reject() { pending = nil }

    func rename(_ d: Device, to name: String) {
        let name = Self.cleanName(name)
        guard !name.isEmpty, let i = devices.firstIndex(where: { $0.id == d.id }), devices[i].name != name else { return }
        devices[i].name = name
        save()
    }

    /// 제어 문자와 글자 방향을 뒤집는 문자를 빼고 40자로 자른다
    private static func cleanName(_ s: String) -> String {
        let kept = String(String.UnicodeScalarView(s.unicodeScalars.filter { $0.value >= 0x20 && !$0.properties.isBidiControl }))
        return String(kept.trimmingCharacters(in: .whitespaces).prefix(40))
    }

    private static func browser(_ ua: String) -> String {
        // Edge·Chrome 도 Safari 라고 적으므로 순서대로 본다
        [("Edg", "Edge"), ("SamsungBrowser", "삼성 인터넷"), ("Whale", "Whale"), ("Firefox", "Firefox"), ("FxiOS", "Firefox"),
         ("CriOS", "Chrome"), ("Chrome", "Chrome"), ("Safari", "Safari")].first { ua.contains($0.0) }?.1 ?? "알 수 없는 브라우저"
    }

    func remove(_ d: Device) {
        devices.removeAll { $0.id == d.id }
        clients.values.filter { $0.deviceId == d.id }.forEach { $0.close() }
        save()
    }

    private func save() {
        guard let d = try? JSONEncoder().encode(Store(devices: devices, enabled: enabled, tunnelOn: tunnelOn, tunnel: tunnel.settings)) else { return }
        try? FileManager.default.createDirectory(at: Paths.supportDir, withIntermediateDirectories: true)
        try? d.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    private static func random(_ bytes: Int) -> String {
        SymmetricKey(size: SymmetricKeySize(bitCount: bytes * 8)).withUnsafeBytes { Data($0) }
            .map { String(format: "%02x", $0) }.joined()
    }
    private static func hash(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: 요청

    /// 다른 이름으로 127.0.0.1 을 가리키게 해 들어오는 것(DNS 리바인딩)을 막는다.
    /// 이 Mac 과, 지금 켜 둔 터널의 주소 하나만 받는다
    private func allowed(host: String) -> Bool {
        host == "localhost" || host == "127.0.0.1" || tunnel.address?.matches(host) == true
    }

    private func handle(_ r: RemoteServer.Request) -> RemoteServer.Outcome {
        guard allowed(host: r.hostName) else { return .respond(.error(403, "허용하지 않는 주소예요")) }
        // 터널을 거쳐 온 요청이 이 Mac 에서 연 것처럼 꾸미지 못하게 한다 (등록 요청에 '이 Mac' 으로 보인다)
        guard !r.isLocal || !r.isForwarded else { return .respond(.error(403, "허용하지 않는 주소예요")) }
        // https 로 열었을 때 http(짧은 이름 포함)로 들어온 요청: Tailscale 이 이 경로로 넘겨준다. 같은 경로의 https 주소로 보낸다
        if !r.isLocal, r.path == RemoteTunnel.toHTTPS || r.path.hasPrefix(RemoteTunnel.toHTTPS + "/") {
            guard let a = tunnel.address, a.scheme == "https" else { return .respond(.error(404, "없는 주소예요")) }
            let rest = String(r.path.dropFirst(RemoteTunnel.toHTTPS.count))
            let to = "https://" + a.host + a.base + (rest.isEmpty ? "/" : rest)
            return .respond(.init(status: 308, type: "text/plain; charset=utf-8", body: Data(), headers: ["Location": to]))
        }
        // 다른 사이트가 이 주소로 보내는 요청을 막는다
        let sameOrigin = r.headers["origin"].flatMap { URL(string: $0) }.map { o in
            (o.host ?? "") + (o.port.map { ":\($0)" } ?? "") == r.host
        } ?? false
        switch (r.method, r.path) {
        case ("GET", "/"):
            var html = RemotePage.html.replacingOccurrences(of: "%SPLASH%", with: RemoteSplash.links).replacingOccurrences(of: "%BASE%", with: base(r))
            // 삼성 인터넷은 브라우저로만 쓴다: 앱 정보(manifest)를 주지 않아 주소창에 설치 버튼이 나오지 않게 한다
            if Self.samsung(r) { html = html.components(separatedBy: "\n").filter { !$0.contains("rel=\"manifest\"") }.joined(separator: "\n") }
            return .respond(page("text/html; charset=utf-8", html))
        case ("GET", "/app.js"): return .respond(page("text/javascript; charset=utf-8", RemotePage.js))
        case ("GET", "/app.css"): return .respond(page("text/css; charset=utf-8", RemotePage.css))
        case ("GET", "/theme.js"): return .respond(page("text/javascript; charset=utf-8", RemotePage.themeJS))
        case ("GET", "/manifest.webmanifest"): return .respond(page("application/manifest+json", RemotePage.manifest.replacingOccurrences(of: "%BASE%", with: base(r))))
        case ("GET", "/sw.js"): return .respond(page("text/javascript; charset=utf-8", RemotePage.serviceWorker))
        case ("GET", let p) where p.hasPrefix("/splash-") && p.hasSuffix(".png"):
            // iOS 홈 화면 웹앱 시작 화면 (홈 화면에 추가할 때 받아 간다)
            // 받으러 왔는지 남긴다 (안 나올 때 iOS 가 고르지 않은 건지, 받고도 안 그린 건지 가리려고)
            let file = String(p.dropFirst()), from = Self.browser(r.headers["user-agent"] ?? "")
            Logger(subsystem: "kr.huns.claudehub", category: "remote").notice("[splash] \(file, privacy: .public) · \(from, privacy: .public)")
            guard let d = RemoteSplash.image(String(p.dropFirst())) else { return .respond(.error(404, "없는 주소예요")) }
            return .respond(.init(type: "image/png", body: d))
        case ("GET", "/icon-192.png"), ("GET", "/icon-512.png"), ("GET", "/apple-touch-icon.png"):
            guard let d = Self.icon(String(r.path.dropFirst())) else { return .respond(.error(404, "없는 주소예요")) }
            return .respond(.init(type: "image/png", body: d))
        case ("GET", "/api/push"):
            guard let d = device(r) else { return .respond(.error(401, "등록하지 않은 기기예요")) }
            return .respond(.json(["key": RemotePush.publicKey, "on": d.push != nil]))
        case ("POST", "/api/push/subscribe"), ("POST", "/api/push/unsubscribe"), ("POST", "/api/push/test"), ("POST", "/api/push/report"):
            guard sameOrigin else { return .respond(.error(403, "잘못된 요청")) }
            guard let d = device(r) else { return .respond(.error(401, "등록하지 않은 기기예요")) }
            return .respond(pushRequest(r, d))
        case ("GET", "/api/probe"):
            // 주소 확인용. 켤 때마다 바뀌는 무작위 값만 돌려준다
            return .respond(.json(["id": probeId]))
        case ("GET", "/api/me"):
            guard let d = device(r) else { return .respond(.error(401, "등록하지 않은 기기예요")) }
            // 접속할 때마다 쿠키 기한도 같이 늘린다
            return .respond(.json(["name": d.name], headers: r.cookie("hub").map { ["Set-Cookie": cookie($0, created: d.created, r)] } ?? [:]))
        case ("POST", "/api/pair"):
            guard sameOrigin else { return .respond(.error(403, "잘못된 요청")) }
            return .respond(pair(r))
        case ("POST", "/api/pair/status"):
            guard sameOrigin else { return .respond(.error(403, "잘못된 요청")) }
            return .respond(pairStatus(r))
        case ("GET", "/ws"):
            guard sameOrigin, r.headers["upgrade"]?.lowercased() == "websocket" else { return .respond(.error(403, "잘못된 요청")) }
            guard let d = device(r) else { return .respond(.error(401, "등록하지 않은 기기예요")) }
            return .upgrade { [weak self] socket in
                // 서버 큐에서 불린다. 입력을 놓치지 않게 여기서 바로 잇는다
                let client = RemoteClient(socket, deviceId: d.id)
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.connected(client) } }
            }
        default: return .respond(.error(404, "없는 주소예요"))
        }
    }

    /// 이 요청이 들어온 주소의 경로 앞부분 (Tailscale Serve 는 /claude-hub 를 떼고 넘겨준다)
    private func base(_ r: RemoteServer.Request) -> String { r.isLocal ? "" : tunnel.address?.base ?? "" }

    private func page(_ type: String, _ body: String) -> RemoteServer.Response {
        .init(type: type, body: Data(body.utf8))
    }

    private func device(_ r: RemoteServer.Request) -> Device? {
        guard let token = r.cookie("hub"), token.count == 64 else { return nil }
        let h = Self.hash(token)
        guard let i = devices.firstIndex(where: { $0.tokenHash == h }),
              secure(r) || Date().timeIntervalSince(devices[i].created) < Self.httpDeviceLife,
              Date().timeIntervalSince(devices[i].lastSeen) < Self.idleLife else { return nil }
        // 브라우저는 쿠키를 등록한 주소에만 보낸다. 다른 주소로 왔으면 새어 나간 쿠키다
        // (http 인 Tailscale Serve 에서 샌 쿠키를 인터넷에 공개된 주소에서 쓰는 것 등)
        let here = r.host + base(r)
        guard devices[i].address == nil || devices[i].address == here else { return nil }
        devices[i].lastSeen = Date()
        if devices[i].address == nil {
            devices[i].address = here
            devices[i].via = via(r)
        }
        // 개발자 도구의 기기 흉내처럼 잠깐 다르게 적힌 것이 남지 않게 접속할 때마다 맞춘다
        if let ua = r.headers["user-agent"] { devices[i].browser = Self.browser(ua) }
        save()
        return devices[i]
    }

    // MARK: 푸시 알림

    private static func samsung(_ r: RemoteServer.Request) -> Bool { r.headers["user-agent"]?.contains("SamsungBrowser") == true }

    /// 홈 화면 아이콘 (앱 안의 Resources/web)
    private static func icon(_ name: String) -> Data? {
        Bundle.main.resourceURL.flatMap { try? Data(contentsOf: $0.appendingPathComponent("web/" + name)) }
    }

    private func pushRequest(_ r: RemoteServer.Request, _ d: Device) -> RemoteServer.Response {
        guard let i = devices.firstIndex(where: { $0.id == d.id }) else { return .error(401, "등록하지 않은 기기예요") }
        switch r.path {
        case "/api/push/report":
            let f = fields(r)
            devices[i].pushNote = String(((f["step"] ?? "") + ": " + (f["error"] ?? "")).filter { !$0.isNewline }.prefix(200))
            save()
            return .json(["ok": true])
        case "/api/push/subscribe":
            let f = fields(r)
            guard let endpoint = f["endpoint"], let key = f["p256dh"], let auth = f["auth"],
                  RemotePush.data(b64url: key)?.count == 65, RemotePush.data(b64url: auth)?.count == 16
            else { return .error(400, "알림 구독 정보가 올바르지 않아요") }
            guard !Self.samsung(r) else { return .error(400, "삼성 인터넷에서는 알림을 받을 수 없어요. Chrome 으로 설치한 앱을 써 주세요") }
            guard RemotePush.allowed(endpoint) else {
                let host = URL(string: endpoint)?.host ?? "?"
                devices[i].pushNote = "허용하지 않은 푸시 서버: " + host
                save()
                return .error(400, "이 브라우저의 푸시 서버(\(host))는 아직 지원하지 않아요")
            }
            devices[i].push = .init(endpoint: endpoint, p256dh: key, auth: auth)
            devices[i].pushNote = nil
            save()
            return .json(["on": true])
        case "/api/push/unsubscribe":
            devices[i].push = nil
            save()
            return .json(["on": false])
        default:
            guard let sub = devices[i].push else { return .error(400, "이 기기는 알림을 켜지 않았어요") }
            deliver(["title": "🔔 시험 알림", "body": "이 기기로 Claude Hub 알림을 받을 수 있어요.", "tag": "test", "url": ""],
                    to: d.id, sub, urgent: false, topic: "test")
            return .json(["sent": true])
        }
    }

    /// 세션 알림을 알림을 켠 기기로 보낸다. 그 기기에서 이 세션을 보고 있으면 보내지 않는다
    /// kind: waiting(입력 필요) · done(완료) · failed(실패)
    func notify(_ kind: String, tab: SessionTab, title: String, body: String) {
        guard running else { return }
        // 삼성 인터넷은 알림을 쓰지 않는다. 예전에 켜 둔 구독이 남아 있으면 지운다
        if devices.contains(where: { $0.push != nil && $0.browser == "삼성 인터넷" }) {
            for i in devices.indices where devices[i].browser == "삼성 인터넷" { devices[i].push = nil }
            save()
        }
        for d in devices {
            guard let sub = d.push else { continue }
            let looking = clients.values.contains { $0.deviceId == d.id && $0.visible && $0.tab === tab }
            if looking { continue }
            deliver(["title": title, "body": body, "tag": kind + "-" + tab.id, "url": "s=" + tab.id],
                    to: d.id, sub, urgent: kind == "waiting", topic: String((kind + tab.id).filter { $0.isLetter || $0.isNumber }))
        }
    }

    private func deliver(_ payload: [String: Any], to id: String, _ sub: RemotePush.Subscription, urgent: Bool, topic: String) {
        Task { @MainActor [weak self] in
            let result = await RemotePush.send(payload, to: sub, urgent: urgent, topic: topic)
            switch result {
            case .sent: self?.pushError[id] = nil
            case .gone:
                // 브라우저에서 구독이 끝났다. 같은 구독일 때만 지운다
                if let i = self?.devices.firstIndex(where: { $0.id == id }), self?.devices[i].push == sub {
                    self?.devices[i].push = nil
                    self?.save()
                }
            case .failed(let why): self?.pushError[id] = why
            }
        }
    }

    private func via(_ r: RemoteServer.Request) -> String { r.isLocal ? "이 Mac" : tunnel.method.title }

    private func fields(_ r: RemoteServer.Request) -> [String: String] {
        (try? JSONSerialization.jsonObject(with: r.body)) as? [String: String] ?? [:]
    }

    private func pair(_ r: RemoteServer.Request) -> RemoteServer.Response {
        let f = fields(r)
        guard let code, Date() < codeExpires else {
            return .error(403, "등록 코드가 없거나 만료됐어요. Mac 에서 새로 만들어 주세요.")
        }
        if let typed = f["typed"] {
            guard let want = typedCode else { return .error(403, "여러 번 틀려서 이 코드는 막혔어요. Mac 에서 새로 만들어 주세요.") }
            guard Self.hash(typed.filter { $0.isASCII && $0.isNumber }) == Self.hash(want) else {
                typedLeft -= 1
                if typedLeft <= 0 { typedCode = nil }
                return .error(403, typedLeft > 0 ? "코드가 맞지 않아요. \(typedLeft)번 더 입력할 수 있어요." : "여러 번 틀려서 이 코드는 막혔어요. Mac 에서 새로 만들어 주세요.")
            }
        } else {
            guard let given = f["code"], Self.hash(given) == Self.hash(code) else {
                return .error(403, "등록 주소가 만료됐거나 이미 썼어요. Mac 에서 새로 만들어 주세요.")
            }
        }
        self.code = nil  // 한 번만 쓴다
        typedCode = nil
        let name = Self.cleanName(f["name"] ?? "")
        let p = Pending(id: Self.random(32), name: name.isEmpty ? "이름 없는 기기" : name,
                        number: String(format: "%04d", Int.random(in: 0...9999)), at: Date(),
                        address: r.host + base(r), via: via(r), browser: Self.browser(r.headers["user-agent"] ?? ""))
        pending = p
        NSApp.requestUserAttention(.informationalRequest)
        return .json(["request": p.id, "number": p.number])
    }

    /// https 로 온 요청인지 (이 Mac 의 브라우저와 http 터널은 아니다)
    private func secure(_ r: RemoteServer.Request) -> Bool { !(r.isLocal || tunnel.address?.scheme == "http") }

    private func cookie(_ token: String, created: Date, _ r: RemoteServer.Request) -> String {
        // 경로로 나눠 쓰는 주소면 그 경로에만 보낸다 (같은 이름의 다른 서비스로 열쇠가 가지 않게)
        let path = base(r).isEmpty ? "/" : base(r)
        let left = secure(r) ? Self.idleLife : min(Self.idleLife, Self.httpDeviceLife - Date().timeIntervalSince(created))
        return "hub=\(token); Path=\(path); HttpOnly; SameSite=Strict; Max-Age=\(max(0, Int(left)))"
            + (secure(r) ? "; Secure" : "")
    }

    private func pairStatus(_ r: RemoteServer.Request) -> RemoteServer.Response {
        guard let id = fields(r)["request"] else { return .error(400, "잘못된 요청") }
        if let g = granted.removeValue(forKey: id) {
            guard Date().timeIntervalSince(g.at) < 120 else { return .error(403, "시간이 지났어요") }
            return .json(["state": "ok"], headers: ["Set-Cookie": cookie(g.token, created: Date(), r)])
        }
        if pending?.id == id { return .json(["state": "wait"]) }
        return .error(403, "Mac 에서 거절했거나 시간이 지났어요.")
    }

    // MARK: 접속한 기기

    private func connected(_ c: RemoteClient) {
        // 연결되는 사이에 기기를 지웠거나 껐을 수 있다
        guard server != nil, devices.contains(where: { $0.id == c.deviceId }) else { c.close(); return }
        let id = ObjectIdentifier(c)
        clients[id] = c
        c.onClose = { [weak self] in
            self?.clients[id] = nil
            self?.updateOnline()
            self?.resolveSizes()
        }
        c.ready()
        updateOnline()
        tick()
    }

    private func updateOnline() { online = Set(clients.values.map(\.deviceId)) }

    fileprivate func tick() {
        if let p = pending, Date().timeIntervalSince(p.at) > 120 { pending = nil }
        if code != nil, Date() > codeExpires { code = nil }
        granted = granted.filter { Date().timeIntervalSince($0.value.at) < 120 }
        guard !clients.isEmpty else { return }
        let model = AppModel.shared
        // 앱 사이드바와 같은 내용: 프로필(계정·사용량) → 열린 세션 → 다른 터미널 세션 → 최근/전체 세션
        let profiles: [[String: Any]] = model.profiles.map { p in
            var o: [String: Any] = ["id": p.id, "name": p.name, "default": p.isDefault,
                                    "recent": model.pastSessions(all: false, profileId: p.id).count,
                                    "all": model.pastSessions(all: true, profileId: p.id).count]
            if let a = model.authStatus[p.id] {
                o["account"] = a.loggedIn ? [a.plan.map { $0.capitalized }, a.email].compactMap { $0 }.joined(separator: " · ") : ""
                o["login"] = a.loggedIn
            }
            if let u = model.usage[p.id] {
                o["usage"] = [("5시간", u.fiveHour), ("1주일", u.sevenDay)].compactMap { label, w in
                    w.map { ["label": label, "used": $0.usedPercent, "resets": Int($0.resetsAt.timeIntervalSince1970)] as [String: Any] }
                }
            }
            return o
        }
        let tabs: [[String: Any]] = model.tabs.map { t in
            let state = t.ended != nil || !t.running ? "ended" : t.activity == .waiting ? "waiting"
                : t.activity == .working ? "working" : t.unread ? "done" : "idle"
            var o: [String: Any] = ["id": t.id, "name": t.displayName, "cwd": shortPath(t.cwd), "state": state,
                                    "profile": t.profileId, "remote": t.remote, "art": t.artifactCount]
            if state == "waiting" { o["waiting"] = t.trustPrompt ? "폴더 신뢰 확인" : t.waitingMessage ?? "입력 필요" }
            // 오케스트레이션: 지휘 세션 / 연주 세션(지휘 세션 id, 읽기 전용, 대기 지시)
            if t.conductor { o["conductor"] = true }
            if let p = t.parentId {
                o["parent"] = p
                o["locked"] = t.locked
                o["manual"] = t.manual
                if !t.taskQueue.isEmpty { o["queue"] = t.taskQueue.count }
            }
            // 세션이 띄운 서브에이전트 (시각은 epoch 초)
            if !t.subagents.isEmpty {
                o["subs"] = t.subagents.map { a in
                    ["id": a.id, "title": a.title, "kind": a.kind, "state": "\(a.state)", "last": a.last,
                     "started": a.started.timeIntervalSince1970, "updated": a.updated.timeIntervalSince1970] as [String: Any]
                }
            }
            return o
        }
        let ext: [[String: Any]] = model.external.map { s in
            ["id": s.sessionId, "name": model.name(s), "cwd": shortPath(s.cwd ?? ""), "profile": s.profileId,
             "busy": s.status == "busy", "remote": s.isRemote]
        }
        let side: [String: Any] = ["profiles": profiles, "tabs": tabs, "ext": ext, "loaded": model.pastLoaded,
                                   "remaining": model.usageShowsRemaining, "recentDays": Int(AppModel.recentDays)]
        // 지난 세션 목록·대화는 웹이 열 때 따로 요청한다
        for c in clients.values { c.sendLists(side: side) }
        resolveSizes()
    }

    /// 터미널 크기를 자기 화면에 맞춰 둔 기기 (탭 → 접속). 터미널 크기는 하나뿐이라 한 기기만 맞출 수 있다
    private var sizers: [String: ObjectIdentifier] = [:]
    /// 맞춰 둔 채로 끊긴 기기 (탭 → 기기). 그 사이 아무도 바꾸지 않았으면 다시 이어졌을 때 돌려준다
    private var dropped: [String: String] = [:]
    private var keyMonitor: Any?

    /// 맞춰 둔 기기의 크기를 따르고, 그 기기가 나갔으면 Mac 크기로 되돌린다. by: 크기를 되찾은 쪽
    func resolveSizes(by: String? = nil) {
        for t in AppModel.shared.tabs {
            let owner = sizers[t.id].flatMap { clients[$0] }.flatMap { $0.tab === t && $0.want != nil ? $0 : nil }
            // 맞춘 기기의 화면 모드를 이 세션 터미널에만 쓴다. 맞춤이 풀리면 앱 설정으로 돌아간다
            if t.remoteDark != owner?.wantDark { t.remoteDark = owner?.wantDark }
            if let owner { owner.applySize(t) } else if sizers.removeValue(forKey: t.id) != nil {
                let back = dropped[t.id]
                restoreSize(t)
                dropped[t.id] = back
            }
            let name = owner.flatMap { o in devices.first { $0.id == o.deviceId }?.name } ?? by
            for c in clients.values where c.tab === t { c.sendFit(own: c === owner, by: name) }
        }
    }

    /// take: 사용자가 '여기에 맞추기'를 눌렀다. 아니면 이미 맞춰 둔 기기의 크기만 바꾼다
    fileprivate func fit(_ c: RemoteClient, _ t: SessionTab, take: Bool) {
        let old = sizers[t.id].flatMap { clients[$0] }
        if take || old?.deviceId == c.deviceId || (old == nil && dropped[t.id] == c.deviceId) {
            sizers[t.id] = ObjectIdentifier(c)
            dropped[t.id] = nil
        }
        resolveSizes()
    }

    fileprivate func left(_ c: RemoteClient) {
        if let t = c.tab, sizers[t.id] == ObjectIdentifier(c) { dropped[t.id] = c.deviceId }
    }

    private func restoreSize(_ t: SessionTab) {
        dropped[t.id] = nil
        t.terminal.frame = t.terminal.superview?.bounds ?? NSRect(x: 0, y: 0, width: 900, height: 600)
    }
}

/// 접속한 웹 화면 하나
final class RemoteClient {
    let deviceId: String
    private let socket: RemoteSocket
    var onClose: (() -> Void)?

    private var lastSide: NSDictionary?
    private var lastStat: NSDictionary?
    /// 보고 있는 탭
    fileprivate private(set) weak var tab: SessionTab?
    /// 웹 화면이 앞에 보이는지 (다른 앱으로 가거나 화면을 끄면 false). 보고 있는 세션 알림은 보내지 않는다
    fileprivate private(set) var visible = true
    /// 이 화면에 맞는 터미널 크기 (맞추지 않으면 nil)
    fileprivate private(set) var want: (cols: Int, rows: Int)?
    /// 이 화면의 모드 (true 다크). 맞춰 두면 터미널도 이 모드로 그린다
    fileprivate private(set) var wantDark: Bool?
    private var lastFit: NSDictionary?
    /// 서버 큐에서만 쓴다
    private var feed: RemoteTerminalFeed?
    private var timer: DispatchSourceTimer?
    private var early: [String]? = []
    private var closed = false
    /// 열린 세션의 대화 탭: 기록 파일을 따라 읽는다
    private var follow: Task<Void, Never>?
    /// Git 탭에서 보여 줄 수 있는 저장소 (그 세션 폴더에서 찾은 것만)
    private var repos: Set<String> = []

    /// 서버 큐에서 만든다
    init(_ socket: RemoteSocket, deviceId: String) {
        self.socket = socket
        self.deviceId = deviceId
        socket.onText = { [weak self] text in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.received(text) } }
        }
        socket.onClose = { [self] in
            timer?.cancel()
            timer = nil
            feed = nil
            DispatchQueue.main.async { MainActor.assumeIsolated { self.finish() } }
        }
        let t = DispatchSource.makeTimerSource(queue: socket.queue)
        t.schedule(deadline: .now() + 0.1, repeating: 0.1, leeway: .milliseconds(20))
        t.setEventHandler { [weak self] in
            // 앞에 보낸 화면이 아직 나가는 중이면 건너뛰고 다음에 최신 화면을 보낸다
            guard let self, self.socket.inFlight == 0, let u = self.feed?.next() else { return }
            self.socket.send(u)
        }
        t.resume()
        timer = t
    }

    func close() { socket.close() }

    /// 기기 확인을 마친 뒤부터 입력을 받는다
    @MainActor func ready() {
        let waiting = early ?? []
        early = nil
        waiting.forEach(received)
    }

    @MainActor private func finish() {
        guard !closed else { return }
        closed = true
        follow?.cancel()
        follow = nil
        RemoteHub.shared.left(self)
        want = nil
        onClose?()
        onClose = nil
    }

    // MARK: Git (보기 전용)

    @MainActor private func git(_ m: [String: Any]) {
        let model = AppModel.shared
        guard let t = model.tabs.first(where: { $0.id == m["id"] as? String }) else { return }
        let id = t.id, socket = socket
        func reply(_ o: [String: Any]) { socket.send(o.merging(["t": "git", "id": id, "op": m["op"] as? String ?? ""]) { a, _ in a }) }
        switch m["op"] as? String {
        case "scan":
            // 앱의 Git 탭처럼 세션 폴더 아래 저장소를 찾고 브랜치·변경 수를 읽는다
            let base = t.cwd
            Task { @MainActor in
                let found = await Task.detached(priority: .userInitiated) { () -> [FoundRepo] in
                    RepoScanner.find(base: base).map { RepoScanner.status($0) }
                }.value
                self.repos = Set(found.map(\.path))
                let rows: [[String: Any]] = RepoNode.rows(RepoNode.tree(found, base: base)).map { r in
                    var o: [String: Any] = ["l": r.level, "name": r.node.name]
                    if let repo = r.node.repo { o["path"] = repo.path; o["branch"] = repo.branch; o["changed"] = repo.changed }
                    return o
                }
                reply(["rows": rows, "base": shortPath(base)])
            }
        case "repo":
            guard let path = m["path"] as? String, repos.contains(path) else { return }
            let g = t.gitModel(path)
            Task { @MainActor in
                await g.refresh()
                reply(["path": path, "name": ((g.root ?? g.dir) as NSString).lastPathComponent, "branch": g.branch,
                       "ok": g.root != nil,
                       "changes": g.changes.map { ["a": $0.area.rawValue, "p": $0.path, "o": $0.orig ?? "", "c": $0.code] },
                       "branches": g.branches.map { b -> [String: Any] in
                           ["name": b.name, "cur": b.current, "remote": b.remote, "up": b.upstream, "ahead": b.ahead,
                            "behind": b.behind, "gone": b.gone, "at": Int(b.date.timeIntervalSince1970), "subj": b.subject]
                       },
                       "head": g.headHash ?? "", "lanes": g.graphWidth,
                       "commits": g.commits.prefix(300).enumerated().map { i, c -> [String: Any] in
                           var o: [String: Any] = ["h": c.hash, "s": c.short, "au": c.author, "at": Int(c.date.timeIntervalSince1970),
                                                   "refs": c.refs.filter { !$0.hasSuffix("/HEAD") }, "subj": c.subject]
                           // 앱이 계산한 그래프 한 줄: 점의 열과 선분 [x1, y1, x2, y2, 색]
                           if i < g.graph.count {
                               o["col"] = g.graph[i].col
                               o["segs"] = g.graph[i].segs.map { [Double($0.x1), $0.y1, Double($0.x2), $0.y2, Double($0.color)] }
                           }
                           return o
                       }])
            }
        case "commit":
            guard let path = m["path"] as? String, repos.contains(path), let hash = m["hash"] as? String,
                  hash.count >= 7, hash.allSatisfy(\.isHexDigit) else { return }
            let g = t.gitModel(path)
            Task { @MainActor in
                let files = await g.files(of: hash)
                let msg = await g.message(of: hash)
                reply(["path": path, "hash": hash, "message": msg,
                       "files": files.map { ["a": $0.area.rawValue, "p": $0.path, "o": $0.orig ?? "", "c": $0.code] }])
            }
        case "diff":
            guard let path = m["path"] as? String, repos.contains(path), let file = m["file"] as? String,
                  let area = (m["a"] as? String).flatMap(GitChange.Area.init(rawValue:)) else { return }
            let g = t.gitModel(path)
            let hash = m["hash"] as? String
            Task { @MainActor in
                // 목록에 실제로 있는 변경만 (아무 파일이나 읽지 못하게)
                let list: [GitChange]
                if area == .commit, let hash, hash.allSatisfy(\.isHexDigit) { list = await g.files(of: hash) } else { list = g.changes }
                guard let c = list.first(where: { $0.area == area && $0.path == file }) else { return }
                let text = await g.diff(c, commit: area == .commit ? hash : nil)
                let parsed = await Task.detached { ParsedDiff(text) }.value
                let lines: [[Any]] = parsed.lines.prefix(5000).map { l in
                    let k: String
                    switch l.kind { case .meta: k = "m"; case .hunk: k = "h"; case .add: k = "+"; case .del: k = "-"; case .ctx: k = " " }
                    return [k, l.old ?? 0, l.new ?? 0, l.text]
                }
                reply(["path": path, "file": file, "a": area.rawValue, "lines": lines,
                       "truncated": parsed.truncated || parsed.lines.count > 5000])
            }
        default: break
        }
    }

    @MainActor func sendLists(side: [String: Any]) {
        if lastSide != side as NSDictionary {
            lastSide = side as NSDictionary
            socket.send(side.merging(["t": "side"]) { a, _ in a })
        }
        if let tab { sendStat(tab) }
        sendSub()
    }

    /// 웹 서브에이전트 패널에서 보고 있는 서브에이전트 (탭 id, 서브에이전트 id). 기록이 바뀌면 보낸다
    private var subWatch: (tab: String, agent: String)?
    private var lastSub: [SubagentEntry]?

    @MainActor private func sendSub() {
        guard let w = subWatch, let t = AppModel.shared.tabs.first(where: { $0.id == w.tab }) else { return }
        let list = t.subEntries[w.agent] ?? []
        guard list != lastSub else { return }
        lastSub = list
        let kind: (SubagentEntry.Kind) -> String = { k in
            switch k { case .task: "task"; case .text: "text"; case .tool: "tool"; case .result: "result"; case .report: "report" }
        }
        // 결과는 길 수 있어 웹에는 앞부분만 보낸다
        let items: [[String: Any]] = list.suffix(200).map { e in
            ["k": kind(e.kind), "s": e.kind == .result && e.text.count > 1500 ? String(e.text.prefix(1500)) + "\n…" : e.text]
        }
        socket.send(["t": "sub", "id": w.tab, "agent": w.agent, "items": items])
    }

    /// 보고 있는 세션의 상태 막대 (앱 터미널 아래 막대와 같은 값). 바뀌었을 때만 보낸다
    @MainActor private func sendStat(_ t: SessionTab) {
        let model = AppModel.shared
        let s = model.sessionStatus[t.sessionId]
        let dir = s?.currentDir ?? t.cwd
        model.refreshGit(dir: dir)  // 같은 폴더는 5초에 한 번까지만 읽는다
        var o: [String: Any] = ["t": "stat", "id": t.id, "dir": shortPath(dir), "has": s != nil,
                                "arts": RemoteConversation.artifacts(t.artifacts)]
        if let g = model.gitInfo[dir] { o["git"] = ["b": g.branch, "n": g.changed, "up": g.ahead, "down": g.behind] as [String: Any] }
        if let s {
            o["model"] = s.model
            o["pct"] = s.contextPercent.map { Int($0.rounded()) }
            o["used"] = s.contextTokens
            o["size"] = s.contextSize
            o["cost"] = s.costUSD
            o["ms"] = s.durationMs
            o["api"] = s.apiDurationMs
            o["add"] = s.linesAdded
            o["del"] = s.linesRemoved
            o["style"] = s.outputStyle
            o["ver"] = s.version
        }
        guard lastStat != o as NSDictionary else { return }
        lastStat = o as NSDictionary
        socket.send(o)
    }

    @MainActor private func received(_ text: String) {
        guard !closed else { return }
        if early != nil { early?.append(text); return }
        guard let m = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return }
        let model = AppModel.shared
        switch m["t"] as? String {
        case "vis":
            visible = m["on"] as? Bool ?? true
        case "view":
            let t = model.tabs.first { $0.id == m["id"] as? String }
            if t !== tab { want = nil }
            tab = t
            lastFit = nil
            RemoteHub.shared.resolveSizes()
            watch(t)
            lastStat = nil
            if let t { sendStat(t) }
        case "follow":
            // 대화 탭을 보는 동안 1.5초마다 기록 파일이 늘었는지 보고 새 대화를 보낸다
            follow?.cancel()
            follow = nil
            guard let t = model.tabs.first(where: { $0.id == m["id"] as? String }) else { return }
            let id = t.id, sid = t.sessionId, root = model.profile(t.profileId).projectsDir, socket = socket
            follow = Task { @MainActor in
                var file: URL?
                var reader: Conversation.Reader?
                var size = -1
                var sent = false
                while !Task.isCancelled {
                    if file == nil { file = await Task.detached { Transcript.file(sessionId: sid, in: root) }.value }
                    if let url = file, let now = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, now != size {
                        size = now
                        let r = reader ?? Conversation.Reader(url)
                        reader = r
                        let payload = await Task.detached(priority: .userInitiated) {
                            RemoteConversation.items(r.read().items)
                        }.value
                        guard !Task.isCancelled else { return }
                        socket.send(payload.merging(["t": "wconv", "id": id]) { a, _ in a })
                        sent = true
                    } else if !sent {
                        socket.send(["t": "wconv", "id": id, "items": [], "omitted": 0, "none": true])
                        sent = true
                    }
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                }
            }
        case "git":
            git(m)
        case "resume":
            guard let p = model.past.first(where: { $0.sessionId == m["id"] as? String }) else {
                // 이미 열렸으면 그 탭으로
                if let t = model.tabs.first(where: { $0.sessionId == m["id"] as? String }) { socket.send(["t": "opened", "id": t.id]) }
                return
            }
            model.resume(p)
            if let t = model.tabs.first(where: { $0.sessionId == p.sessionId }) { opened(t) }
        case "list":
            // 최근 세션 / 전체 세션 화면의 목록
            guard let pid = m["profile"] as? String else { return }
            let all = m["all"] as? Bool ?? false
            let rows = RemoteConversation.list(model.pastSessions(all: all, profileId: pid), all: all,
                                               recent: m["recent"] as? Bool ?? false, artifacts: model.artifactCounts)
            // 앱의 전체 세션 화면에서 접어 둔 폴더 (웹은 처음 모양만 따르고 저장하지 않는다)
            let collapsed = (UserDefaults.standard.string(forKey: "historyCollapsed") ?? "").split(separator: "\n").map(String.init)
            socket.send(["t": "list", "key": m["key"] as? String ?? "", "rows": rows, "collapsed": collapsed])
        case "conv":
            // 지난 세션 대화 내용. 기록 파일 읽기는 메인 밖에서
            guard let p = model.past.first(where: { $0.sessionId == m["id"] as? String }) else {
                socket.send(["t": "error", "message": "지난 세션을 찾지 못했어요."]); return
            }
            let socket = socket
            Task.detached(priority: .userInitiated) { socket.send(RemoteConversation.conversation(p)) }
        case "search":
            let q = (m["q"] as? String ?? "").lowercased().trimmingCharacters(in: .whitespaces)
            guard !q.isEmpty else { return }
            let names = Dictionary(uniqueKeysWithValues: model.profiles.map { ($0.id, $0.name) })
            let many = model.profiles.count > 1
            let rows: [[String: Any]] = model.past.lazy
                .filter { ($0.displayName + " " + $0.cwd).lowercased().contains(q) }
                .prefix(50)
                .map { p in RemoteConversation.session(p).merging(["profile": many ? names[p.profileId] ?? "" : ""]) { a, _ in a } }
            socket.send(["t": "found", "q": m["q"] as? String ?? "", "rows": rows])
        case "reopen":
            guard let t = model.tabs.first(where: { $0.id == m["id"] as? String }) else { return }
            model.reopen(t)
            opened(t)
        case "sub":
            // 서브에이전트 패널: 고른 서브에이전트의 기록을 받아 본다 (빈 값이면 그만 받기)
            if let id = m["id"] as? String, let a = m["agent"] as? String, !id.isEmpty, !a.isEmpty {
                subWatch = (id, a)
            } else {
                subWatch = nil
            }
            lastSub = nil
            sendSub()
        case "manual":
            // 연주 세션 직접 조작 켜기·끄기 (앱의 배너 버튼과 같다)
            guard let t = model.tabs.first(where: { $0.id == m["id"] as? String }), t.parentId != nil else { return }
            t.manual = m["on"] as? Bool ?? !t.manual
            RemoteHub.shared.tick()
        case "key":
            // 지휘 세션이 부리는 연주 세션은 읽기 전용
            guard let tab, tab.running, !tab.locked, let k = m["k"] as? String else { return }
            RemoteInput.key(k, to: tab.terminal)
        case "text":
            guard let tab, tab.running, !tab.locked, let s = m["s"] as? String else { return }
            RemoteInput.text(s, enter: m["enter"] as? Bool ?? false, now: m["now"] as? Bool ?? false, to: tab.terminal)
        case "fit":
            guard let tab else { return }
            if let c = m["cols"] as? Int, let r = m["rows"] as? Int {
                want = (min(max(c, 30), 240), min(max(r, 12), 100))
                wantDark = m["dark"] as? Bool
                RemoteHub.shared.fit(self, tab, take: m["take"] as? Bool ?? false)
            } else {
                want = nil
                RemoteHub.shared.resolveSizes()
            }
        case "wheel":
            guard let tab, tab.running, let n = m["n"] as? Int else { return }
            RemoteInput.wheel(n, to: tab.terminal)
        default: break
        }
    }

    @MainActor private func opened(_ t: SessionTab) {
        if let e = t.startError { socket.send(["t": "error", "message": e]) }
        socket.send(["t": "opened", "id": t.id])
    }

    private func watch(_ t: SessionTab?) {
        let terminal = t?.terminal
        socket.queue.async { self.feed = terminal.map(RemoteTerminalFeed.init) }
    }

    /// 터미널 칸 수를 이 화면에 맞춘다 (Mac 화면의 터미널도 같이 좁아진다)
    @MainActor fileprivate func applySize(_ t: SessionTab) {
        guard let want else { return }
        let v = t.terminal
        // 칸 크기는 글꼴에서 정확히 알 수 없어, 어림으로 맞추고 모자라거나 남으면 다시 맞춘다
        for _ in 0..<4 {
            let d = v.terminalDimensions
            if d.cols == want.cols, d.rows == want.rows { return }
            let best = v.getOptimalFrameSize()
            let cell = NSSize(width: ("W" as NSString).size(withAttributes: [.font: v.font]).width, height: best.height / CGFloat(max(d.rows, 1)))
            var size = v.frame.size
            if d.cols != want.cols { size.width = best.width + CGFloat(want.cols - d.cols) * cell.width + cell.width / 2 }
            if d.rows != want.rows { size.height = (CGFloat(want.rows) + 0.5) * cell.height }
            let y = v.superview.map { $0.isFlipped ? 0 : $0.bounds.height - size.height } ?? 0
            v.frame = NSRect(x: 0, y: y, width: size.width, height: size.height)
        }
    }

    /// 지금 누구 화면에 맞춰져 있는지. 바뀌었을 때만 보낸다
    @MainActor fileprivate func sendFit(own: Bool, by: String?) {
        let o: [String: Any] = ["t": "fit", "own": own, "by": by ?? ""]
        guard lastFit != o as NSDictionary else { return }
        lastFit = o as NSDictionary
        socket.send(o)
    }
}
