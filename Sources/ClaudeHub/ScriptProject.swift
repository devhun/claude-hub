import Foundation

/// TypeScript·JavaScript 파일이 속한 프로젝트. 편집기에 든 TypeScript 분석기가 다른 파일의 함수로 이동하고
/// 타입을 알 수 있도록 소스·설치된 타입 선언·tsconfig 를 모아 준다. 파일을 읽기만 하고 프로젝트 코드는 실행하지 않는다
struct ScriptProject {
    static let extensions: Set<String> = ["ts", "tsx", "mts", "cts", "js", "jsx", "mjs", "cjs"]
    static func handles(_ path: String) -> Bool { extensions.contains((path as NSString).pathExtension.lowercased()) }

    let root: String
    /// compilerOptions 중 이동·타입에 필요한 것 (경로는 모두 절대 경로)
    var options: [String: Any] = [:]
    /// 경로 → 바뀌었는지 아는 값
    var files: [String: FileBrowser.Stamp] = [:]

    private static let skipped: Set<String> = ["node_modules", "dist", "build", "out", "coverage", "vendor", "target", "Pods"]
    private static let fm = FileManager.default

    /// 파일에서 위로 올라가며 가장 가까운 tsconfig/jsconfig, 없으면 package.json 이 있는 폴더 (세션 폴더까지만)
    static func root(for file: String, in top: String) -> String {
        let dirs = parents(of: file, upTo: top)
        for names in [["tsconfig.json", "jsconfig.json"], ["package.json"]] {
            if let d = dirs.first(where: { d in names.contains { fm.fileExists(atPath: d + "/" + $0) } }) { return d }
        }
        return dirs.last ?? (file as NSString).deletingLastPathComponent
    }

    /// 파일이 든 폴더부터 top 까지. top 밖의 파일이면 그 폴더만
    static func parents(of file: String, upTo top: String) -> [String] {
        var d = (file as NSString).deletingLastPathComponent, out = [d]
        guard d == top || d.hasPrefix(top + "/") else { return out }
        while d != top { d = (d as NSString).deletingLastPathComponent; out.append(d) }
        return out
    }

    static func scan(_ root: String, top: String) -> ScriptProject {
        var p = ScriptProject(root: root)
        for name in ["tsconfig.json", "jsconfig.json"] where p.options.isEmpty { p.options = config(root + "/" + name) }
        // 소스: 프로젝트 폴더와, paths 가 가리키는 프로젝트 밖의 폴더 (모노레포)
        var budget = Budget(files: 4000, bytes: 16 << 20)
        p.collect(root, &budget)
        for target in (p.options["paths"] as? [String: [String]] ?? [:]).values.joined() {
            let dir = target.hasSuffix("/*") ? String(target.dropLast(2)) : (target as NSString).deletingLastPathComponent
            if !dir.hasPrefix(root + "/"), dir != root, dir.hasPrefix(top + "/") { p.collect(dir, &budget) }
        }
        p.collectTypes(top: top)
        return p
    }

    private struct Budget { var files: Int; var bytes: Int }

