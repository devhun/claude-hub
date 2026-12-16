import CryptoKit
import Foundation
import Network

/// 원격 접속(실험실)용 작은 HTTP·WebSocket 서버.
/// 127.0.0.1 에서만 받는다. 밖에서는 RemoteTunnel 이 여는 Tailscale·Cloudflare 터널로만 들어온다
final class RemoteServer {
    struct Request {
        let method: String
        let path: String
        /// 이름은 소문자
        let headers: [String: String]
        let body: Data

        var host: String { headers["host"] ?? "" }
        /// 포트를 뺀 호스트 이름
        var hostName: String { String(host.split(separator: ":").first ?? "").lowercased() }
        var isLocal: Bool { hostName == "127.0.0.1" || hostName == "localhost" }
        /// 터널이나 프록시가 넘겨준 요청인지
        var isForwarded: Bool {
            ["x-forwarded-for", "x-forwarded-host", "forwarded", "cf-connecting-ip", "cf-ray"].contains { headers[$0] != nil }
        }
        func cookie(_ name: String) -> String? {
            for part in (headers["cookie"] ?? "").split(separator: ";") {
                let kv = part.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
                if kv.count == 2, kv[0] == name { return String(kv[1]) }
            }
            return nil
        }
    }

    struct Response {
        var status = 200
        var type = "application/json; charset=utf-8"
        var body = Data()
        var headers: [String: String] = [:]

        static func json(_ o: Any, status: Int = 200, headers: [String: String] = [:]) -> Response {
            Response(status: status, body: (try? JSONSerialization.data(withJSONObject: o)) ?? Data(), headers: headers)
        }
        static func error(_ status: Int, _ message: String) -> Response { json(["error": message], status: status) }
    }

    enum Outcome {
        case respond(Response)
        /// WebSocket 으로 바꾼다. 연결되면 소켓을 넘긴다
        case upgrade((RemoteSocket) -> Void)
    }

    /// 요청 처리 (메인 큐에서 부른다)
    private let handler: (Request) -> Outcome
    private let queue = DispatchQueue(label: "kr.huns.claudehub.remote")
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    private static let maxConnections = 48
    private static let maxHeader = 16 * 1024
    private static let maxBody = 8 * 1024

    init(handler: @escaping (Request) -> Outcome) { self.handler = handler }

