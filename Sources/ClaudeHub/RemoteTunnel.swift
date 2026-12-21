import Foundation

/// 원격 접속(실험실)의 바깥 길. Tailscale·cloudflared 를 앱이 보이지 않게 실행하고, 주소를 알아내고, 끊기면 다시 잇는다.
/// 한 번에 하나만 쓴다: 방법과 설정은 꺼져 있을 때만 바꾼다
@MainActor
final class RemoteTunnel: ObservableObject {
    enum Method: String, CaseIterable, Identifiable {
        case tailscale, funnel, cloudflare, quick
        var id: String { rawValue }
        /// "…로" / "…으로" (받침이 있고 ㄹ 이 아니면 으로)
        var titleBy: String {
            guard let v = title.unicodeScalars.last?.value, (0xac00...0xd7a3).contains(v) else { return title + "로" }
            return title + ([0, 8].contains((v - 0xac00) % 28) ? "로" : "으로")
        }
        var title: String {
            switch self {
            case .tailscale: "Tailscale Serve"
            case .funnel: "Tailscale Funnel"
            case .cloudflare: "Cloudflare 도메인"
            case .quick: "Cloudflare 임시"
            }
        }
    }

    /// 지금 상태
    enum Link: Equatable {
        case off
        case working(String)
        /// 사용자가 웹에서 허용해야 이어짐 (Tailscale Funnel·HTTPS 켜기)
        case action(String, URL)
        case ok
        /// 앞단 로그인(Cloudflare Access 등) 화면이 나와 끝까지 확인하지 못함
        case gated
        case failed(String)
        /// 내 도메인 이름에 이미 다른 DNS 레코드가 있음 (다른 Mac 의 터널 등). 확인을 받고 이 Mac 으로 바꿀 수 있다
        case taken(String)
    }

    struct Settings: Codable, Equatable {
        var method = Method.tailscale.rawValue
        /// Cloudflare 에 등록한 내 도메인 아래 쓸 주소 (예: hub.example.com)
        var domain = ""
        /// 앞선 시험판이 남긴 값 (지금은 method 의 funnel)
        var funnel: Bool?
    }

    @Published var settings = Settings() { didSet { if settings != oldValue { onChange?() } } }
    var method: Method {
        get { Method(rawValue: settings.method) ?? .tailscale }
        set { settings.method = newValue.rawValue }
    }
    @Published private(set) var link: Link = .off
    /// 밖에서 접속하는 주소
    struct Address: Equatable {
        var scheme = "https"
        var host: String
        /// 같은 곳을 가리키는 긴 이름 (MagicDNS 짧은 이름을 쓸 때의 ….ts.net)
        var alias: String?
        /// 주소 뒤의 경로. "" 또는 "/claude-hub"
        var base = ""
        var url: String { scheme + "://" + host + base + "/" }
        func matches(_ h: String) -> Bool { h == host || h == alias }
    }
    @Published private(set) var address: Address?
    /// Tailscale Serve 에서 쓰는 경로. 같은 포트(443·80)에 다른 서비스를 경로로 나눠 같이 열 수 있다
    nonisolated static let servePath = "/claude-hub"
    /// https 로 열었을 때 http 로 들어온 요청을 받는 서버 경로 (https 주소로 돌려보낸다)
    nonisolated static let toHTTPS = "/__https"
    /// Tailscale Serve 를 http 로 열었음 (tailnet 에 HTTPS 인증서가 꺼져 있어서)
    @Published private(set) var plainHTTP = false
    /// cloudflared 로그인 화면을 띄워 둔 상태
    @Published private(set) var loggingIn = false
    /// 로그인·설치 확인을 다시 그리게 한다
    @Published private(set) var checked = 0

    /// 설정이 바뀜 (저장용)
    var onChange: (() -> Void)?
    /// 주소가 바뀜 (이미 만든 QR 은 다른 곳을 가리킨다)
    var onHost: (() -> Void)?

