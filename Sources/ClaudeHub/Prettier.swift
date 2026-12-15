import Foundation

/// 저장할 때 프로젝트에 설치된 prettier 로 정리한다 (설정 창 실험실의 "저장할 때 prettier 적용").
/// 프로젝트의 prettier 설정 파일과 node_modules 안의 prettier 가 둘 다 있을 때만 돌린다.
/// npx 로 받아 오거나 전역 설치를 쓰지 않는다: 프로젝트가 정한 버전과 결과가 달라질 수 있다
enum Prettier {
    enum Outcome: Sendable {
        /// 정리할 대상이 아니다 (설정 없음·지원하지 않는 파일·.prettierignore)
        case skip
        /// 설정은 있는데 설치가 안 돼 있다 (설정 파일이 있는 폴더)
        case notInstalled(String)
        case formatted(String)
        case failed(String)
    }

    private static let configNames = [
        ".prettierrc", ".prettierrc.json", ".prettierrc.yaml", ".prettierrc.yml", ".prettierrc.json5", ".prettierrc.toml",
        ".prettierrc.js", ".prettierrc.cjs", ".prettierrc.mjs", ".prettierrc.ts", ".prettierrc.cts", ".prettierrc.mts",
        "prettier.config.js", "prettier.config.cjs", "prettier.config.mjs",
        "prettier.config.ts", "prettier.config.cts", "prettier.config.mts",
    ]

    /// 파일이 있는 폴더부터 위로 올라가며 prettier 설정을 찾는다 (홈 폴더 위로는 가지 않는다)
    nonisolated static func configFolder(for path: String) -> String? {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        var dir = (path as NSString).deletingLastPathComponent
        while dir.count > 1 {
            if configNames.contains(where: { fm.fileExists(atPath: dir + "/" + $0) }) { return dir }
            if let data = fm.contents(atPath: dir + "/package.json"),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], json["prettier"] != nil { return dir }
            if dir == home { break }
            dir = (dir as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// 파일이 있는 폴더부터 위로 올라가며 node_modules/.bin/prettier 를 찾는다 (모노레포는 루트에 있을 수 있다)
    nonisolated static func program(for path: String) -> URL? {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        var dir = (path as NSString).deletingLastPathComponent
        while dir.count > 1 {
            let p = dir + "/node_modules/.bin/prettier"
            if fm.isExecutableFile(atPath: p) { return URL(fileURLWithPath: p) }
            if dir == home { break }
            dir = (dir as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// 프로젝트의 prettier 로 정리한 결과. 10초 안에 끝나지 않으면 그만둔다
    nonisolated static func format(_ path: String, _ text: String, env: [String: String]) -> Outcome {
        guard let config = configFolder(for: path) else { return .skip }
        guard let exe = program(for: path) else { return .notInstalled(config) }
        let p = Process()
        p.executableURL = exe
        // 정리할 파일 경로로 설정·파서·.prettierignore 를 고르게 한다. 지원하지 않는 파일은 그대로 둔다
        p.arguments = ["--stdin-filepath", path, "--ignore-unknown"]
        p.currentDirectoryURL = URL(fileURLWithPath: config)
        var e = env
        e.removeValue(forKey: "NODE_OPTIONS")
        // 앱을 Finder 에서 켜면 셸의 PATH 를 못 받을 수 있어 흔한 node 위치를 뒤에 붙인다
        e["PATH"] = (e["PATH"].map { $0 + ":" } ?? "") + "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        p.environment = e
        let input = Pipe(), output = Pipe(), errors = Pipe()
        p.standardInput = input; p.standardOutput = output; p.standardError = errors
        do { try p.run() } catch { return .failed(error.localizedDescription) }
        let done = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var out = Data(), err = Data() }
        let box = Box()
        DispatchQueue.global().async { box.out = output.fileHandleForReading.readDataToEndOfFile(); done.signal() }
        DispatchQueue.global().async { box.err = errors.fileHandleForReading.readDataToEndOfFile(); done.signal() }
        input.fileHandleForWriting.write(Data(text.utf8))
        try? input.fileHandleForWriting.close()
        let deadline = DispatchTime.now() + 10
        if done.wait(timeout: deadline) == .timedOut || done.wait(timeout: deadline) == .timedOut {
            p.terminate()
            return .failed("prettier 가 10초 안에 끝나지 않았어요.")
        }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            // "[error] /긴/경로/a.ts: SyntaxError: …" → "a.ts: SyntaxError: …"
            let why = (String(decoding: box.err, as: UTF8.self).split(separator: "\n").first.map(String.init) ?? "")
                .replacingOccurrences(of: "[error] ", with: "")
                .replacingOccurrences(of: path, with: (path as NSString).lastPathComponent)
            return .failed(why.isEmpty ? "prettier 가 실패했어요 (종료 코드 \(p.terminationStatus))." : why)
        }
        let result = String(decoding: box.out, as: UTF8.self)
        // 무시 목록에 있거나 모르는 파일이면 아무것도 내지 않거나 그대로 낸다
        return result.isEmpty || result == text ? .skip : .formatted(result)
    }
}
