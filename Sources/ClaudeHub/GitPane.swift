import AppKit
import SwiftUI

// MARK: - 세션 폴더 아래 저장소 찾기

/// 세션을 연 폴더 아래에서 찾은 git 저장소
struct FoundRepo: Identifiable, Hashable {
    var id: String { path }
    let path: String
    var branch: String = ""
    var changed: Int = 0
}

/// 같은 폴더가 /tmp · /private/tmp 처럼 다르게 적혀도 같게 비교되도록 실제 경로로 맞춘다
func realPath(_ path: String) -> String {
    URL(fileURLWithPath: path).resolvingSymlinksInPath().path
}

enum RepoScanner {
    /// 들어가 보지 않는 폴더 (의존성·빌드 결과 등 저장소가 있을 리 없거나 너무 큰 곳)
    private static let skip: Set<String> = [
        "node_modules", ".build", "build", "dist", "out", "target", "Pods", "vendor", "DerivedData",
        ".gradle", ".idea", ".venv", "venv", "__pycache__", ".next", ".nuxt", ".cache", "Library",
    ]

    /// base 아래(깊이 maxDepth 까지. a/b/c/d/저장소 처럼 깊은 곳도 찾도록 넉넉히)의 저장소 경로와, base 가 어떤 저장소 안에 있으면 그 저장소.
    /// VS Code 워크스페이스처럼 하위 폴더의 저장소를 모두 보여 주기 위함 (폴더만 훑어 빠르다)
    static func find(base: String, maxDepth: Int = 8, limit: Int = 500) -> [String] {
        var found: [String] = []
        // base 가 저장소 안이면 그 저장소 루트
        let top = GitRun.run(base, ["rev-parse", "--show-toplevel"])
        if top.ok {
            let root = top.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !root.isEmpty { found.append(realPath(root)) }
        }
        let fm = FileManager.default
        func walk(_ dir: URL, _ depth: Int) {
            guard found.count < limit, depth <= maxDepth else { return }
            guard let items = try? fm.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [])
            else { return }
            if depth > 0, items.contains(where: { $0.lastPathComponent == ".git" }) {
                let p = realPath(dir.path)
                if !found.contains(p) { found.append(p) }
            }
            for u in items.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
                let name = u.lastPathComponent
                guard !name.hasPrefix("."), !skip.contains(name) else { continue }
                let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard v?.isDirectory == true, v?.isSymbolicLink != true else { continue }
                walk(u, depth + 1)
            }
        }
        walk(URL(fileURLWithPath: realPath(base)), 0)
        return found
    }

    /// 저장소 하나의 브랜치·변경 파일 수
    static func status(_ path: String) -> FoundRepo {
        var r = FoundRepo(path: path)
        let st = GitRun.run(path, ["status", "--porcelain=v1", "--branch", "--untracked-files=normal"])
        guard st.ok else { return r }
        let lines = st.text.split(separator: "\n")
        if let head = lines.first, head.hasPrefix("## ") {
            var b = String(head.dropFirst(3))
            if let x = b.range(of: "...") { b = String(b[..<x.lowerBound]) }
            if let x = b.range(of: " [") { b = String(b[..<x.lowerBound]) }
            r.branch = b.hasPrefix("No commits yet on ") ? String(b.dropFirst("No commits yet on ".count)) : b
        }
        r.changed = lines.dropFirst().count
        return r
    }
}

/// 저장소 목록 트리 한 칸: 폴더 또는 저장소
struct RepoNode: Identifiable {
    let id: String
    let name: String
    let repo: FoundRepo?
    var children: [RepoNode]?

    /// base 기준 상대 경로로 트리를 만든다. base 밖(상위) 저장소는 맨 위에 따로 둔다.
    /// 저장소가 아닌 폴더가 자식 하나만 가지면 "a/b" 로 합친다
    static func tree(_ repos: [FoundRepo], base: String) -> [RepoNode] {
        let basePath = realPath(base)
        var outside: [RepoNode] = []
        final class Dir {
            var children: [String: Dir] = [:]
            var order: [String] = []
            var repo: FoundRepo?
            var path = ""
        }
        let root = Dir()
        root.path = basePath
        for r in repos {
            if r.path == basePath {
                root.repo = r
                continue
            }
            guard r.path.hasPrefix(basePath + "/") else {
                outside.append(RepoNode(id: r.path, name: shortPath(r.path), repo: r, children: nil))
                continue
            }
            var d = root
            for comp in r.path.dropFirst(basePath.count + 1).split(separator: "/").map(String.init) {
                if d.children[comp] == nil {
                    let n = Dir()
                    n.path = d.path + "/" + comp
                    d.children[comp] = n
                    d.order.append(comp)
                }
                d = d.children[comp]!
            }
            d.repo = r
        }
        func build(_ d: Dir, name: String) -> RepoNode {
            var d = d
            var name = name
            // 저장소가 아닌 폴더의 외길은 합친다
            while d.repo == nil, d.order.count == 1, let only = d.children[d.order[0]] {
                name += "/" + d.order[0]
                d = only
            }
            let kids = d.order.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                .map { build(d.children[$0]!, name: $0) }
            return RepoNode(id: d.path, name: name, repo: d.repo, children: kids.isEmpty ? nil : kids)
        }
        let top = build(root, name: (basePath as NSString).lastPathComponent)
        // 세션 폴더 자체가 저장소가 아니면 그 아래 항목부터 맨 위에 둔다
        return outside + (top.repo == nil && top.id == basePath ? (top.children ?? []) : [top])
    }

