import AppKit
import CryptoKit
import SwiftUI

/// 언어 서버 설치와 실행. 설치한 언어의 파일을 열 때 켜고, 한동안 쓰지 않으면 끈다.
/// 서버와 주고받는 내용은 편집기 화면(lsp.js)이 만들고 여기서는 전달만 한다
@MainActor
final class LanguageServers: ObservableObject {
    static let shared = LanguageServers()
    static let folder = Paths.supportDir.appendingPathComponent("language-servers")

    enum Status: Equatable {
        case missing, ready
        /// 진행 상황 글
        case installing(String)
        case failed(String)
    }
    @Published private(set) var status: [String: Status] = [:]
    /// 실행 중인 서버가 하는 일 (색인 등). 키는 서버 id
    @Published private(set) var activity: [String: String] = [:]
    @Published private(set) var running: Set<String> = []
    /// 안내를 닫은 언어
    @Published private(set) var hidden = Set(UserDefaults.standard.stringArray(forKey: "languageServersHidden") ?? [])
    private var processes: [String: ServerProcess] = [:]
    private var current: String?
    private var timer: Timer?
    private var nodeTask: Task<Void, Error>?

    private init() { LanguageServer.all.forEach { refresh($0) } }

    // MARK: 설치 확인

    private static func folder(_ s: LanguageServer) -> URL { folder.appendingPathComponent(s.id) }

    /// 실행 파일 (zip 은 푼 폴더). 없으면 nil
    private static func installed(_ s: LanguageServer) -> URL? {
        let dir = folder(s), fm = FileManager.default
        switch s.install {
        case .system(let name): return AppleTools.find(name)
        case .npm(_, let bin): return existing(dir.appendingPathComponent("node_modules/" + bin))
        case .go(_, let bin): return existing(dir.appendingPathComponent(bin))
        case .download(_, let zip): return zip ? existing(dir) : existing(dir.appendingPathComponent(s.id))
        }
    }
    private static func existing(_ u: URL) -> URL? { FileManager.default.fileExists(atPath: u.path) ? u : nil }

    private func refresh(_ s: LanguageServer) { status[s.id] = Self.installed(s) == nil ? .missing : .ready }

    func hide(_ s: LanguageServer) {
        hidden.insert(s.id)
        UserDefaults.standard.set(hidden.sorted(), forKey: "languageServersHidden")
    }

    // MARK: 설치

    func install(_ s: LanguageServer) {
        if case .installing = status[s.id] { return }
        if case .system = s.install {
            AppleTools.shared.install()
            return
        }
        status[s.id] = .installing("준비 중…")
        let env = AppModel.shared.toolEnvironment
        Task {
            do {
                try await Task.detached { try await Self.fetch(s, env) { t in Task { @MainActor in
                    if case .installing = LanguageServers.shared.status[s.id] { LanguageServers.shared.status[s.id] = .installing(t) }
                } } }.value
                refresh(s)
                CodeViewer.shared.reattach()
            } catch {
                status[s.id] = .failed((error as? InstallError)?.text ?? error.localizedDescription)
            }
        }
    }

    /// Apple 명령줄 도구 설치를 시작했거나 끝냈을 때 상태를 맞춘다
    func toolsChanged() {
        let tools = AppleTools.shared
        for s in LanguageServer.all.filter(\.isSystem) {
            refresh(s)
            if tools.installing { status[s.id] = .installing(AppleTools.waiting) }
            else if status[s.id] == .missing, let e = tools.error { status[s.id] = .failed(e) }
        }
        if !tools.installing { CodeViewer.shared.reattach() }
    }

    func recheck(_ s: LanguageServer) { refresh(s); CodeViewer.shared.reattach() }

    func remove(_ s: LanguageServer) {
        processes.filter { $0.value.server.id == s.id }.keys.forEach(stop)
        try? FileManager.default.removeItem(at: Self.folder(s))
        try? FileManager.default.removeItem(at: Self.folder.appendingPathComponent("cache/" + s.id))
        refresh(s)
        removeUnusedNode()
    }

    private struct InstallError: Error { let text: String }