    private let port: UInt16
    private var probeId = ""
    private var child: TunnelProcess?
    private var login: TunnelProcess?
    private var work: Task<Void, Never>?
    private var probing: Task<Void, Never>?
    /// 켜고 끌 때마다 바뀐다. 앞서 실행한 것의 늦은 소식을 버린다
    private var generation = 0
    private var failures = 0
    private static let maxFailures = 6
    /// 사용자가 확인함: 다음 연결에서 한 번만 있던 DNS 레코드를 이 터널로 바꾼다
    private var overwriteHost: String?

    init(port: UInt16) { self.port = port }

    // MARK: 켜고 끄기

    func start(probeId: String) {
        stop()
        self.probeId = probeId
        failures = 0
        connect()
    }

    /// 터널을 끈다. 프로세스는 잠시 뒤 끝난다 (running 으로 확인)
    func stop() {
        generation += 1
        work?.cancel()
        probing?.cancel()
        child?.stop()
        login?.stop()
        loggingIn = false
        setAddress(nil)
        link = .off
    }

    /// 아직 끝나지 않은 프로세스가 있는지 (앱을 끌 때 기다린다)
    var running: Bool { child?.running == true || login?.running == true }

    func retry() {
        guard link != .off else { return }
        start(probeId: probeId)
    }

    /// 이미 쓰고 있는 주소를 이 Mac 으로 가져온다 (사용자 확인을 받은 뒤에만 부른다)
    func takeOver() {
        guard case .taken(let name) = link else { return }
        overwriteHost = name
        start(probeId: probeId)
    }

    private func setAddress(_ a: Address?) {
        guard address != a else { return }
        address = a
        onHost?()
    }

    private func connect() {
        generation += 1
        let gen = generation
        let old = child
        link = .working("연결을 준비하는 중…")
        work = Task { [weak self] in
            // 앞의 터널이 다 끝난 뒤에 켠다 (같은 포트 설정이 겹치지 않게)
            while old?.running == true, !Task.isCancelled { try? await Task.sleep(nanoseconds: 100_000_000) }
            guard let self, !Task.isCancelled, gen == self.generation else { return }
            switch self.method {
            case .tailscale: await self.connectTailscale(gen, funnel: false)
            case .funnel: await self.connectTailscale(gen, funnel: true)
            case .cloudflare: await self.connectCloudflare(gen)
            case .quick: self.connectQuick(gen)
            }
        }
    }

