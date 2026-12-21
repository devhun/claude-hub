import Darwin
import Foundation

/// ~/.claude/sessions/<pid>.json 에서 읽은 실행 중 세션 정보
struct LiveSession {
    let sessionId: String
    let pid: Int
    var profileId = Profile.defaultId
    let name: String?
    /// user (/rename 으로 지은 이름) / derived (폴더명으로 자동 생성)
    let nameSource: String?
    let cwd: String?
    /// Claude 가 기록하는 상태 (idle / busy)
    let status: String?
    /// Remote Control 로 연결된 세션에만 있는 값
    let bridgeSessionId: String?
    /// interactive (터미널에서 직접 연 세션) / 그 밖의 백그라운드 실행
    let kind: String?
    let startedAt: Date?

    var isRemote: Bool { !(bridgeSessionId ?? "").isEmpty }
    /// 자동으로 붙은 이름은 버리고 직접 지은 이름만 쓴다
    var userName: String? { nameSource == "derived" ? nil : name }
}

enum LiveSessions {
    /// 실제로 살아 있는 세션만 sessionId 기준으로 돌려준다
    static func scan(_ dir: URL = Paths.claudeSessionsDir) -> [String: LiveSession] {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil)
        else { return [:] }

        var result: [String: LiveSession] = [:]
        for url in files where url.pathExtension == "json" {
            guard
                let data = try? Data(contentsOf: url),
                let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let sid = o["sessionId"] as? String, !ClaudeAsk.isRunning(sid),
                let pid = (o["pid"] as? NSNumber)?.intValue
            else { continue }
            let startedAt = (o["startedAt"] as? NSNumber)?.doubleValue
            guard isAlive(pid: pid, startedAtMs: startedAt) else { continue }
            result[sid] = LiveSession(
                sessionId: sid, pid: pid,
                name: o["name"] as? String,
                nameSource: o["nameSource"] as? String,
                cwd: o["cwd"] as? String,
                status: o["status"] as? String,
                bridgeSessionId: o["bridgeSessionId"] as? String,
                kind: o["kind"] as? String,
                startedAt: startedAt.map { Date(timeIntervalSince1970: $0 / 1000) })
        }
        return result
    }

    /// pid 가 살아 있고, 그 프로세스의 시작 시각이 세션 시작 시각과 맞는지 확인한다
    /// (재부팅 뒤 같은 pid 가 다른 프로세스에 재사용된 경우를 거르기 위함)
    static func isAlive(pid: Int, startedAtMs: Double?) -> Bool {
        guard pid > 0 else { return false }
        if kill(pid_t(pid), 0) != 0 && errno != EPERM { return false }
        guard let startedAtMs, let procStart = processStartTime(pid: pid) else { return true }
        return abs(procStart - startedAtMs / 1000) < 30
    }

    static func processStartTime(pid: Int) -> Double? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, Int32(pid)]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let tv = info.kp_proc.p_un.__p_starttime
        return Double(tv.tv_sec) + Double(tv.tv_usec) / 1_000_000
    }

    static func bootTime() -> Double {
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        var tv = timeval()
        var size = MemoryLayout<timeval>.stride
        guard sysctl(&mib, 2, &tv, &size, nil, 0) == 0 else { return 0 }
        return Double(tv.tv_sec)
    }
}