    /// 임시 폴더에 다 받은 뒤에 제자리로 옮긴다 (중간에 끊겨도 반쯤 설치된 것이 남지 않게)
    private nonisolated static func fetch(_ s: LanguageServer, _ env: [String: String], _ progress: @escaping (String) -> Void) async throws {
        if let n = s.needs, which(n.command, env) == nil { throw InstallError(text: "\(s.name) 개발 도구가 필요해요. \(n.site) 에서 설치한 뒤 다시 눌러 주세요. (\(n.command) 명령이 없어요)") }
        let fm = FileManager.default
        let tmp = await folder.appendingPathComponent(".tmp-\(s.id)-\(UUID().uuidString.prefix(8))")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        switch s.install {
        case .system: return
        case .npm(let packages, _):
            try await LanguageServers.shared.prepareNode(progress)
            progress("내려받는 중…")
            var e = nodeEnvironment(env)
            e["PATH"] = nodeFolder.appendingPathComponent("bin").path + ":/usr/bin:/bin:/usr/sbin:/sbin"
            // 사용자의 npm 설정(.npmrc)과 캐시도 쓰지 않는다 (없는 파일을 가리킨다. npm 은 두 경로가 같으면 거부한다)
            e["npm_config_userconfig"] = tmp.appendingPathComponent(".no-user-npmrc").path
            e["npm_config_globalconfig"] = tmp.appendingPathComponent(".no-global-npmrc").path
            let cache = tmp.appendingPathComponent(".npm-cache")
            defer { try? fm.removeItem(at: cache) }
            e["npm_config_cache"] = cache.path
            // 받은 패키지의 설치 스크립트는 실행하지 않는다
            try run(nodeProgram, [nodeFolder.appendingPathComponent("lib/node_modules/npm/bin/npm-cli.js").path, "install", "--prefix", tmp.path, "--ignore-scripts", "--no-audit", "--no-fund", "--loglevel", "error"] + packages, e, tmp)
        case .go(let module, _):
            guard let go = which("go", env) else { return }
            progress("내려받아 만드는 중… (1~2분)")
            var e = env
            e["GOBIN"] = tmp.path
            try run(go, ["install", module], e, fm.homeDirectoryForCurrentUser)
        case .download(let files, let zip):
            let packed = try await download(files[LanguageServer.isARM ? 0 : 1], to: tmp, progress)
            progress("푸는 중…")
            if zip {
                try run(URL(fileURLWithPath: "/usr/bin/ditto"), ["-xk", packed.path, tmp.path], env, tmp)
                try fm.removeItem(at: packed)
                // 압축에 실행 권한이 빠져 있을 수 있다
                for f in fm.subpaths(atPath: tmp.path) ?? [] where f.contains("/jre/") && (f.contains("/bin/") || f.hasSuffix("/jspawnhelper")) {
                    try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tmp.appendingPathComponent(f).path)
                }
            } else {
                try run(URL(fileURLWithPath: "/usr/bin/gunzip"), [packed.path], env, tmp)
                let out = tmp.appendingPathComponent(s.id)
                try fm.moveItem(at: packed.deletingPathExtension(), to: out)
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: out.path)
            }
        }
        let dir = await folder(s)
        try? fm.removeItem(at: dir)
        try fm.moveItem(at: tmp, to: dir)
    }

    // MARK: Node.js

    /// npm 으로 받는 서버는 앱 전용 Node.js 로만 설치하고 실행한다 (Mac 에 설치된 node·npm 은 쓰지 않는다)
    private nonisolated static var nodeFolder: URL { Paths.supportDir.appendingPathComponent("language-servers/node") }
    private nonisolated static var nodeProgram: URL { nodeFolder.appendingPathComponent("bin/node") }
    private nonisolated static var nodeReady: Bool {
        FileManager.default.isExecutableFile(atPath: nodeProgram.path)
            && (try? String(contentsOf: nodeFolder.appendingPathComponent("VERSION"), encoding: .utf8)) == LanguageServer.nodeVersion
    }

    /// 사용자의 Node 관련 환경 변수를 뺀다. 회사 인증서를 쓰는 곳에서도 되게 macOS 키체인의 인증서를 믿는다
    private nonisolated static func nodeEnvironment(_ env: [String: String]) -> [String: String] {
        var e = env.filter { !$0.key.lowercased().hasPrefix("npm_") && !["NODE_OPTIONS", "NODE_PATH"].contains($0.key) }
        e["NODE_USE_SYSTEM_CA"] = "1"
        return e
    }

    /// 앱 전용 Node.js 가 없거나 버전이 다르면 받는다. 서버 여러 개를 같이 설치해도 한 번만 받는다
    private func prepareNode(_ progress: @escaping (String) -> Void) async throws {
        if let t = nodeTask { progress("Node.js 준비 중…"); return try await t.value }
        let t = Task.detached { if !Self.nodeReady { try await Self.fetchNode(progress) } }
        nodeTask = t
        defer { nodeTask = nil }
        try await t.value
    }

    private nonisolated static func fetchNode(_ progress: @escaping (String) -> Void) async throws {
        let fm = FileManager.default
        let tmp = nodeFolder.deletingLastPathComponent().appendingPathComponent(".tmp-node-\(UUID().uuidString.prefix(8))")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let file = try await download(LanguageServer.node[LanguageServer.isARM ? 0 : 1], to: tmp) { progress("Node.js " + $0) }
        try run(URL(fileURLWithPath: "/usr/bin/tar"), ["xzf", file.path, "--strip-components", "1", "-C", tmp.path], [:], tmp)
        // 실행과 npm 에 필요 없는 것은 지운다 (라이선스는 남긴다)
        for f in [file.lastPathComponent, "include", "share", "CHANGELOG.md", "README.md", "lib/node_modules/corepack", "bin/corepack"] {
            try? fm.removeItem(at: tmp.appendingPathComponent(f))
        }
        try Data(LanguageServer.nodeVersion.utf8).write(to: tmp.appendingPathComponent("VERSION"))
        try? fm.removeItem(at: nodeFolder)
        try fm.moveItem(at: tmp, to: nodeFolder)
    }

    /// Node.js 를 쓰는 서버가 모두 지워지면 Node.js 도 지운다
    private func removeUnusedNode() {
        let used = LanguageServer.all.contains { s in
            guard case .npm = s.install else { return false }
            if case .installing = status[s.id] { return true }
            return Self.installed(s) != nil
        }
        if !used, nodeTask == nil { try? FileManager.default.removeItem(at: Self.nodeFolder) }
    }

    private nonisolated static func which(_ name: String, _ env: [String: String]) -> URL? {
        (env["PATH"] ?? "").split(separator: ":").map { URL(fileURLWithPath: String($0)).appendingPathComponent(name) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private nonisolated static func download(_ f: (url: String, sha256: String), to dir: URL, _ progress: @escaping (String) -> Void) async throws -> URL {
        let url = URL(string: f.url)!
        progress("내려받는 중…")
        let watch = Progress(progress)
        let (tmp, r) = try await URLSession.shared.download(from: url, delegate: watch)
        guard (r as? HTTPURLResponse)?.statusCode == 200 else { throw InstallError(text: "내려받지 못했어요 (응답 \((r as? HTTPURLResponse)?.statusCode ?? 0)).") }
        let out = dir.appendingPathComponent(url.lastPathComponent)
        try FileManager.default.moveItem(at: tmp, to: out)
        let sum = SHA256.hash(data: try Data(contentsOf: out, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
        guard sum == f.sha256 else { throw InstallError(text: "받은 파일이 원본과 달라 설치하지 않았어요.") }
        return out
    }

    private final class Progress: NSObject, URLSessionTaskDelegate {
        private var token: NSKeyValueObservation?
        private let report: (String) -> Void
        private var last = -1
        init(_ r: @escaping (String) -> Void) { report = r }
        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            token = task.progress.observe(\.fractionCompleted) { [weak self] p, _ in
                let n = Int(p.fractionCompleted * 100)
                guard let self, n != self.last else { return }
                self.last = n
                self.report("내려받는 중… \(n)%")
            }
        }
    }

    @discardableResult
    private nonisolated static func run(_ exe: URL, _ args: [String], _ env: [String: String], _ dir: URL?) throws -> String {
        let p = Process(), pipe = Pipe()
        p.executableURL = exe
        p.arguments = args
        p.environment = env
        if let dir { p.currentDirectoryURL = dir }
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let tail = out.split(separator: "\n").suffix(3).joined(separator: "\n")
            throw InstallError(text: "설치하지 못했어요.\n" + (tail.isEmpty ? "\(exe.lastPathComponent) 이(가) 실행되지 않았어요 (종료 \(p.terminationStatus)). 터미널에서 되는지 확인해 주세요." : String(tail.prefix(400))))
        }
        return out
    }

    // MARK: 실행

    /// 열어 본 파일에 맞는 서버를 켜고, 편집기에 알려 줄 정보를 돌려준다. 설치돼 있지 않으면 nil
    func attach(_ s: LanguageServer, language: String, path: String, top: String) -> [String: Any]? {
        // 명령줄 도구는 앱 밖에서도 설치할 수 있다
        if case .system = s.install, status[s.id] == .missing { refresh(s) }
        guard status[s.id] == .ready, let exe = Self.installed(s) else { current = nil; return nil }
        let dirs = ScriptProject.parents(of: path, upTo: top)
        let marked = dirs.filter { d in s.markers.contains { FileManager.default.fileExists(atPath: d + "/" + $0) } }
        let inside = path.hasPrefix(top + "/")
        // 세션 폴더 밖(표준 라이브러리 등)으로 이동한 파일은 보던 서버가 맡는다
        if !inside, let c = current, processes[c]?.server.id == s.id { return info(processes[c]!, language) }
        let root = (s.outermost ? marked.last : marked.first) ?? (inside ? top : dirs[0])
        let key = s.id + ":" + root
        current = key
        if let p = processes[key] { p.used = Date(); return info(p, language) }

        let hash = SHA256.hash(data: Data(root.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let data = Self.folder.appendingPathComponent("cache/\(s.id)/\(hash)")
        try? FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        var env = AppModel.shared.toolEnvironment
        var command = exe, args = s.arguments(exe, data)
        switch s.install {
        case .npm:
            guard FileManager.default.isExecutableFile(atPath: Self.nodeProgram.path) else { status[s.id] = .failed("Node.js 를 찾지 못했어요. 다시 설치해 주세요."); return nil }
            command = Self.nodeProgram
            env = Self.nodeEnvironment(env)
            // 명령줄 도구가 없는 Mac 의 /usr/bin/python3 등은 실행하면 설치 창만 뜬다. 서버가 찾지 않게 뺀다
            if AppleTools.find("git") == nil { env["PATH"] = (env["PATH"] ?? "").split(separator: ":").filter { $0 != "/usr/bin" }.joined(separator: ":") }
            args.insert(exe.path, at: 0)
        case .download(_, true):
            // 함께 든 Java 로 실행
            let jre = exe.appendingPathComponent("extension/jre")
            guard let v = try? FileManager.default.contentsOfDirectory(atPath: jre.path).first(where: { !$0.hasPrefix(".") }) else { return nil }
            command = jre.appendingPathComponent(v + "/bin/java")
        default: break
        }
        env["TERM"] = "dumb"
        let p = ServerProcess(server: s, key: key, root: root, data: data)
        do {
            try p.start(command, args, env) { [weak self] json in self?.processes[key] === p ? CodeViewer.shared.receive(key, json) : () }
                exited: { [weak self] error in self?.ended(p, error) }
        } catch {
            status[s.id] = .failed("서버를 켜지 못했어요. \(error.localizedDescription)")
            return nil
        }
        processes[key] = p
        running.insert(s.id)
        activity[s.id] = "준비 중"
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in MainActor.assumeIsolated { LanguageServers.shared.stopIdle() } }
        }
        return info(p, language)
    }

    private func info(_ p: ServerProcess, _ language: String) -> [String: Any] {
        ["key": p.key, "root": p.root, "language": p.server.languages[language] ?? language, "languages": Array(p.server.languages.keys),
         "settings": p.server.settings(p.root), "options": p.server.options(p.root, p.data), "pid": Int(getpid())]
    }

    func detach() { current = nil }
    func send(_ key: String, _ json: String) { processes[key]?.send(json) }
    func setActivity(_ key: String, _ text: String?) { if let id = processes[key]?.server.id { activity[id] = text } }

    /// 파일 탭을 떠났거나 다른 언어를 보는 채로 10분이 지난 서버를 끈다
    private func stopIdle() {
        for (key, p) in processes {
            if key == current, CodeViewer.shared.web.window != nil { p.used = Date() } else if Date().timeIntervalSince(p.used) > 600 { stop(key) }
        }
    }

    private func stop(_ key: String) {
        guard let p = processes.removeValue(forKey: key) else { return }
        p.stop()
        finished(p)
    }
    func stopAll() { processes.keys.forEach(stop) }

    private func ended(_ p: ServerProcess, _ error: String) {
        guard processes[p.key] === p else { return }
        processes[p.key] = nil
        finished(p)
        status[p.server.id] = .failed("서버가 꺼졌어요." + (error.isEmpty ? "" : "\n" + error))
    }

    private func finished(_ p: ServerProcess) {
        if current == p.key { current = nil }
        if !processes.values.contains(where: { $0.server.id == p.server.id }) { running.remove(p.server.id); activity[p.server.id] = nil }
        CodeViewer.shared.serverClosed(p.key)
    }
}

/// 서버 프로세스 하나. 표준 입출력으로 Content-Length 머리말이 붙은 JSON 을 주고받는다
private final class ServerProcess {
    let server: LanguageServer, key: String, root: String, data: URL
    var used = Date()
    private let process = Process()
    private let input = Pipe(), output = Pipe(), errors = Pipe()
    private let queue = DispatchQueue(label: "language-server")
    private var buffer = Data()
    private var log = ""

    init(server: LanguageServer, key: String, root: String, data: URL) { self.server = server; self.key = key; self.root = root; self.data = data }

    func start(_ exe: URL, _ args: [String], _ env: [String: String], receive: @escaping @MainActor (String) -> Void, exited: @escaping @MainActor (String) -> Void) throws {
        process.executableURL = exe
        process.arguments = args
        process.environment = env
        process.currentDirectoryURL = URL(fileURLWithPath: root)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        // 서버가 먼저 꺼졌을 때 쓰다가 앱까지 죽지 않게 한다
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        output.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard !d.isEmpty else { h.readabilityHandler = nil; return }
            guard let self else { return }
            self.queue.async {
                self.buffer.append(d)
                while let json = self.next() { DispatchQueue.main.async { MainActor.assumeIsolated { receive(json) } } }
            }
        }
        errors.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            guard !d.isEmpty else { h.readabilityHandler = nil; return }
            self?.queue.async { if let self { self.log = String((self.log + String(decoding: d, as: UTF8.self)).suffix(2000)) } }
        }
        process.terminationHandler = { [weak self] _ in
            self?.queue.asyncAfter(deadline: .now() + 0.2) {
                let tail = self?.log.split(separator: "\n").suffix(2).joined(separator: "\n") ?? ""
                DispatchQueue.main.async { MainActor.assumeIsolated { exited(String(tail.prefix(300))) } }
            }
        }
        try process.run()
    }

    /// 다 도착한 메시지 하나
    private func next() -> String? {
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: buffer[buffer.startIndex..<end.lowerBound], as: UTF8.self)
        let length = head.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("content-length:") }
            .flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
        guard length >= 0, buffer.endIndex - end.upperBound >= length else { return nil }
        let body = String(decoding: buffer[end.upperBound..<(end.upperBound + length)], as: UTF8.self)
        buffer = Data(buffer[(end.upperBound + length)...])
        return body
    }

    func send(_ json: String) {
        queue.async { [input] in
            let d = Data(json.utf8)
            try? input.fileHandleForWriting.write(contentsOf: Data("Content-Length: \(d.count)\r\n\r\n".utf8) + d)
        }
    }

    func stop() {
        process.terminationHandler = nil
        guard process.isRunning else { return }
        send(#"{"jsonrpc":"2.0","method":"exit"}"#)
        process.terminate()
        let pid = process.processIdentifier, p = process
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if p.isRunning { kill(pid, SIGKILL) } }
    }
}

