import Foundation

/// 훅 진입점. Claude Code 가 `ClaudeHub --claude-hub-hook` 으로 실행하면
/// stdin 의 이벤트 JSON 을 등록부에 기록하고, 실행 중인 앱에 알린 뒤 바로 끝난다.
/// 어떤 경우에도 출력 없이 exit 0 으로 끝나 Claude 의 동작을 막지 않는다.
enum HookEntry {
    static func run() -> Never {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        guard
            let obj = try? JSONSerialization.jsonObject(with: input) as? [String: Any],
            let sid = obj["session_id"] as? String, !sid.isEmpty,
            let event = obj["hook_event_name"] as? String
        else { exit(0) }

        let env = ProcessInfo.processInfo.environment
        let cwd = obj["cwd"] as? String
        let reason = obj["reason"] as? String
        let notificationType = obj["notification_type"] as? String
        var message = obj["message"] as? String
        if event == "PermissionRequest", let tool = obj["tool_name"] as? String {
            message = "권한 요청: \(tool)"
        }
        // ITERM_SESSION_ID 형식: w0t1p0:UUID → AppleScript 의 unique id 는 UUID 부분
        let iterm = env["ITERM_SESSION_ID"].flatMap { $0.split(separator: ":").last.map(String.init) }
        let tabId = env["CLAUDE_HUB_TAB"]
        let now = Date()

        Registry.update { data in
            var r = data.sessions[sid] ?? SessionRecord(id: sid, cwd: cwd ?? "", now: now)
            if let cwd, !cwd.isEmpty { r.cwd = cwd }
            if let iterm { r.itermSessionId = iterm }
            if let tabId { r.tabId = tabId }
            if let t = env["TERM_PROGRAM"] { r.termProgram = t }
            r.lastEventAt = now
            r.hookSeen = true

            switch event {
            case "SessionStart":
                r.state = .open
                r.endReason = nil
                r.endedAt = nil
                r.dismissed = false
                r.activity = .idle
                r.waitingMessage = nil
            case "UserPromptSubmit", "PostToolUse":
                r.state = .open
                r.activity = .working
                r.waitingMessage = nil
            case "PermissionRequest":
                r.state = .open
                r.activity = .waiting
                r.waitingMessage = message
            case "Notification":
                r.state = .open
                if notificationType == "idle_prompt" {
                    r.activity = .idle
                    r.waitingMessage = nil
                } else {
                    r.activity = .waiting
                    r.waitingMessage = message
                }
            case "Stop", "StopFailure":
                r.state = .open
                r.activity = .idle
                r.waitingMessage = nil
            case "SessionEnd":
                switch reason {
                case "prompt_input_exit", "logout": r.state = .exited
                case "clear": r.state = .cleared
                default: r.state = .killed
                }
                r.endReason = reason
                r.endedAt = now
                r.activity = .idle
                r.waitingMessage = nil
            default:
                break
            }
            data.sessions[sid] = r
        }

        var info: [String: String] = ["event": event, "sessionId": sid]
        // 알림 문구용: 보낸 요청과 Claude 의 마지막 답변 (알림에는 앞부분만 쓰므로 잘라서 넘긴다)
        if event == "UserPromptSubmit", let p = obj["prompt"] as? String { info["prompt"] = String(p.prefix(500)) }
        if event == "Stop", let m = obj["last_assistant_message"] as? String { info["reply"] = String(m.prefix(20000)) }
        if let notificationType { info["notificationType"] = notificationType }
        if let message { info["message"] = message }
        if let tabId { info["tabId"] = tabId }
        DistributedNotificationCenter.default().postNotificationName(
            Const.eventNotification, object: nil, userInfo: info, deliverImmediately: true)
        exit(0)
    }
}