    private mutating func collect(_ dir: String, _ budget: inout Budget, typesOnly: Bool = false) {
        guard let names = try? Self.fm.contentsOfDirectory(atPath: dir) else { return }
        var subs: [String] = []
        for name in names.sorted() {
            let path = dir + "/" + name
            let url = URL(fileURLWithPath: path)
            guard let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey]) else { continue }
            if v.isDirectory == true {
                if typesOnly ? name != "node_modules" : !name.hasPrefix(".") && !Self.skipped.contains(name) { subs.append(path) }
            } else if v.isRegularFile == true, let size = v.fileSize, size < 1 << 20,
                      typesOnly ? name.hasSuffix(".d.ts") || name.hasSuffix(".d.mts") || name.hasSuffix(".d.cts") : Self.handles(path) {
                guard budget.files > 0, budget.bytes > size else { return }
                budget.files -= 1; budget.bytes -= size
                files[path] = .init(modified: v.contentModificationDate, size: size)
            }
        }
        // 가까운 파일부터 담는다 (한도를 넘으면 깊은 폴더가 빠진다)
        for s in subs { collect(s, &budget, typesOnly: typesOnly) }
    }

    /// package.json 에 적힌 패키지와 @types 의 타입 선언 (그 패키지가 쓰는 것까지, 한도 안에서)
    private mutating func collectTypes(top: String) {
        let dirs = Self.parents(of: root + "/x", upTo: top)
        func json(_ path: String) -> [String: Any] {
            (Self.fm.contents(atPath: path).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        }
        func names(_ pkg: [String: Any], _ keys: [String]) -> [String] { keys.flatMap { (pkg[$0] as? [String: Any] ?? [:]).keys.sorted() } }
        var queue: [String] = []
        for d in dirs {
            queue += names(json(d + "/package.json"), ["dependencies", "devDependencies", "peerDependencies"])
            queue += ((try? Self.fm.contentsOfDirectory(atPath: d + "/node_modules/@types")) ?? []).filter { !$0.hasPrefix(".") }.sorted().map { "@types/" + $0 }
        }
        var seen = Set<String>(), total = Budget(files: 3000, bytes: 12 << 20)
        while !queue.isEmpty, total.files > 0 {
            let name = queue.removeFirst()
            guard seen.insert(name).inserted, !name.contains(".."),
                  let dir = dirs.lazy.map({ $0 + "/node_modules/" + name }).first(where: { Self.fm.fileExists(atPath: $0 + "/package.json") }) else { continue }
            let pkg = json(dir + "/package.json")
            var one = Budget(files: min(500, total.files), bytes: min(3 << 20, total.bytes))
            let before = one, count = files.count
            collect(dir, &one, typesOnly: true)
            total.files -= before.files - one.files; total.bytes -= before.bytes - one.bytes
            guard files.count > count else { continue }
            files[dir + "/package.json"] = .init(modified: nil, size: 0)
            queue += names(pkg, ["dependencies", "peerDependencies"])
        }
    }

    // MARK: tsconfig

    /// 주석·끝 쉼표를 허용해 읽고 extends 를 따라 합친다. 설정이 references 로만 나뉘어 있으면(Vite 등) 그쪽의 paths 를 쓴다
    static func config(_ path: String, depth: Int = 0) -> [String: Any] {
        guard depth < 8, let data = fm.contents(atPath: path),
              let o = try? JSONSerialization.jsonObject(with: data, options: .json5Allowed) as? [String: Any] else { return [:] }
        let dir = (path as NSString).deletingLastPathComponent
        var out: [String: Any] = [:]
        for e in (o["extends"] as? [String]) ?? (o["extends"] as? String).map({ [$0] }) ?? [] {
            if let p = locate(e, from: dir) { out.merge(config(p, depth: depth + 1)) { $1 } }
        }
        let c = o["compilerOptions"] as? [String: Any] ?? [:]
        for key in ["strict", "jsxImportSource", "experimentalDecorators", "esModuleInterop", "allowSyntheticDefaultImports"] { if let v = c[key] { out[key] = v } }
        func full(_ p: String) -> String { p.hasPrefix("/") ? (p as NSString).standardizingPath : ((dir + "/" + p.replacingOccurrences(of: "${configDir}", with: ".")) as NSString).standardizingPath }
        if let b = c["baseUrl"] as? String { out["baseUrl"] = full(b) }
        if let paths = c["paths"] as? [String: [String]] {
            let base = out["baseUrl"] as? String
            out["paths"] = paths.mapValues { $0.map { t in
                if let base, !t.hasPrefix("/") { return ((base + "/" + t) as NSString).standardizingPath }
                return full(t)
            } }
        }
        if out["paths"] == nil, depth == 0 {
            for r in o["references"] as? [[String: Any]] ?? [] {
                guard let p = r["path"] as? String else { continue }
                let f = full(p), sub = config(f.hasSuffix(".json") ? f : f + "/tsconfig.json", depth: depth + 1)
                if sub["paths"] != nil { out.merge(sub) { $1 }; break }
            }
        }
        return out
    }

    private static func locate(_ name: String, from dir: String) -> String? {
        func file(_ p: String) -> String? {
            [p, p + ".json", p + "/tsconfig.json"].first { var d: ObjCBool = false; return fm.fileExists(atPath: $0, isDirectory: &d) && !d.boolValue }
        }
        if name.hasPrefix("/") { return file(name) }
        if name.hasPrefix(".") { return file(((dir + "/" + name) as NSString).standardizingPath) }
        var d = dir
        while d.count > 1 {
            if let f = file(d + "/node_modules/" + name) { return f }
            d = (d as NSString).deletingLastPathComponent
        }
        return nil
    }
}