    /// state: nil 이면 준비됨, 글이 있으면 실패 (메인 큐)
    func start(port: UInt16, state: @escaping (String?) -> Void) {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        do {
            let l = try NWListener(using: params)
            l.stateUpdateHandler = { s in
                switch s {
                case .ready: DispatchQueue.main.async { state(nil) }
                case .failed(let e), .waiting(let e):
                    DispatchQueue.main.async { state("포트 \(port) 을 열지 못했어요: \(e.localizedDescription)") }
                default: break
                }
            }
            l.newConnectionHandler = { [weak self] in self?.accept($0) }
            l.start(queue: queue)
            listener = l
        } catch {
            state("서버를 시작하지 못했어요: \(error.localizedDescription)")
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        queue.async {
            self.connections.values.forEach { $0.cancel() }
            self.connections = [:]
        }
    }

    // MARK: HTTP

    private func accept(_ c: NWConnection) {
        guard connections.count < Self.maxConnections else { c.cancel(); return }
        let id = ObjectIdentifier(c)
        connections[id] = c
        c.stateUpdateHandler = { [weak self] s in
            switch s {
            case .failed: c.cancel()
            case .cancelled: self?.connections[id] = nil
            default: break
            }
        }
        c.start(queue: queue)
        // 요청을 끝까지 보내지 않고 붙들고 있는 연결을 끊는다
        let timeout = DispatchWorkItem { c.cancel() }
        queue.asyncAfter(deadline: .now() + 15, execute: timeout)
        read(c, Data(), timeout)
    }

    private func read(_ c: NWConnection, _ buffer: Data, _ timeout: DispatchWorkItem) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 32 * 1024) { [weak self] data, _, done, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            guard error == nil, !done || data != nil else { c.cancel(); return }
            switch Self.parse(buffer) {
            case .incomplete: self.read(c, buffer, timeout)
            case .invalid(let status):
                timeout.cancel()
                self.send(.error(status, "잘못된 요청"), on: c)
            case .ok(let request):
                timeout.cancel()
                DispatchQueue.main.async {
                    let outcome = self.handler(request)
                    self.queue.async { self.finish(outcome, request, c) }
                }
            }
        }
    }

    private enum Parsed { case incomplete, invalid(Int), ok(Request) }

    private static func parse(_ data: Data) -> Parsed {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else {
            return data.count > maxHeader ? .invalid(431) : .incomplete
        }
        guard end.lowerBound <= maxHeader, let head = String(data: data[..<end.lowerBound], encoding: .utf8)
        else { return .invalid(431) }
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count == 3, first[1].hasPrefix("/") else { return .invalid(400) }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return .invalid(400) }
            let key = line[..<colon].lowercased()
            // 같은 이름이 두 번 오면 어느 쪽을 믿을지 모호하므로 받지 않는다 (쿠키는 나뉘어 올 수 있다)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if let old = headers[key] {
                if key == "cookie" { headers[key] = old + "; " + value; continue }
                if ["host", "origin", "content-length"].contains(key) { return .invalid(400) }
            }
            headers[key] = value
        }
        guard headers["transfer-encoding"] == nil else { return .invalid(411) }
        var length = 0
        if let l = headers["content-length"] {
            guard let n = Int(l), n >= 0 else { return .invalid(400) }
            guard n <= maxBody else { return .invalid(413) }
            length = n
        }
        let body = data[end.upperBound...]
        guard body.count >= length else { return .incomplete }
        let path = first[1].split(separator: "?", maxSplits: 1).first.map(String.init) ?? "/"
        return .ok(Request(method: String(first[0]), path: path, headers: headers, body: Data(body.prefix(length))))
    }

    private func finish(_ outcome: Outcome, _ request: Request, _ c: NWConnection) {
        switch outcome {
        case .respond(let r): send(r, on: c)
        case .upgrade(let ready):
            guard let key = request.headers["sec-websocket-key"] else {
                send(.error(400, "WebSocket 요청이 아니에요"), on: c)
                return
            }
            let digest = Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))
            let head = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                + "Sec-WebSocket-Accept: \(Data(digest).base64EncodedString())\r\n\r\n"
            c.send(content: Data(head.utf8), completion: .contentProcessed { [queue] error in
                guard error == nil else { c.cancel(); return }
                let socket = RemoteSocket(c, queue: queue)
                ready(socket)
                socket.start()
            })
        }
    }

    private func send(_ r: Response, on c: NWConnection) {
        let reason = [200: "OK", 308: "Permanent Redirect", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found"][r.status] ?? "Error"
        var headers = r.headers
        headers["Content-Type"] = r.type
        headers["Content-Length"] = String(r.body.count)
        headers["Connection"] = "close"
        headers["Cache-Control"] = "no-store"
        headers["X-Content-Type-Options"] = "nosniff"
        headers["Referrer-Policy"] = "no-referrer"
        headers["X-Frame-Options"] = "DENY"
        headers["Content-Security-Policy"] = "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; "
            + "img-src 'self' data:; manifest-src 'self'; worker-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
        var out = Data("HTTP/1.1 \(r.status) \(reason)\r\n".utf8)
        for (k, v) in headers { out.append(Data("\(k): \(v)\r\n".utf8)) }
        out.append(Data("\r\n".utf8))
        out.append(r.body)
        c.send(content: out, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
    }
}

/// WebSocket 연결 하나. 모든 일은 서버 큐에서 한다
final class RemoteSocket {
    private let c: NWConnection
    let queue: DispatchQueue
    private var buffer = Data()
    private var message = Data()
    private var closed = false
    private var lastSeen = Date()
    private var timer: DispatchSourceTimer?
    /// 보내는 중인 프레임 수 (느린 연결에 화면이 쌓이지 않게 본다)
    private(set) var inFlight = 0

    var onText: ((String) -> Void)?
    var onClose: (() -> Void)?

    private static let maxMessage = 256 * 1024

    init(_ c: NWConnection, queue: DispatchQueue) { self.c = c; self.queue = queue }

    fileprivate func start() {
        let old = c.stateUpdateHandler
        c.stateUpdateHandler = { [weak self] s in
            old?(s)
            switch s {
            case .failed, .cancelled: self?.finish()
            default: break
            }
        }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 20, repeating: 20)
        t.setEventHandler { [weak self] in
            guard let self else { return }
            if Date().timeIntervalSince(self.lastSeen) > 65 { self.close() } else { self.frame(0x9, Data()) }
        }
        t.resume()
        timer = t
        receive()
    }

    func send(_ o: Any) {
        guard let d = try? JSONSerialization.data(withJSONObject: o) else { return }
        queue.async { self.frame(0x1, d) }
    }

    func close() { queue.async { self.c.cancel(); self.finish() } }

    private func finish() {
        guard !closed else { return }
        closed = true
        timer?.cancel()
        timer = nil
        onClose?()
        onText = nil
        onClose = nil
    }

    private func frame(_ opcode: UInt8, _ payload: Data) {
        guard !closed else { return }
        var d = Data([0x80 | opcode])
        let n = payload.count
        if n < 126 {
            d.append(UInt8(n))
        } else if n <= 0xffff {
            d.append(contentsOf: [126, UInt8(n >> 8), UInt8(n & 0xff)])
        } else {
            d.append(127)
            for i in (0..<8).reversed() { d.append(UInt8((UInt64(n) >> (UInt64(i) * 8)) & 0xff)) }
        }
        d.append(payload)
        inFlight += 1
        c.send(content: d, completion: .contentProcessed { [weak self] error in
            self?.inFlight -= 1
            if error != nil { self?.c.cancel() }
        })
    }

    private func receive() {
        c.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, done, error in
            guard let self, !self.closed else { return }
            if let data { self.buffer.append(data); self.lastSeen = Date() }
            guard error == nil, !done, self.drain() else { self.c.cancel(); self.finish(); return }
            self.receive()
        }
    }

    /// 쌓인 프레임을 푼다. 규칙에 어긋나거나 닫는 프레임이면 false
    private func drain() -> Bool {
        while true {
            let b = [UInt8](buffer.prefix(14))
            guard b.count >= 2 else { return true }
            let fin = b[0] & 0x80 != 0, opcode = b[0] & 0x0f
            guard b[1] & 0x80 != 0 else { return false }  // 브라우저가 보내는 프레임은 늘 가려져(mask) 있다
            var length = Int(b[1] & 0x7f), head = 2
            if length == 126 {
                guard b.count >= 4 else { return true }
                length = Int(b[2]) << 8 | Int(b[3]); head = 4
            } else if length == 127 {
                return false  // 64KB 를 넘는 프레임은 받을 일이 없다
            }
            guard message.count + length <= Self.maxMessage else { return false }
            guard buffer.count >= head + 4 + length else { return true }
            let start = buffer.startIndex
            let mask = [UInt8](buffer[(start + head)..<(start + head + 4)])
            var payload = [UInt8](buffer[(start + head + 4)..<(start + head + 4 + length)])
            for i in payload.indices { payload[i] ^= mask[i & 3] }
            buffer = Data(buffer.dropFirst(head + 4 + length))
            switch opcode {
            case 0x0, 0x1:
                message.append(contentsOf: payload)
                if fin {
                    let text = String(decoding: message, as: UTF8.self)
                    message = Data()
                    onText?(text)
                }
            case 0x9: frame(0xA, Data(payload))
            case 0xA: break
            default: return false
            }
        }
    }
}
