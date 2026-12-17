import Foundation

/// 지휘 세션용 MCP 서버 진입점. 지휘 세션의 claude 가 `ClaudeHub --claude-hub-mcp` 로 띄운다.
/// stdin/stdout 줄 단위 JSON-RPC 로 Claude Code 와 이야기하고, 도구 호출은 앱의 소켓으로 넘긴다.
/// 소켓 경로와 지휘 세션 토큰은 앱이 --mcp-config 의 env 로 넘긴다 (토큰이 없으면 아무 도구도 못 쓴다)
enum OrchestraMCP {
    static let flag = "--claude-hub-mcp"
    static let server = "claude-hub"

    /// 모델에 전달되는 사용 요령 (4,096자 제한)
    static let instructions = """
    Claude Hub 지휘 도구입니다. 이 세션은 지휘 세션이라 Claude Hub 앱 안에 연주 세션(각자 터미널이 있는 별도 Claude Code 세션)을 열고 일을 맡길 수 있습니다.
    - 서로 독립된 큰 작업을 나눠 동시에 돌릴 때 씁니다. 짧은 조사나 한 파일 수정은 직접 하거나 내장 Agent 도구를 쓰세요.
    - spawn_session 으로 연주 세션을 열고 첫 지시를 넣습니다. 지시는 그 세션이 혼자 이해할 수 있게 목표·범위·하지 말 것·보고 형식을 담아 씁니다. 연주 세션은 이 대화를 모릅니다.
    - 같은 폴더를 여러 연주 세션이 동시에 고치면 충돌하니 폴더나 파일 범위를 나눠 주세요.
    - wait 로 연주 세션이 끝나거나 입력이 필요해질 때까지 기다립니다. 끝나면 답변 앞부분이 오고, 전체는 get_reply 로 받습니다.
    - 연주 세션이 권한 등을 물어 '입력 필요' 가 되면 wait 가 질문과 화면 선택지를 알려 줍니다. 사용자에게 어느 세션이 무엇을 묻는지 선택지와 함께 보여 주고, 사용자가 고른 번호로 answer_prompt 를 부릅니다. 사용자 답 없이 스스로 고르지 마세요.
    - 연주 세션이 '폴더 신뢰 확인' 을 기다리면 사용자에게 그 폴더를 신뢰할지 묻고, 사용자가 답한 대로 trust_folder 를 부릅니다. 사용자 답 없이 스스로 신뢰를 정하지 마세요.
    - 추가 지시는 send_task 로 보냅니다. 작업 중이면 끝난 뒤 들어갑니다.
    - 다 쓴 연주 세션은 close_session 으로 닫습니다. 지시·종료는 이 세션이 연 연주 세션에만 할 수 있습니다.
    - 세션 사이 연락에는 내장 SendMessage 대신 이 도구들을 쓰세요.
    """

    static let tools: [[String: Any]] = [
        tool("list_sessions", "Claude Hub 에 열린 세션 목록과 상태(작업 중·입력 필요·쉼·종료). 이 세션이 연 연주 세션인지 함께 알려 줍니다.", [:], []),
        tool("spawn_session", "연주 세션을 새로 열고 첫 지시를 넣습니다. task 를 비우면 세션만 열고 입력을 기다립니다. 반환하는 session id 로 다른 도구를 씁니다.", [
            "folder": ["type": "string", "description": "세션을 시작할 폴더 절대 경로"],
            "task": ["type": "string", "description": "첫 지시 (선택). 연주 세션은 이 대화를 모르니 필요한 맥락을 모두 담습니다. 비우면 세션만 엽니다"],
            "name": ["type": "string", "description": "세션 목록에 보일 짧은 이름 (선택)"],
            "profile": ["type": "string", "description": "Claude Hub 프로필 이름이나 id (선택, 기본은 이 세션의 프로필)"],
        ], ["folder"]),
        tool("send_task", "연주 세션에 지시를 보냅니다. 작업 중이면 끝난 뒤 들어갑니다.", [
            "session": ["type": "string", "description": "session id"],
            "text": ["type": "string", "description": "보낼 지시"],
        ], ["session", "text"]),
        tool("wait", "연주 세션 중 하나가 작업을 마치거나, 입력이 필요해지거나, 종료될 때까지 기다립니다. 이미 그런 세션이 있으면 바로 돌려줍니다.", [
            "sessions": ["type": "array", "items": ["type": "string"], "description": "기다릴 session id 들 (생략하면 이 세션의 모든 연주 세션)"],
            "timeout": ["type": "integer", "description": "최대 기다릴 초 (기본 1500, 최대 1500)"],
        ], []),
        tool("get_status", "연주 세션 상태와, 입력이 필요하면 무엇을 묻는지.", [
            "session": ["type": "string", "description": "session id"],
        ], ["session"]),
        tool("get_reply", "연주 세션의 마지막 답변.", [
            "session": ["type": "string", "description": "session id"],
            "max_chars": ["type": "integer", "description": "최대 글자 수 (기본 4000)"],
        ], ["session"]),
        tool("close_session", "연주 세션을 종료하고 목록에서 닫습니다.", [
            "session": ["type": "string", "description": "session id"],
        ], ["session"]),
        tool("trust_folder", "연주 세션의 '폴더 신뢰 확인' 에 답합니다. 반드시 사용자에게 먼저 묻고 사용자가 답한 대로 부릅니다. trust=false 면 그 세션은 종료됩니다.", [
            "session": ["type": "string", "description": "session id"],
            "trust": ["type": "boolean", "description": "폴더를 신뢰하면 true, 거절하면 false"],
        ], ["session", "trust"]),
        tool("answer_prompt", "연주 세션 화면의 확인 창(권한 요청 등)에서 선택지를 고릅니다. 반드시 사용자에게 선택지를 보여 주고 사용자가 고른 번호로 부릅니다.", [
            "session": ["type": "string", "description": "session id"],
            "choice": ["type": "integer", "description": "고를 선택지 번호 (wait·get_status 가 알려 준 번호)"],
        ], ["session", "choice"]),
    ]

