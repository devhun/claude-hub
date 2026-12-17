import AppKit
import SwiftTerm

/// 세션 오케스트레이션: 지휘 세션의 MCP 서버(OrchestraMCP)가 보낸 도구 호출을 받아 연주 세션을 연다·부린다.
/// 통로는 앱 데이터 폴더의 유닉스 소켓(0600)이고, 요청마다 지휘 세션 토큰을 확인한다
@MainActor
final class Orchestra {
    static let shared = Orchestra()
    static var socketPath: String { Paths.supportDir.appendingPathComponent("orchestra.sock").path }
    /// 지휘 세션 하나가 동시에 둘 수 있는 연주 세션 수 (설정)
    static var maxChildren: Int {
        let v = UserDefaults.standard.integer(forKey: "orchestraMaxChildren")
        return v > 0 ? v : 8
    }
    /// wait 최대 시간. Claude Code 의 stdio MCP 유휴 제한(30분)보다 짧게
    static let maxWait = 1500

    private var listening = false

    // MARK: 소켓

    func start() {
        guard !listening else { return }
        let path = Self.socketPath
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { close(fd); return }
        withUnsafeMutableBytes(of: &addr.sun_path) { p in for (i, b) in bytes.enumerated() { p[i] = b } }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, listen(fd, 16) == 0 else { close(fd); return }
        // 이 사용자만 연결할 수 있게
        chmod(path, 0o600)
        listening = true
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated { Orchestra.shared.scanTrust(); Orchestra.shared.wakeConductors() }
        }
        Thread.detachNewThread {
            while true {
                let c = accept(fd, nil, nil)
                if c < 0 { continue }
                Thread.detachNewThread { Orchestra.serve(c) }
            }
        }
    }

    nonisolated private static func serve(_ fd: Int32) {
        var buf = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while !buf.contains(0x0A) {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { close(fd); return }
            buf.append(contentsOf: chunk[0..<n])
        }
        let o = (try? JSONSerialization.jsonObject(with: buf) as? [String: Any]) ?? [:]
        let token = o["token"] as? String ?? ""
        let tool = o["tool"] as? String ?? ""
        let args = UncheckedArgs(o["args"] as? [String: Any] ?? [:])
        let done = DispatchSemaphore(value: 0)
        let box = ResultBox()
        Task { @MainActor in
            box.value = await Orchestra.shared.handle(token: token, tool: tool, args: args.value)
            done.signal()
        }
        done.wait()
        var d = (try? JSONSerialization.data(withJSONObject: ["text": box.value.0, "error": box.value.1])) ?? Data()
        d.append(0x0A)
        _ = d.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        close(fd)
    }

    private struct UncheckedArgs: @unchecked Sendable {
        let value: [String: Any]
        init(_ v: [String: Any]) { value = v }
    }

    private final class ResultBox: @unchecked Sendable { var value: (String, Bool) = ("", true) }

    // MARK: 도구

    private var model: AppModel { AppModel.shared }

    func handle(token: String, tool: String, args: [String: Any]) async -> (String, Bool) {
        guard !token.isEmpty, let me = model.tabs.first(where: { $0.conductor && $0.conductorToken == token }) else {
            return ("이 세션은 지휘 세션이 아니에요. Claude Hub 에서 '지휘 세션으로 다시 열기' 를 하세요.", true)
        }
        switch tool {
        case "list_sessions": return (list(me), false)
        case "spawn_session": return spawn(me, args)
        case "send_task": return sendTask(me, args)
        case "wait": return await wait(me, args)
        case "get_status":
            guard let c = child(me, args["session"]) else { return noChild(args["session"]) }
            return (status(c, long: true), false)
        case "get_reply":
            guard let c = child(me, args["session"]) else { return noChild(args["session"]) }
            let limit = max(200, (args["max_chars"] as? Int) ?? 4000)
            guard let r = c.lastReply, !r.isEmpty else { return ("\(label(c)): 아직 답변이 없어요. (\(status(c)))", false) }
            return (clip(r, limit), false)
        case "trust_folder":
            guard let c = child(me, args["session"]) else { return noChild(args["session"]) }
            return answerTrust(c, trust: args["trust"] as? Bool ?? false)
        case "answer_prompt":
            guard let c = child(me, args["session"]) else { return noChild(args["session"]) }
            return answerPrompt(c, choice: args["choice"] as? Int ?? 0)
        case "close_session":
            guard let c = child(me, args["session"]) else { return noChild(args["session"]) }
            let name = label(c)
            model.closeChild(c)
            return ("\(name) 세션을 닫았어요.", false)
        default:
            return ("모르는 도구예요: \(tool)", true)
        }
    }

    /// 도구에 쓰는 짧은 세션 id
    static func shortId(_ tab: SessionTab) -> String { String(tab.id.lowercased().filter { $0.isLetter || $0.isNumber }.prefix(8)) }

    private func children(_ me: SessionTab) -> [SessionTab] { model.tabs.filter { $0.parentId == me.id } }

    private func child(_ me: SessionTab, _ raw: Any?) -> SessionTab? {
        guard let s = (raw as? String)?.lowercased(), !s.isEmpty else { return nil }
        return children(me).first { Self.shortId($0) == s || $0.id.lowercased() == s }
    }

    private func noChild(_ raw: Any?) -> (String, Bool) {
        ("이 세션이 연 연주 세션 중에 '\(raw as? String ?? "")' 가 없어요. list_sessions 로 id 를 확인하세요.", true)
    }

    private func label(_ t: SessionTab) -> String { "[\(Self.shortId(t))] \(t.displayName)" }

    private func status(_ t: SessionTab, long: Bool = false) -> String {
        guard t.running else { return t.startError.map { "종료 (\($0))" } ?? "종료" }
        switch t.activity {
        case .working: return t.taskQueue.isEmpty ? "작업 중" : "작업 중 (대기 지시 \(t.taskQueue.count)개)"
        case .waiting where t.trustPrompt: return "폴더 신뢰 확인을 기다림"
        case .waiting:
            let s = "입력 필요: " + (t.waitingMessage ?? "응답을 기다림")
            return long ? s + optionsText(t) : s
        case .idle: return t.taskQueue.isEmpty ? "쉼" : "쉼 (대기 지시 \(t.taskQueue.count)개)"
        }
    }

    private func clip(_ s: String, _ n: Int) -> String {
        s.count > n ? String(s.prefix(n)) + "\n… (\(s.count)자 중 앞 \(n)자)" : s
    }

    private func list(_ me: SessionTab) -> String {
        var lines: [String] = []
        let mine = children(me)
        lines.append("연주 세션 \(mine.count)/\(Self.maxChildren)")
        for t in mine {
            lines.append("- \(label(t)) · \(status(t)) · \(shortPath(t.cwd)) · 프로필 \(model.profile(t.profileId).name)")
        }
        let others = model.tabs.filter { $0.parentId != me.id && $0.id != me.id }
        if !others.isEmpty {
            lines.append("다른 세션 (보기만 할 수 있음)")
            for t in others { lines.append("- \(t.displayName) · \(status(t)) · \(shortPath(t.cwd))") }
        }
        return lines.joined(separator: "\n")
    }

    private func spawn(_ me: SessionTab, _ args: [String: Any]) -> (String, Bool) {
        guard let rawFolder = args["folder"] as? String, !rawFolder.isEmpty else { return ("folder 가 필요해요.", true) }
        // 지시 없이 세션만 열 수도 있다
        let task = (args["task"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let folder = (rawFolder as NSString).expandingTildeInPath
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder, isDirectory: &isDir), isDir.boolValue else {
            return ("폴더가 없어요: \(folder)", true)
        }
        let live = children(me).filter(\.running).count
        guard live < Self.maxChildren else {
            return ("연주 세션은 동시에 \(Self.maxChildren)개까지예요. 다 쓴 세션을 close_session 으로 닫으세요.", true)
        }
        var profile = model.profile(me.profileId)
        if let p = (args["profile"] as? String)?.lowercased(), !p.isEmpty {
            guard let found = model.profiles.first(where: { $0.id.lowercased() == p || $0.name.lowercased() == p }) else {
                return ("프로필 '\(p)' 이 없어요. 있는 프로필: \(model.profiles.map(\.name).joined(separator: ", "))", true)
            }
            profile = found
        }
        guard !model.needsLogin(profile) else { return ("‘\(profile.name)’ 프로필이 로그인되어 있지 않아요.", true) }
        let name = (args["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let tab = model.openChild(of: me, folder: folder, profile: profile, task: task.isEmpty ? nil : task, name: name?.isEmpty == false ? name : nil)
        let next = task.isEmpty ? "지시 없이 열었어요. send_task 로 지시를 보내세요." : "첫 지시를 넣었어요. wait 로 끝나길 기다리세요."
        return ("연주 세션을 열었어요: \(label(tab)) · \(shortPath(folder)) · 프로필 \(profile.name)\n" + next, false)
    }

    private func sendTask(_ me: SessionTab, _ args: [String: Any]) -> (String, Bool) {
        guard let c = child(me, args["session"]) else { return noChild(args["session"]) }
        guard let text = (args["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return ("text 가 필요해요.", true)
        }
        guard c.running else { return ("\(label(c)) 세션이 종료되어 있어요.", true) }
        if c.activity == .idle, c.taskQueue.isEmpty {
            deliver(text, to: c)
            return ("\(label(c)) 에 지시를 넣었어요.", false)
        }
        c.taskQueue.append(text)
        return ("\(label(c)) 이 \(c.activity == .waiting ? "입력을 기다리는" : "작업") 중이라 대기열에 넣었어요 (\(c.taskQueue.count)번째). 끝나면 들어가요.", false)
    }

    private func deliver(_ text: String, to t: SessionTab) {
        t.activity = .working
        RemoteInput.text(text, enter: true, enterDelay: 0.6, to: t.terminal)
    }

    // MARK: 폴더 신뢰 확인

    /// 신뢰 확인 창을 알아보는 문구 (Claude Code 판마다 달라질 수 있어 하나만 맞아도 된다)
    private static let trustMarks = ["Accessing workspace", "Files here can run code", "trust this folder", "Do you trust the files"]

    private func screenLines(_ t: SessionTab) -> [String] {
        let rows = t.terminal.terminalInputStateSnapshot()?.dimensions.rows ?? 0
        return t.terminal.visibleRowsText(0..<rows).map { $0.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) }
    }

    /// 연주 세션 화면에 신뢰 확인 창이 떴는지 1초마다 본다. 훅이 돌기 전이라 이 방법밖에 없다
    // MARK: 지휘 세션 깨우기

    /// 지휘 세션별로 지금 돌고 있는 wait 수
    private var waiting: [String: Int] = [:]
    /// 지휘 세션별로 마지막에 알린 소식 (같은 소식을 또 넣지 않게)
    private var notified: [String: String] = [:]
    /// 지휘 세션이 실행 중인 걸 처음 본 때 (막 켜진 Claude Code 는 입력을 버리므로 잠시 기다린다)
    private var upSince: [String: Date] = [:]

    /// 아직 지휘 세션에 전하지 않은 연주 세션 소식 (event() 와 같은 기준, 소비하지 않음)
    private func pending(_ me: SessionTab) -> [String] {
        children(me).compactMap { t in
            if t.doneSeq > t.reportedDone { return "\(t.displayName) \(t.lastStopFailed ? "작업 실패" : "작업 마침")" }
            if t.running, t.activity == .waiting, t.waitSeq > t.reportedWait {
                return "\(t.displayName) \(t.trustPrompt ? "폴더 신뢰 확인" : t.waitingMessage ?? "입력") 대기"
            }
            if !t.running, !t.reportedEnd { return "\(t.displayName) 종료" }
            return nil
        }
    }

    /// MCP 는 지휘 세션이 물을 때만 답할 수 있어, wait 중이 아닐 때 생긴 소식은 Hub 가 지휘 세션 입력창에 알림을 넣어 깨운다.
    /// 지휘 세션이 일하는 중이면 끝나고 쉴 때 넣는다
    private func wakeConductors() {
        for me in model.tabs where me.conductor {
            guard me.running else { upSince[me.id] = nil; continue }
            let since = upSince[me.id] ?? Date()
            upSince[me.id] = since
            guard Date().timeIntervalSince(since) > 10 else { continue }
            let news = pending(me)
            guard !news.isEmpty else { notified[me.id] = nil; continue }
            let key = news.joined(separator: ", ")
            guard waiting[me.id, default: 0] == 0, me.activity == .idle, notified[me.id] != key else { continue }
            notified[me.id] = key
            me.activity = .working
            let msg = "[Claude Hub] 연주 세션 소식: \(key). wait 로 내용을 받아 처리하세요."
            RemoteInput.text(msg, enter: true, enterDelay: 0.6, to: me.terminal)
            confirmSubmitted(me, sent: Date(), tries: 2)
        }
    }

    /// 넣은 알림이 제출됐는지(UserPromptSubmit 훅이 왔는지) 보고, 아니면 엔터를 다시 누른다
    private func confirmSubmitted(_ me: SessionTab, sent: Date, tries: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            guard me.running, (me.subSince ?? .distantPast) < sent else { return }
            guard tries > 0 else { me.activity = .idle; return }
            RemoteInput.key("enter", to: me.terminal)
            self.confirmSubmitted(me, sent: sent, tries: tries - 1)
        }
    }

    /// 신뢰 확인 창이 안 보인 연속 횟수 (다시 그리는 순간 잠깐 사라져도 새 소식으로 치지 않게)
    private var trustGone: [String: Int] = [:]

    private func scanTrust() {
        for t in model.tabs where t.parentId != nil && t.running {
            let text = screenLines(t).joined(separator: "\n")
            var shown = Self.trustMarks.contains { text.localizedCaseInsensitiveContains($0) } && text.contains("No, exit")
            if shown { trustGone[t.id] = 0 }
            else if t.trustPrompt {
                // 3초 내리 안 보여야 사라진 것으로 본다
                trustGone[t.id, default: 0] += 1
                if trustGone[t.id, default: 0] < 3 { shown = true }
            }
            if shown, !t.trustPrompt {
                t.trustPrompt = true
                t.activity = .waiting
                t.waitingMessage = "폴더 신뢰 확인"
                t.waitSeq += 1
                model.updateBadge()
            } else if !shown, t.trustPrompt {
                t.trustPrompt = false
                if t.activity == .waiting { t.activity = .idle; t.waitingMessage = nil }
                model.updateBadge()
                // 첫 지시가 실행 인자로 들어갔으면 신뢰 뒤 바로 시작한다. 그 사이 쌓인 지시는 이어서 넣는다
                // (신뢰 확인은 처음 열 때만 떠서, 첫 지시가 있으면 그게 막 시작된 참이다)
                if t.initialTask != nil { t.activity = .working }
                else if !t.taskQueue.isEmpty { childStopped(t) }
            }
        }
    }

    /// 화면의 선택 메뉴: 커서(❯)가 있는 "N. 글" 줄과 그 위아래로 이어진 "N. 글" 줄들
    /// (대화 속 번호 목록과 헷갈리지 않게 커서 줄에 붙은 덩어리만 본다)
    private func menu(_ t: SessionTab) -> (options: [(n: Int, text: String)], cursor: Int, context: [String])? {
        let edge = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "│┃|"))
        // 줄 → (글 시작 칸, 커서 줄인지, 번호, 글). 번호는 "1. Yes" 처럼 붙을 때도, 없을 때도 있다 ("❯ No, exit")
        func parse(_ line: String) -> (col: Int, cur: Bool, n: Int?, text: String)? {
            let chars = Array(line)
            var i = 0
            while i < chars.count, "│┃| ".contains(chars[i]) { i += 1 }
            var cur = false
            if i < chars.count, "❯›>▶▸→".contains(chars[i]) { cur = true; i += 1; while i < chars.count, chars[i] == " " { i += 1 } }
            guard i < chars.count else { return nil }
            var s = String(chars[i...]).trimmingCharacters(in: edge)
            guard !s.isEmpty else { return nil }
            var n: Int?
            if let dot = s.firstIndex(of: "."), let v = Int(s[..<dot]), (1...9).contains(v) {
                n = v; s = s[s.index(after: dot)...].trimmingCharacters(in: .whitespaces)
            }
            return (i, cur, n, s)
        }
        let lines = screenLines(t)
        guard let c = lines.lastIndex(where: { parse($0)?.cur == true }), let head = parse(lines[c]) else {
            // 모양이 예상과 다르면 고칠 수 있게 그 화면을 남긴다 (앱 데이터 폴더, 이 사용자만 읽음)
            let f = Paths.supportDir.appendingPathComponent("orchestra-menu-miss.txt")
            try? lines.joined(separator: "\n").write(to: f, atomically: true, encoding: .utf8)
            chmod(f.path, 0o600)
            return nil
        }
        // 커서 줄과 글 시작 칸이 같고 (번호가 있으면 번호도 있는) 이어진 줄들이 한 메뉴다
        func same(_ l: String) -> Bool {
            guard let p = parse(l) else { return false }
            return p.col == head.col && (p.n != nil) == (head.n != nil)
        }
        var lo = c, hi = c
        while lo > 0, same(lines[lo - 1]) { lo -= 1 }
        while hi < lines.count - 1, same(lines[hi + 1]) { hi += 1 }
        let opts = (lo...hi).enumerated().compactMap { k, r in parse(lines[r]).map { ($0.n ?? k + 1, $0.text) } }
        // 메뉴 바로 위의 질문 내용(명령·설명): 테두리만 있는 줄은 뺀다
        let context = lines[max(0, lo - 10)..<lo]
            .map { $0.trimmingCharacters(in: edge) }
            .filter { !$0.isEmpty && !$0.allSatisfy { "─━╭╮╰╯┌┐└┘═".contains($0) } }
        return (opts, c - lo, Array(context.suffix(6)))
    }

    /// wait·get_status 에 붙이는 선택지 목록
    private func optionsText(_ t: SessionTab) -> String {
        guard let m = menu(t) else { return "" }
        let ctx = m.context.isEmpty ? "" : "\n화면 내용:\n" + m.context.joined(separator: "\n")
        return ctx + "\n선택지:\n" + m.options.map { "\($0.n). \($0.text)" }.joined(separator: "\n")
    }

    /// 메뉴에서 i 번째(0부터) 줄로 화살표를 옮겨 엔터
    private func pick(_ t: SessionTab, _ m: (options: [(n: Int, text: String)], cursor: Int, context: [String]), _ i: Int) {
        let steps = i - m.cursor
        for _ in 0..<abs(steps) { RemoteInput.key(steps > 0 ? "down" : "up", to: t.terminal) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { RemoteInput.key("enter", to: t.terminal) }
    }

    private func answerTrust(_ t: SessionTab, trust: Bool) -> (String, Bool) {
        guard t.running, t.trustPrompt else { return ("\(label(t)) 은 폴더 신뢰 확인을 기다리고 있지 않아요. (\(status(t)))", true) }
        guard let m = menu(t), let i = m.options.firstIndex(where: { o in
            let low = o.text.lowercased()
            return trust ? low.hasPrefix("yes") : low.hasPrefix("no")
        }) else { return ("신뢰 확인 창의 선택지를 찾지 못했어요. 사용자에게 그 세션을 '직접 조작' 해 답해 달라고 하세요.", true) }
        pick(t, m, i)
        return (trust ? "\(label(t)): ‘\(m.options[i].text)’ 를 골랐어요. 곧 세션이 시작돼요." : "\(label(t)): 신뢰하지 않음을 골라 세션이 종료돼요.", false)
    }

    private func answerPrompt(_ t: SessionTab, choice: Int) -> (String, Bool) {
        guard t.running, t.activity == .waiting else { return ("\(label(t)) 은 답을 기다리고 있지 않아요. (\(status(t)))", true) }
        guard let m = menu(t) else { return ("화면에서 선택지를 찾지 못했어요. 사용자에게 그 세션을 '직접 조작' 해 답해 달라고 하세요.", true) }
        guard let i = m.options.firstIndex(where: { $0.n == choice }) else {
            return ("\(choice)번 선택지가 없어요." + optionsText(t), true)
        }
        pick(t, m, i)
        return ("\(label(t)): \(choice). \(m.options[i].text) 를 골랐어요.", false)
    }

    /// 연주 세션이 작업을 마쳤을 때 (Stop 훅): 대기 지시가 있으면 넣는다
    func childStopped(_ t: SessionTab) {
        guard t.parentId != nil, t.running, !t.taskQueue.isEmpty else { return }
        let next = t.taskQueue.removeFirst()
        t.activity = .working
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.deliver(next, to: t) }
    }

    private func wait(_ me: SessionTab, _ args: [String: Any]) async -> (String, Bool) {
        let ids = (args["sessions"] as? [String])?.map { $0.lowercased() }
        let timeout = min(max((args["timeout"] as? Int) ?? Self.maxWait, 1), Self.maxWait)
        let deadline = Date().addingTimeInterval(TimeInterval(timeout))
        // wait 중인 지휘 세션에는 알림을 넣지 않는다 (wait 가 직접 돌려준다)
        waiting[me.id, default: 0] += 1
        defer { waiting[me.id, default: 1] -= 1 }
        while true {
            // 지휘 세션이 끝났으면 그만 기다린다
            guard model.tabs.contains(where: { $0 === me }), me.running else { return ("지휘 세션이 끝났어요.", true) }
            var targets = children(me)
            if let ids { targets = targets.filter { ids.contains(Self.shortId($0)) || ids.contains($0.id.lowercased()) } }
            guard !targets.isEmpty else { return (ids == nil ? "연주 세션이 없어요." : "그런 연주 세션이 없어요. list_sessions 로 id 를 확인하세요.", true) }
            if let (t, what, reply) = event(in: targets) {
                var out = "\(label(t)): \(what)"
                if reply, let r = t.lastReply, !r.isEmpty { out += "\n\n답변:\n" + clip(r, 3000) }
                let rest = targets.filter { $0 !== t }
                if !rest.isEmpty { out += "\n\n나머지: " + rest.map { "\(label($0)) \(status($0))" }.joined(separator: ", ") }
                return (out, false)
            }
            if Date() >= deadline {
                return ("\(timeout)초 동안 바뀐 게 없어요. 다시 wait 하세요.\n" + targets.map { "- \(label($0)) · \(status($0))" }.joined(separator: "\n"), false)
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    /// 아직 알리지 않은 일: 작업 마침, 입력 필요, 종료. 알린 것으로 표시한다
    private func event(in targets: [SessionTab]) -> (SessionTab, String, Bool)? {
        for t in targets where t.doneSeq > t.reportedDone {
            t.reportedDone = t.doneSeq
            var what = t.lastStopFailed ? "작업이 실패했어요" : "작업을 마쳤어요"
            // 마친 뒤 대기 지시가 이어서 들어갔으면 아직 일하는 중이다
            if t.running, t.activity == .working { what += ". 대기 중이던 다음 지시를 넣어 계속 일하는 중이에요" }
            return (t, what, !t.lastStopFailed)
        }
        for t in targets where t.running && t.activity == .waiting && t.waitSeq > t.reportedWait {
            t.reportedWait = t.waitSeq
            if t.trustPrompt {
                return (t, "폴더 신뢰 확인을 기다려요 (\(t.cwd)). 사용자에게 이 폴더를 신뢰할지 묻고, 사용자가 답한 대로 trust_folder 를 부르세요", false)
            }
            let opts = optionsText(t)
            let how = opts.isEmpty
                ? "\n화면에서 선택지를 찾지 못했어요. 사용자에게 Claude Hub 에서 그 세션을 '직접 조작' 해 답해 달라고 하세요."
                : opts + "\n사용자에게 이 질문과 선택지를 보여 주고, 사용자가 고른 번호로 answer_prompt 를 부르세요."
            return (t, "입력 필요: \(t.waitingMessage ?? "응답을 기다림")" + how, false)
        }
        for t in targets where !t.running && !t.reportedEnd {
            t.reportedEnd = true
            return (t, "세션이 종료됐어요" + (t.startError.map { " (\($0))" } ?? ""), false)
        }
        return nil
    }
}