    /// 다시 해 볼 만한 실패면 조금씩 늘려 가며 다시 잇고, 여러 번 이어서 실패하면 멈춘다
    private func failed(_ why: String, gen: Int, again: Bool) {
        guard gen == generation else { return }
        probing?.cancel()
        failures += 1
        guard again, failures < Self.maxFailures else { link = .failed(why); return }
        let delay = [2, 5, 10, 30, 60][min(failures - 1, 4)]
        link = .working("\(why)\n\(delay)초 뒤 다시 연결해요.")
        work = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000)
            guard let self, !Task.isCancelled, gen == self.generation else { return }
            self.connect()
        }
    }

    private func launch(_ tool: URL, _ args: [String], off: [String] = [], gen: Int, line: @escaping @MainActor (String) -> Void) {
        var last = ""
        child = TunnelProcess(tool, args, off: off) { [weak self] text in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, gen == self.generation else { return }
                    if let e = Self.errorText(text) { last = e }
                    line(text)
                }
            }
        } onExit: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, gen == self.generation else { return }
                    self.setAddress(nil)
                    let why = last.isEmpty ? "터널이 꺼졌어요."
                        : last.contains("Funnel") ? "이 Tailscale 네트워크에서 Funnel 이 허용돼 있지 않아요. 네트워크 관리자가 Tailscale 관리 화면에서 허용해야 해요."
                        : last.contains("quick Tunnel") ? "임시 주소를 받지 못했어요. 이 네트워크에서 막고 있을 수 있어요."
                        : "터널이 꺼졌어요: \(last)"
                    // 임시 주소 발급이 막힌 곳에서는 한 번만 더 해 보고 멈춘다
                    self.failed(why, gen: gen, again: !last.contains("already exists") && !last.contains("Funnel") && !(last.contains("quick Tunnel") && self.failures >= 1))
                }
            }
        }
        if child == nil { failed("\(tool.lastPathComponent) 를 실행하지 못했어요.", gen: gen, again: false) }
    }

    // MARK: Tailscale

    private func connectTailscale(_ gen: Int, funnel: Bool) async {
        guard let tool = Self.tool("tailscale") else { return failed("Tailscale 이 설치돼 있지 않아요.", gen: gen, again: false) }
        let r = await TunnelProcess.run(tool, ["status", "--json"], timeout: 10)
        guard gen == generation else { return }
        let o = (try? JSONSerialization.jsonObject(with: r.out)) as? [String: Any]
        let name = ((o?["Self"] as? [String: Any])?["DNSName"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        guard o?["BackendState"] as? String == "Running", name.hasSuffix(".ts.net") else {
            // 로그인 직후에는 Tailscale 이 이 앱보다 늦게 켜질 수 있어 다시 해 본다
            return failed("Tailscale 이 연결돼 있지 않아요. 메뉴 막대의 Tailscale 에서 로그인하고 켜 주세요.", gen: gen, again: true)
        }
        link = .working("Tailscale 로 여는 중…")
        let address: Address, on: [String], off: [String]
        if funnel {
            // 공개 여부는 포트 전체에 걸리므로 다른 서비스와 섞지 않는다.
            // --bg 없이 실행하면 프로세스가 끝날 때 설정도 같이 사라지고, 이미 쓰는 포트면 거절한다
            address = Address(host: name)
            on = ["funnel", "--yes", String(port)]
            off = []
        } else {
            guard (o?["CurrentTailnet"] as? [String: Any])?["MagicDNSEnabled"] as? Bool == true else {
                return failed("Tailscale 의 MagicDNS 가 꺼져 있어요. Tailscale 관리 화면의 DNS 에서 켜 주세요.", gen: gen, again: false)
            }
            // tailnet 에 HTTPS 인증서가 켜져 있으면(CertDomains) https 로 연다. 브라우저가 안전한 페이지로 봐야
            // 앱처럼 설치·알림 같은 기능을 쓸 수 있다. 꺼져 있으면 http 로 연다 (tailnet 안은 이미 암호화돼 있다).
            // 같은 포트를 경로로 나눠 쓰려면 --bg 여야 하고, 끌 때 이 경로만 지운다
            let certs = (o?["CertDomains"] as? [String] ?? []).map { $0.lowercased() }
            let https = certs.contains(name)
            let short = String(name.prefix { $0 != "." })
            plainHTTP = !https
            address = https
                ? Address(scheme: "https", host: name, alias: short, base: Self.servePath)
                : Address(scheme: "http", host: short, alias: name, base: Self.servePath)
            let set = "--set-path=" + Self.servePath
            // 예전 버전의 http 설정이나 앱이 갑자기 꺼져 남은 이 앱의 설정을 먼저 지운다
            await clearServe(tool, name: name, port: 80)
            await clearServe(tool, name: name, port: 443)
            guard gen == generation else { return }
            if https {
                // http(짧은 이름 포함)로 들어오면 서버의 \(Self.toHTTPS) 로 보내 https 주소로 돌려보낸다
                let r = await TunnelProcess.run(tool, ["serve", "--bg", "--yes", "--http=80", set, "http://127.0.0.1:\(port)\(Self.toHTTPS)"], timeout: 15)
                guard gen == generation else {
                    _ = await TunnelProcess.run(tool, ["serve", "--yes", "--http=80", set, "off"], timeout: 10)
                    return
                }
                if !r.ok { NSLog("Claude Hub: http→https 설정 실패 \(r.error)") }
                on = ["serve", "--bg", "--yes", "--https=443", set, String(port)]
                off = ["serve", "--yes", "--https=443", set, "off", TunnelProcess.then, "serve", "--yes", "--http=80", set, "off"]
            } else {
                on = ["serve", "--bg", "--yes", "--http=80", set, String(port)]
                off = ["serve", "--yes", "--http=80", set, "off"]
            }
        }
        launch(tool, on, off: off, gen: gen) { [weak self] text in
            guard let self else { return }
            if let r = text.range(of: #"https://login\.tailscale\.com/\S+"#, options: .regularExpression), let url = URL(string: String(text[r])) {
                self.link = .action("Tailscale 에서 이 기능을 허용해야 해요. 허용하면 자동으로 이어져요.", url)
            } else if funnel ? text.contains("Available") : text == TunnelProcess.holding {
                self.openedTailscale(address, tool, funnel: funnel, gen: gen)
            }
        }
    }

    /// 이 앱 서버로 이어진 servePath 설정이 그 포트에 남아 있으면 지운다 (다른 서비스의 설정은 건드리지 않는다)
    private func clearServe(_ tool: URL, name: String, port other: Int) async {
        let r = await TunnelProcess.run(tool, ["serve", "status", "--json"], timeout: 10)
        let web = ((try? JSONSerialization.jsonObject(with: r.out)) as? [String: Any])?["Web"] as? [String: Any]
        let handler = ((web?["\(name):\(other)"] as? [String: Any])?["Handlers"] as? [String: Any])?[Self.servePath] as? [String: Any]
        guard let proxy = handler?["Proxy"] as? String, proxy.contains("127.0.0.1:\(port)") else { return }
        _ = await TunnelProcess.run(tool, ["serve", "--yes", other == 443 ? "--https=443" : "--http=80", "--set-path=" + Self.servePath, "off"], timeout: 10)
    }

    /// 이 Mac 에서 자기 Tailscale 주소로 접속하면 Tailscale 을 거치지 않고 이 Mac 의 다른 서버(80 포트의 nginx 등)에 닿는다.
    /// 그래서 접속해 보는 대신 Tailscale 에 등록된 설정을 본다
    private func openedTailscale(_ new: Address, _ tool: URL, funnel: Bool, gen: Int) {
        guard address != new else { return }
        setAddress(new)
        guard !funnel else { link = .ok; failures = 0; return }  // Funnel 은 열린 뒤에만 주소를 출력한다
        probing?.cancel()
        probing = Task { [weak self] in
            let r = await TunnelProcess.run(tool, ["serve", "status", "--json"], timeout: 10)
            guard let self, !Task.isCancelled, gen == self.generation else { return }
            let web = ((try? JSONSerialization.jsonObject(with: r.out)) as? [String: Any])?["Web"] as? [String: Any]
            // Tailscale 설정은 긴 이름(….ts.net)으로 적힌다
            let full = new.host.contains(".") ? new.host : new.alias ?? new.host
            let here = web?["\(full):\(new.scheme == "https" ? 443 : 80)"] as? [String: Any]
            let handler = (here?["Handlers"] as? [String: Any])?[new.base] as? [String: Any]
            if (handler?["Proxy"] as? String)?.hasSuffix(":\(self.port)") == true {
                self.link = .ok
                self.failures = 0
            } else {
                self.link = .failed("Tailscale 에 \(new.base) 경로가 등록되지 않았어요.")
            }
        }
    }

    // MARK: Cloudflare

    /// 도메인 칸에서 호스트만 꺼낸다 (https://, 경로, 공백을 넣어도 된다)
    var domainHost: String? {
        let raw = settings.domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !raw.isEmpty, let h = URLComponents(string: raw.contains("://") ? raw : "https://" + raw)?.host,
              h.contains("."), !h.hasPrefix("-"), !h.hasPrefix("."), !h.hasSuffix("."),
              h.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 46 || $0 == 45 }) else { return nil }
        return h
    }

    private static var cloudflareDir: URL {
        (Paths.simulatedHome.map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser)
            .appendingPathComponent(".cloudflared")
    }
    static var cloudflareLoggedIn: Bool {
        FileManager.default.fileExists(atPath: cloudflareDir.appendingPathComponent("cert.pem").path)
    }

    /// 사용자의 ~/.cloudflared/config.yml 에 적힌 다른 터널 설정이 섞이지 않게 앱 전용 설정 파일을 쓴다
    private func configFile() -> String {
        let f = Paths.supportDir.appendingPathComponent("cloudflared.yml")
        try? FileManager.default.createDirectory(at: Paths.supportDir, withIntermediateDirectories: true)
        try? Data("no-autoupdate: true\n".utf8).write(to: f, options: .atomic)
        return f.path
    }

    private func connectCloudflare(_ gen: Int) async {
        guard let tool = Self.tool("cloudflared") else { return failed("cloudflared 가 설치돼 있지 않아요.", gen: gen, again: false) }
        guard let target = domainHost else { return failed("접속에 쓸 내 도메인을 넣어 주세요.", gen: gen, again: false) }
        guard Self.cloudflareLoggedIn else { return failed("Cloudflare 에 로그인해 주세요.", gen: gen, again: false) }

        // 이 Mac 에 열쇠 파일이 있는 터널을 쓴다. 같은 계정의 다른 Mac 이 만든 터널을 같이 쓰면 요청이 두 Mac 으로 나뉜다
        link = .working("Cloudflare 터널을 찾는 중…")
        let listed = await TunnelProcess.run(tool, ["tunnel", "list", "-o", "json"], timeout: 20)
        guard gen == generation else { return }
        guard listed.ok else { return failed("Cloudflare 에 연결하지 못했어요. \(listed.error)", gen: gen, again: true) }
        let tunnels = (try? JSONSerialization.jsonObject(with: listed.out)) as? [[String: Any]] ?? []
        var name = tunnels.first { t in
            guard let n = t["name"] as? String, n.hasPrefix("claude-hub"), let id = t["id"] as? String else { return false }
            return FileManager.default.fileExists(atPath: Self.cloudflareDir.appendingPathComponent(id + ".json").path)
        }?["name"] as? String
        if name == nil {
            link = .working("이 Mac 의 터널을 만드는 중…")
            let fresh = "claude-hub-" + String(format: "%06x", Int.random(in: 0...0xffffff))
            let r = await TunnelProcess.run(tool, ["tunnel", "create", fresh], timeout: 30)
            guard gen == generation else { return }
            guard r.ok else { return failed("터널을 만들지 못했어요. \(r.error)", gen: gen, again: false) }
            name = fresh
        }
        guard let name else { return }

        // 켤 때마다 확인한다: 이미 이 터널로 이어져 있으면 그대로 두고, 레코드를 지웠으면 다시 만든다
        link = .working("\(target) 을 터널에 연결하는 중…")
        let overwrite = overwriteHost == target
        overwriteHost = nil
        let r = await TunnelProcess.run(tool, ["tunnel", "route", "dns"] + (overwrite ? ["--overwrite-dns"] : []) + [name, target], timeout: 30)
        guard gen == generation else { return }
        let text = String(decoding: r.out, as: UTF8.self) + r.errText
        if !r.ok {
            // 있던 DNS 레코드는 묻지 않고 덮어쓰지 않는다
            if text.contains("already exists") { link = .taken(target); return }
            return failed("주소를 연결하지 못했어요. \(r.error)", gen: gen, again: false)
        }
        // 로그인할 때 고른 도메인이 아니면 cloudflared 가 뒤에 그 도메인을 덧붙인 주소를 만든다
        if text.lowercased().contains(target + ".") , !text.lowercased().contains(target + " ") {
            return failed("\(target) 은 Cloudflare 로그인 때 고른 도메인의 주소가 아니에요. 도메인을 확인해 주세요.", gen: gen, again: false)
        }

        link = .working("Cloudflare 에 연결하는 중…")
        launch(tool, ["tunnel", "--config", configFile(), "--grace-period", "1s", "run", "--url", "http://127.0.0.1:\(port)", name], gen: gen) { [weak self] text in
            if text.contains("Registered tunnel connection") { self?.opened(Address(host: target), gen: gen, wait: 2) }
        }
        giveUpIfBlocked(gen)
    }

    /// cloudflared 는 터널 포트(7844)가 막힌 네트워크에서 말없이 계속 다시 시도한다. 40초 안에 이어지지 않으면 멈추고 알려 준다
    private func giveUpIfBlocked(_ gen: Int) {
        let seconds = Paths.isTest ? 3.0 : 40
        work = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
            guard let self, !Task.isCancelled, gen == self.generation, self.address == nil, case .working = self.link else { return }
            self.generation += 1
            self.child?.stop()
            self.link = .failed("Cloudflare 터널에 연결하지 못했어요. 이 네트워크에서 터널 포트(7844)를 막고 있을 수 있어요. 다른 네트워크에서 다시 해 보거나 Tailscale 을 쓰세요.")
        }
    }

    private func connectQuick(_ gen: Int) {
        guard let tool = Self.tool("cloudflared") else { return failed("cloudflared 가 설치돼 있지 않아요.", gen: gen, again: false) }
        link = .working("임시 주소를 받는 중…")
        var given: String?
        launch(tool, ["tunnel", "--config", configFile(), "--grace-period", "1s", "--url", "http://127.0.0.1:\(port)"], gen: gen) { [weak self] text in
            if given == nil { given = Self.quickHost(text) }
            // 새 주소는 DNS 에 퍼지는 데 몇 초 걸린다. 너무 일찍 찾으면 "없는 주소"로 한동안 기억된다
            if text.contains("Registered tunnel connection"), let given { self?.opened(Address(host: given), gen: gen, wait: 5) }
        }
        giveUpIfBlocked(gen)
    }

    /// cloudflared 출력에서 임시 주소를 뽑는다 (오류 문구에 나오는 api.trycloudflare.com 은 아니다)
    nonisolated static func quickHost(_ line: String) -> String? {
        guard let r = line.range(of: #"https://[a-z0-9-]+\.trycloudflare\.com"#, options: .regularExpression) else { return nil }
        let host = String(line[r].dropFirst("https://".count))
        return host == "api.trycloudflare.com" ? nil : host
    }

    /// cloudflared 로그인: 브라우저에서 도메인을 고르는 화면이 열린다
    func loginCloudflare() {
        guard !loggingIn, let tool = Self.tool("cloudflared") else { return }
        loggingIn = true
        login = TunnelProcess(tool, ["tunnel", "login"]) { _ in } onExit: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.loggingIn = false
                    self?.checked += 1
                }
            }
        }
        if login == nil { loggingIn = false }
    }
    func cancelLogin() { login?.stop() }
    func recheck() { checked += 1 }

    // MARK: 주소 확인

    /// 터널이 열렸다. 그 주소로 이 Mac 의 서버에 닿는지 확인한다
    private func opened(_ new: Address, gen: Int, wait: Double) {
        guard gen == generation, address != new else { return }  // 연결이 여러 개라 같은 소식이 여러 번 온다
        setAddress(new)
        link = .working("주소가 열리는지 확인하는 중…")
        probing?.cancel()
        let want = probeId
        probing = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
            var tries = 0
            while !Task.isCancelled {
                let result = await Self.probe(new.url, want)
                guard let self, !Task.isCancelled, gen == self.generation else { return }
                if case .failed = result {} else {
                    self.link = result
                    self.failures = 0
                    return
                }
                tries += 1
                // 1분 넘게 안 되면 이유를 보여 주고 천천히 계속 본다
                if tries >= 12 { self.link = result }
                try? await Task.sleep(nanoseconds: (tries >= 12 ? 30 : 5) * 1_000_000_000)
            }
        }
    }

    private nonisolated static func probe(_ base: String, _ want: String) async -> Link {
        // 시험에서는 가짜 터널이라 밖으로 나가지 않는다
        if Paths.isTest { return ProcessInfo.processInfo.environment["CLAUDE_HUB_PROBE"] == "fail" ? .failed("시험: 닿지 않음") : .ok }
        guard let url = URL(string: base + "api/probe") else { return .failed("주소가 올바르지 않아요.") }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8))
            let http = response as? HTTPURLResponse
            if let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], o["id"] as? String == want { return .ok }
            if http?.url?.host?.hasSuffix("cloudflareaccess.com") == true { return .gated }
            return .failed("터널은 켜졌지만 이 주소가 이 Mac 으로 이어지지 않아요 (HTTP \(http?.statusCode ?? 0)).")
        } catch let e as URLError {
            switch e.code {
            case .cannotFindHost, .dnsLookupFailed: return .failed("터널은 켜졌지만 주소를 아직 찾을 수 없어요. 네트워크에서 막고 있을 수도 있어요.")
            case .timedOut: return .failed("터널은 켜졌지만 응답이 없어요. 네트워크에서 막고 있을 수도 있어요.")
            default: return .failed("터널은 켜졌지만 연결하지 못했어요: \(e.localizedDescription)")
            }
        } catch { return .failed("연결하지 못했어요: \(error.localizedDescription)") }
    }

    // MARK: 도구

    nonisolated static func tool(_ name: String) -> URL? {
        var paths = ["/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)"]
        if name == "tailscale" { paths.insert("/Applications/Tailscale.app/Contents/MacOS/Tailscale", at: 0) }
        // 시험 인스턴스가 진짜 터널을 열지 않게 가짜 도구 폴더만 본다
        if Paths.isTest { paths = ProcessInfo.processInfo.environment["CLAUDE_HUB_TOOLS"].map { ["\($0)/\(name)"] } ?? [] }
        return paths.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    /// 출력 한 줄이 오류면 시각·등급을 뗀 글
    nonisolated static func errorText(_ line: String) -> String? {
        let s = line.trimmingCharacters(in: .whitespaces)
        if let r = s.range(of: " ERR ") { return String(s[r.upperBound...].prefix(200)) }
        if s.contains(" INF ") || s.contains(" WRN ") || s.isEmpty { return nil }
        return s.hasPrefix("Funnel") && s.contains(" not ") || s.lowercased().contains("error") || s.contains("already exists") || s.contains("failed") ? String(s.prefix(200)) : nil
    }
}