// MARK: - 화면

/// 코드 위의 한 줄 안내: 설치 전, 설치 중, 문제
struct LanguageServerBar: View {
    @ObservedObject private var servers = LanguageServers.shared
    let server: LanguageServer

    var body: some View {
        switch servers.status[server.id] ?? .missing {
        case .ready: EmptyView()
        case .missing where servers.hidden.contains(server.id): EmptyView()
        case .missing:
            bar("\(server.name) 함수 이동과 코드 힌트를 쓰려면 \(server.isSystem ? "Apple 명령줄 도구가" : "언어 서버가") 필요해요.") {
                Button("설치 (\(server.size))") { servers.install(server) }.help(server.program)
                Button { servers.hide(server) } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
                    .help("이 언어는 다시 안내하지 않기 (설정에서 설치할 수 있어요)").accessibilityLabel("안내 닫기")
            }
        case .installing(let t):
            bar("\(server.name) 언어 서버 설치: \(t)") { ProgressView().controlSize(.small) }
        case .failed(let t):
            bar(t, .orange) {
                Button("다시 확인") { servers.recheck(server) }
                Button("다시 설치") { servers.install(server) }
            }
        }
    }

    private func bar(_ text: String, _ color: SwiftUI.Color = .secondary, @ViewBuilder _ controls: () -> some View) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(text).font(.callout).foregroundStyle(color).lineLimit(3).textSelection(.enabled)
                Spacer(minLength: 8)
                controls()
            }
            .controlSize(.small)
            .padding(.horizontal, 12).padding(.vertical, 6)
            Divider()
        }
    }
}