    /// 미리 허락하지 않는 도구: 부를 때마다 지휘 세션에서 사용자가 권한 확인 창으로 허락한다
    static let needsApproval: Set<String> = ["trust_folder", "answer_prompt"]

    private static func tool(_ name: String, _ desc: String, _ props: [String: Any], _ required: [String]) -> [String: Any] {
        ["name": name, "description": desc, "inputSchema": ["type": "object", "properties": props, "required": required]]
    }

    private static let out = NSLock()

    static func run() -> Never {
        let env = ProcessInfo.processInfo.environment
        let socket = env["CLAUDE_HUB_SOCKET"] ?? ""
        let token = env["CLAUDE_HUB_CONDUCTOR"] ?? ""
        while let line = readLine(strippingNewline: true) {
            guard let data = line.data(using: .utf8),
                  let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let method = msg["method"] as? String else { continue }
            let id = msg["id"]
            let params = msg["params"] as? [String: Any] ?? [:]
            switch method {
            case "initialize":
                reply(id, [
                    "protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                    "capabilities": ["tools": [:]],
                    "serverInfo": ["name": server, "version": "1"],
                    "instructions": instructions,
                ])
            case "tools/list":
                reply(id, ["tools": tools])
            case "ping":
                reply(id, [:])
            case "tools/call":
                // wait 는 오래 걸리므로 호출마다 따로 돌려 다른 호출을 막지 않는다
                let name = params["name"] as? String ?? ""
                let args = params["arguments"] as? [String: Any] ?? [:]
                Thread.detachNewThread {
                    let (text, isError) = call(socket: socket, token: token, tool: name, args: args)
                    reply(id, ["content": [["type": "text", "text": text]], "isError": isError])
                }
            default:
                // 알림(id 없음)은 답하지 않는다
                if id != nil { send(["jsonrpc": "2.0", "id": id!, "error": ["code": -32601, "message": "지원하지 않는 메서드: \(method)"]]) }
            }
        }
        exit(0)
    }

    private static func reply(_ id: Any?, _ result: [String: Any]) {
        guard let id else { return }
        send(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private static func send(_ o: [String: Any]) {
        guard var d = try? JSONSerialization.data(withJSONObject: o) else { return }
        d.append(0x0A)
        out.lock(); defer { out.unlock() }
        FileHandle.standardOutput.write(d)
    }

    /// 앱 소켓에 요청 한 줄을 보내고 답 한 줄을 받는다
    static func call(socket path: String, token: String, tool: String, args: [String: Any]) -> (String, Bool) {
        guard !token.isEmpty, !path.isEmpty else { return ("Claude Hub 지휘 세션이 아니에요. 앱에서 '지휘 세션으로 다시 열기' 를 하세요.", true) }
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return ("소켓을 만들지 못했어요.", true) }
        defer { close(fd) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return ("소켓 경로가 너무 길어요.", true) }
        withUnsafeMutableBytes(of: &addr.sun_path) { p in
            for (i, b) in bytes.enumerated() { p[i] = b }
        }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard ok == 0 else { return ("Claude Hub 앱에 연결하지 못했어요. 앱이 실행 중인지 확인하세요.", true) }
        guard var req = try? JSONSerialization.data(withJSONObject: ["token": token, "tool": tool, "args": args]) else {
            return ("요청을 만들지 못했어요.", true)
        }
        req.append(0x0A)
        _ = req.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        var buf = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { break }
            buf.append(contentsOf: chunk[0..<n])
            if buf.last == 0x0A { break }
        }
        guard let o = try? JSONSerialization.jsonObject(with: buf) as? [String: Any] else { return ("앱이 답하지 않았어요.", true) }
        return (o["text"] as? String ?? "", o["error"] as? Bool ?? false)
    }
}
