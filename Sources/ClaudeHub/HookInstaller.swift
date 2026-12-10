import Foundation
import JavaScriptCore

/// ~/.claude/settings.json 에 앱의 훅을 맞춰 넣는다.
/// - 다른 훅(cc-status 등)과 다른 설정은 건드리지 않는다
/// - JSON 은 JavaScriptCore 로 다뤄 키 순서를 보존한다 (Foundation JSONSerialization 은 순서를 섞음)
/// - 처음 바꿀 때 한 번 settings.json.claude-hub.bak 로 백업한다
enum HookInstaller {
    enum Result: Equatable {
        case unchanged
        case updated
        case failed(String)
    }

    /// 훅 명령: 실행 파일 경로를 셸 작은따옴표로 감싼다 (경로에 "Claude Hub.app" 공백 포함)
    static func command(executable: String) -> String {
        "'" + executable.replacingOccurrences(of: "'", with: "'\\''") + "' " + Const.hookFlag
    }

    /// events 가 비어 있으면 앱의 훅을 모두 제거한다
    static func sync(command: String, events: [String], settings: URL = Paths.claudeSettings) -> Result {
        transform(settings: settings, script: script, function: "syncHooks",
                  arguments: [command, events, Const.hookFlag])
    }

    /// settings.json 을 JS 함수 function(text, ...arguments) → { changed, text } 로 고쳐 쓴다
    static func transform(settings: URL, script: String, function: String, arguments: [Any]) -> Result {
        let url = settings.resolvingSymlinksInPath()
        let original = (try? String(contentsOf: url, encoding: .utf8)) ?? ""

        guard let ctx = JSContext() else { return .failed("JSContext 생성 실패") }
        var jsError: String?
        ctx.exceptionHandler = { _, ex in jsError = ex?.toString() }
        ctx.evaluateScript(script)
        let fn = ctx.objectForKeyedSubscript(function)
        let out = fn?.call(withArguments: [original] + arguments)
        if let jsError { return .failed("settings.json 처리 실패: \(jsError)") }
        guard
            let changed = out?.objectForKeyedSubscript("changed")?.toBool(),
            let text = out?.objectForKeyedSubscript("text")?.toString()
        else { return .failed("settings.json 처리 결과 없음") }

        if !changed { return .unchanged }
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let backup = url.appendingPathExtension("claude-hub.bak")
            if !original.isEmpty, !fm.fileExists(atPath: backup.path) {
                try original.write(to: backup, atomically: false, encoding: .utf8)
            }
            guard atomicWrite(Data(text.utf8), to: url) else { return .failed("settings.json 쓰기 실패") }
            return .updated
        } catch {
            return .failed("settings.json 쓰기 실패: \(error.localizedDescription)")
        }
    }

    private static let script = """
    function syncHooks(text, cmd, events, marker) {
      var s = text.trim() ? JSON.parse(text) : {};
      var changed = false;
      if (!s.hooks || typeof s.hooks !== 'object' || Array.isArray(s.hooks)) { s.hooks = {}; changed = true; }

      function isOurs(h) { return h && typeof h.command === 'string' && h.command.indexOf(marker) >= 0; }

      // 1) 앱 훅 중 경로가 바뀌었거나 대상 이벤트가 아닌 것을 뺀다
      Object.keys(s.hooks).forEach(function (ev) {
        var groups = s.hooks[ev];
        if (!Array.isArray(groups)) return;
        var kept = [];
        groups.forEach(function (g) {
          if (!g || !Array.isArray(g.hooks)) { kept.push(g); return; }
          var before = g.hooks.length;
          g.hooks = g.hooks.filter(function (h) {
            return !isOurs(h) || (h.command === cmd && events.indexOf(ev) >= 0);
          });
          if (g.hooks.length !== before) changed = true;
          if (g.hooks.length === 0 && before > 0) return; // 앱 훅만 있던 그룹은 통째로 제거
          kept.push(g);
        });
        if (kept.length === 0 && groups.length > 0) { delete s.hooks[ev]; changed = true; }
        else s.hooks[ev] = kept;
      });

      // 2) 빠진 이벤트에 앱 훅을 더한다
      events.forEach(function (ev) {
        var groups = Array.isArray(s.hooks[ev]) ? s.hooks[ev] : [];
        var has = groups.some(function (g) {
          return g && Array.isArray(g.hooks) && g.hooks.some(function (h) { return h && h.command === cmd; });
        });
        if (!has) {
          groups.push({ hooks: [{ type: 'command', command: cmd, timeout: 10 }] });
          changed = true;
        }
        s.hooks[ev] = groups;
      });

      if (Object.keys(s.hooks).length === 0) delete s.hooks;
      return { changed: changed, text: JSON.stringify(s, null, 2) + '\\n' };
    }
    """
}