/// 보이지 않게 실행하는 터널 프로세스.
/// 앱이 쥔 파이프가 닫히면 (끄기·앱 종료·비정상 종료 모두) 감시 셸이 터널을 끝내므로 터널만 남는 일이 없다.
/// off 가 있으면 켜는 명령이 바로 끝나는 방식(tailscale serve --bg)이라, 파이프가 닫힐 때까지 기다렸다가 끄는 명령을 실행한다
final class TunnelProcess: @unchecked Sendable {
    private let process = Process()
    private let hold = Pipe()
    private var stopped = false

    /// 켜는 명령이 잘 끝나 열려 있다는 표시 (off 가 있을 때)
    static let holding = "claude-hub: holding"
    /// 끄는 명령을 여러 개 이어 쓸 때 사이에 넣는다
    static let then = "::then::"

    /// $1 = 끄는 명령의 인자 수 (0 이면 없음), 그 뒤로 끄는 명령 인자, 도구, 켜는 명령 인자
    private static let script = """
    exec 3<&0
    n=$1; shift
    off=()
    while [ "$n" -gt 0 ]; do off+=("$1"); shift; n=$((n-1)); done
    tool=$1
    "$@" 3<&- </dev/null &
    p=$!
    ( cat <&3; kill $p; sleep 2; kill -9 $p ) >/dev/null 2>&1 &
    w=$!
    wait $p
    s=$?
    kill $w 2>/dev/null
    if [ ${#off[@]} -gt 0 ]; then
      if [ $s -eq 0 ]; then echo "claude-hub: holding"; cat <&3 >/dev/null; fi
      cmd=()
      for a in "${off[@]}" "::then::"; do
        if [ "$a" = "::then::" ]; then
          [ ${#cmd[@]} -gt 0 ] && "$tool" "${cmd[@]}" </dev/null >/dev/null 2>&1
          cmd=()
        else
          cmd+=("$a")
        fi
      done
    fi
    exit 0
    """