/// 설정의 언어 서버 목록
struct LanguageServerSettings: View {
    @ObservedObject private var servers = LanguageServers.shared

    var body: some View {
        Section {
            AppleToolsSetting()
        } header: {
            Text("개발 도구")
        }
        Section {
            SettingRow("TypeScript · JavaScript", "앱에 들어 있어요.") { Text("기본 제공").foregroundStyle(.secondary) }
            ForEach(LanguageServer.all) { s in
                let state = servers.status[s.id] ?? .missing
                SettingRow(title: s.name) { SettingNote(note(s, state), color(state)) } control: {
                    switch state {
                    case .installing: ProgressView().controlSize(.small)
                    case .ready:
                        if case .system = s.install { Text("macOS 도구 사용").foregroundStyle(.secondary) }
                        else { Button("삭제", role: .destructive) { servers.remove(s) }.accessibilityLabel("\(s.name) 언어 서버 삭제") }
                    case .missing: Button("설치") { servers.install(s) }.accessibilityLabel("\(s.name) 언어 서버 설치")
                    case .failed:
                        Button("다시 확인") { servers.recheck(s) }
                        Button("다시 설치") { servers.install(s) }
                    }
                }
            }
        } header: {
            Text("언어 서버")
        } footer: {
            SettingFooter("파일 탭에서 함수 이동·참조 찾기·코드 힌트에 써요. 그 언어의 파일을 열 때만 켜지고, 10분 동안 쓰지 않으면 꺼져요. PHP·Python·Shell·YAML·Dockerfile 은 처음 설치할 때 앱 전용 Node.js(약 160MB)도 함께 받아요. Mac 에 설치된 Node.js 는 쓰지 않아요.")
        }
    }

    private func note(_ s: LanguageServer, _ state: LanguageServers.Status) -> String {
        switch state {
        case .installing(let t), .failed(let t): return t
        case .ready: return s.program + (servers.running.contains(s.id) ? " · 실행 중" : "")
        case .missing: return s.program + " · " + (s.isSystem ? "Apple 명령줄 도구에 포함, " : "") + s.size
        }
    }
    private func color(_ state: LanguageServers.Status) -> SwiftUI.Color { if case .failed = state { return .orange } else { return .secondary } }
}