    /// 트리를 펼친 줄 목록 (들여쓰기 수준 포함)
    static func rows(_ nodes: [RepoNode], level: Int = 0) -> [(node: RepoNode, level: Int)] {
        nodes.flatMap { n in [(n, level)] + rows(n.children ?? [], level: level + 1) }
    }
}

// MARK: - 세션 화면의 Git 탭

/// 왼쪽: 세션을 연 폴더 아래 저장소 트리, 오른쪽: 고른 저장소의 변경 / 브랜치 / 로그.
/// 목록·저장소 화면은 세션에 남겨 두어 탭을 오갈 때 바로 보이고, 들어올 때마다 뒤에서 새로 읽어 바꾼다
struct SessionGitPane: View {
    @ObservedObject var tab: SessionTab
    @State private var scanning = false

    var body: some View {
        if AppleTools.git == nil { GitMissingView { scan() } } else { repos }
    }

    private var repos: some View {
        RatioSplit(fraction: 0.22, minLeft: 200, minRight: 520) {
            VStack(spacing: 0) {
                HStack {
                    Text("저장소").font(.headline)
                    if !tab.gitRepos.isEmpty { Text("\(tab.gitRepos.count)").font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    if scanning { ProgressView().controlSize(.small) }
                    Button { scan() } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.borderless)
                        .help("저장소 다시 찾기")
                        .disabled(scanning)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                Divider()
                if tab.gitRepos.isEmpty && tab.gitScannedAt != nil && !scanning {
                    Text("\(shortPath(tab.cwd)) 아래에\ngit 저장소가 없어요")
                        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    // 접지 않고 모두 펼쳐서 들여쓰기로 보여 준다 (폴더 줄은 고를 수 없음)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(RepoNode.rows(RepoNode.tree(tab.gitRepos, base: tab.cwd)), id: \.node.id) { row in
                                let selected = row.node.repo != nil && row.node.repo?.path == tab.gitRepo
                                RepoRow(node: row.node)
                                    .padding(.leading, CGFloat(row.level) * 14 + 8)
                                    .padding(.trailing, 8).padding(.vertical, 4)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(selected ? SwiftUI.Color.accentColor.opacity(0.25) : .clear,
                                                in: RoundedRectangle(cornerRadius: 6))
                                    .contentShape(Rectangle())
                                    .onTapGesture { if let r = row.node.repo { tab.gitRepo = r.path } }
                            }
                        }
                        .padding(6)
                    }
                }
            }
        } right: {
            if let path = tab.gitRepo, tab.gitRepos.contains(where: { $0.path == path }) {
                GitRepoPane(repo: tab.gitModel(path)).id(path)
            } else {
                Text(tab.gitScannedAt == nil ? "저장소를 찾는 중…" : "왼쪽에서 저장소를 고르세요")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { scan() }
    }

    /// 저장소를 다시 찾고(폴더만 훑어 빠름), 브랜치·변경 수는 여러 개를 동시에 읽어 끝나는 대로 바꾼다
    private func scan() {
        guard !scanning else { return }
        scanning = true
        let base = tab.cwd
        let tab = tab
        Task {
            let paths = await Task.detached(priority: .userInitiated) { RepoScanner.find(base: base) }.value
            // 새로 찾은 순서로, 이미 읽은 상태는 그대로 둔 채 목록부터 바꾼다
            let old = Dictionary(uniqueKeysWithValues: tab.gitRepos.map { ($0.path, $0) })
            tab.gitRepos = paths.map { old[$0] ?? FoundRepo(path: $0) }
            tab.gitScannedAt = Date()
            if tab.gitRepo == nil || !paths.contains(tab.gitRepo!) { tab.gitRepo = paths.first }
            await withTaskGroup(of: FoundRepo.self) { group in
                var next = paths.makeIterator()
                // 한 번에 8개씩
                for _ in 0..<8 {
                    guard let p = next.next() else { break }
                    group.addTask(priority: .utility) { RepoScanner.status(p) }
                }
                for await r in group {
                    if let i = tab.gitRepos.firstIndex(where: { $0.path == r.path }) { tab.gitRepos[i] = r }
                    if let p = next.next() { group.addTask(priority: .utility) { RepoScanner.status(p) } }
                }
            }
            scanning = false
        }
    }
}

private struct RepoRow: View {
    let node: RepoNode

    var body: some View {
        if let r = node.repo {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.branch").foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(node.name).lineLimit(1)
                    if !r.branch.isEmpty {
                        Text(r.branch).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if r.changed > 0 { Text("●\(r.changed)").font(.caption).foregroundStyle(.orange) }
            }
            .help(r.path)
        } else {
            Label(node.name, systemImage: "folder").foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

/// 세션 화면 Git 탭 오른쪽: 저장소 이름·브랜치, 변경 / 브랜치 / 로그 선택, 다시 읽기
struct GitRepoPane: View {
    @ObservedObject var repo: GitRepo
    @State private var tab: GitTab = .changes

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(((repo.root ?? repo.dir) as NSString).lastPathComponent).font(.headline)
                    Text(repo.branch).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                GitTabPicker(repo: repo, tab: $tab)
                Spacer()
                GitRemoteBar(repo: repo).controlSize(.small)
                GitRefreshButton(repo: repo).buttonStyle(.borderless)
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            Divider()
            GitRepoBody(repo: repo, dir: repo.dir, tab: $tab)
        }
    }
}