    init?(_ tool: URL, _ args: [String], off: [String] = [], onLine: @escaping @Sendable (String) -> Void, onExit: @escaping @Sendable () -> Void) {
        let out = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = ["-c", Self.script, "claude-hub-tunnel", String(off.count)] + off + [tool.path] + args
        process.environment = Self.environment
        process.standardInput = hold
        process.standardOutput = out
        process.standardError = out
        // 세션(터미널) 프로세스가 이 끝을 물려받으면 앱이 죽어도 닫히지 않는다
        _ = fcntl(hold.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC)
        do { try process.run() } catch { return nil }
        let p = process, handle = out.fileHandleForReading
        Thread.detachNewThread {
            var buffer = Data()
            while true {
                let d = handle.availableData
                if d.isEmpty { break }
                buffer.append(d)
                while let i = buffer.firstIndex(of: 10) {
                    onLine(String(decoding: buffer[..<i], as: UTF8.self))
                    buffer = Data(buffer[(i + 1)...])
                }
            }
            if !buffer.isEmpty { onLine(String(decoding: buffer, as: UTF8.self)) }
            p.waitUntilExit()
            onExit()
        }
    }

    var running: Bool { process.isRunning }

    /// 메인에서만 부른다
    func stop() {
        guard !stopped else { return }
        stopped = true
        try? hold.fileHandleForWriting.close()
    }

    private static var environment: [String: String] {
        // Tailscale 앱의 실행 파일을 명령줄 도구로 쓴다
        var e = ProcessInfo.processInfo.environment.merging(["TAILSCALE_BE_CLI": "1"]) { $1 }
        if let home = Paths.simulatedHome { e["HOME"] = home }
        return e
    }

    struct Output: Sendable {
        var ok = false
        var out = Data()
        var errText = ""
        /// 보여 줄 마지막 오류 한 줄
        var error: String {
            let lines = errText.split(separator: "\n").map(String.init)
            return lines.compactMap(RemoteTunnel.errorText).last ?? lines.last.map { String($0.prefix(200)) } ?? "응답이 없어요."
        }
    }

    /// 한 번 실행하고 끝나는 명령
    static func run(_ tool: URL, _ args: [String], timeout: Double) async -> Output {
        await Blocking.run(alone: true) {
            let p = Process(), out = Pipe(), err = Pipe()
            p.executableURL = tool
            p.arguments = args
            p.environment = environment
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = out
            p.standardError = err
            guard (try? p.run()) != nil else { return Output(errText: "실행하지 못했어요.") }
            let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
            final class Box: @unchecked Sendable { var data = Data() }
            let box = Box(), group = DispatchGroup()
            group.enter()
            Blocking.thread {
                box.data = err.fileHandleForReading.readDataToEndOfFile()
                group.leave()
            }
            let o = out.fileHandleForReading.readDataToEndOfFile()
            group.wait()
            p.waitUntilExit()
            killer.cancel()
            return Output(ok: p.terminationStatus == 0, out: o, errText: String(decoding: box.data, as: UTF8.self))
        }
    }
}
