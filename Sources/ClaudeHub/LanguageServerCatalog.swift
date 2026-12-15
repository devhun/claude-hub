import Foundation

/// 언어 서버 하나를 받는 법과 실행하는 법. 편집기와 주고받는 규약(LSP)은 모두 같아서,
/// 언어를 더하려면 all 에 항목 하나만 더하면 된다
struct LanguageServer: Identifiable {
    enum Install {
        /// macOS 명령줄 도구(또는 Xcode)에 들어 있다
        case system(String)
        /// npm 패키지. 실행 파일은 node_modules 아래 경로
        case npm([String], bin: String)
        /// go install 로 만든다
        case go(String, bin: String)
        /// 실행 파일 하나를 압축한 .gz, 또는 폴더째 묶은 zip. 주소와 sha256 은 [arm64, x86_64] 순서
        case download([(url: String, sha256: String)], zip: Bool)
    }

    let id: String
    /// 언어 이름
    let name: String
    /// 서버 프로그램 이름과 설치한 크기
    let program: String
    let size: String
    /// 편집기의 언어 이름 → LSP 의 언어 이름
    let languages: [String: String]
    /// 프로젝트 폴더를 알아보는 파일. outermost 면 가장 바깥쪽 것을 쓴다 (여러 모듈이 한 프로젝트인 언어)
    var markers: [String] = []
    var outermost = false
    /// 이 Mac 에 있어야 하는 명령과 받는 곳 (없으면 서버가 프로젝트를 읽지 못한다)
    var needs: (command: String, site: String)?
    let install: Install
    /// 실행 인자. exe: 실행 파일(zip 이면 푼 폴더), data: 이 프로젝트용 캐시 폴더
    var arguments: (_ exe: URL, _ data: URL) -> [String] = { _, _ in [] }
    /// 서버가 물어보는 설정
    var settings: (_ root: String) -> [String: Any] = { _ in [:] }
    var options: (_ root: String, _ data: URL) -> [String: Any] = { _, _ in [:] }

    var isSystem: Bool { if case .system = install { return true } else { return false } }

    static let nodeVersion = "v26.15.0"
    static let node: [(url: String, sha256: String)] = [
        ("https://nodejs.org/dist/v26.15.0/node-v26.15.0-darwin-arm64.tar.gz", "6de622de10ad1bd66a25d6d5d9cef09aafc9b9985a79e83dfa0d52f0c93be406"),
        ("https://nodejs.org/dist/v26.15.0/node-v26.15.0-darwin-x64.tar.gz", "4cb7bb2d4757f21159359588d340a77df31c6055af4948e0891de910474f7f06"),
    ]

    static func find(language: String) -> LanguageServer? { all.first { $0.languages[language] != nil } }

    static let all: [LanguageServer] = [
        LanguageServer(id: "swift", name: "Swift", program: "SourceKit-LSP", size: "약 3GB", languages: ["swift": "swift"],
                       markers: ["Package.swift", "compile_commands.json"], install: .system("sourcekit-lsp"),
                       // 빌드 결과를 프로젝트의 .build 와 섞지 않는다
                       arguments: { _, data in ["--scratch-path", data.path] }),
        LanguageServer(id: "clangd", name: "C · C++ · Objective-C", program: "clangd", size: "약 3GB",
                       languages: ["c": "c", "cpp": "cpp", "objective-c": "objective-c"],
                       markers: ["compile_commands.json", "compile_flags.txt", ".clangd", "CMakeLists.txt"], install: .system("clangd")),
        // 라이선스가 재배포를 막아 앱에 넣을 수 없다. 사용자가 npm 에서 직접 받는다
        LanguageServer(id: "php", name: "PHP", program: "Intelephense 1.18.5", size: "약 140MB", languages: ["php": "php"],
                       markers: ["composer.json"], install: .npm(["intelephense@1.18.5"], bin: "intelephense/lib/intelephense.js"),
                       arguments: { _, _ in ["--stdio"] },
                       settings: { _ in ["intelephense": ["telemetry": ["enabled": false], "files": ["maxSize": 3_000_000]]] },
                       options: { _, data in ["storagePath": data.path, "globalStoragePath": data.path] }),
        LanguageServer(id: "python", name: "Python", program: "Pyright 1.1.414", size: "약 35MB", languages: ["python": "python"],
                       markers: ["pyproject.toml", "pyrightconfig.json", "setup.py", "requirements.txt"],
                       install: .npm(["pyright@1.1.414"], bin: "pyright/langserver.index.js"),
                       arguments: { _, _ in ["--stdio"] },
                       settings: { root in
                           var python: [String: Any] = ["analysis": ["autoSearchPaths": true, "useLibraryCodeForTypes": true, "diagnosticMode": "openFilesOnly"]]
                           if let p = [".venv", "venv"].map({ root + "/" + $0 + "/bin/python" }).first(where: FileManager.default.isExecutableFile) { python["pythonPath"] = p }
                           return ["python": python]
                       }),
        LanguageServer(id: "go", name: "Go", program: "gopls 0.25.0", size: "약 42MB", languages: ["go": "go"],
                       markers: ["go.work", "go.mod"], needs: ("go", "go.dev"), install: .go("golang.org/x/tools/gopls@v0.25.0", bin: "gopls")),
        LanguageServer(id: "java", name: "Java", program: "Eclipse JDT LS 1.59.0", size: "약 190MB, Java 포함", languages: ["java": "java"],
                       markers: ["settings.gradle", "settings.gradle.kts", "pom.xml", "build.gradle", "build.gradle.kts"], outermost: true,
                       install: .download([
                           ("https://github.com/redhat-developer/vscode-java/releases/download/v1.59.0/java-darwin-arm64-1.59.0-1165.vsix", "7b23ae139a409b7c131ec1582ceea1cfebce08e1aff148862dc62a7e4b96695b"),
                           ("https://github.com/redhat-developer/vscode-java/releases/download/v1.59.0/java-darwin-x64-1.59.0-1165.vsix", "2e08a5454366f8ab62c67ede163c4721e3f02b28a2bf6a243df108f7054604f8"),
                       ], zip: true),
                       arguments: { dir, data in
                           let server = dir.appendingPathComponent("extension/server")
                           let jar = (try? FileManager.default.contentsOfDirectory(atPath: server.appendingPathComponent("plugins").path))?
                               .first { $0.hasPrefix("org.eclipse.equinox.launcher_") } ?? ""
                           return ["-Declipse.application=org.eclipse.jdt.ls.core.id1", "-Dosgi.bundles.defaultStartLevel=4",
                                   "-Declipse.product=org.eclipse.jdt.ls.core.product", "-Xmx1G",
                                   // 프로젝트 폴더에 .project·.classpath 를 만들지 않는다
                                   "-Djava.import.generatesMetadataFilesAtProjectRoot=false",
                                   "--add-modules=ALL-SYSTEM", "--add-opens", "java.base/java.util=ALL-UNNAMED", "--add-opens", "java.base/java.lang=ALL-UNNAMED",
                                   "-jar", server.appendingPathComponent("plugins/" + jar).path,
                                   "-configuration", server.appendingPathComponent(isARM ? "config_mac_arm" : "config_mac").path,
                                   "-data", data.path]
                       },
                       settings: { _ in ["java": ["import": ["generatesMetadataFilesAtProjectRoot": false], "autobuild": ["enabled": false]]] },
                       options: { _, _ in ["extendedClientCapabilities": ["classFileContentsSupport": true]] }),
        LanguageServer(id: "rust", name: "Rust", program: "rust-analyzer 2026-12-14", size: "약 40MB", languages: ["rust": "rust"],
                       markers: ["Cargo.toml"], outermost: true, needs: ("cargo", "rustup.rs"),
                       install: .download([
                           ("https://github.com/rust-lang/rust-analyzer/releases/download/2026-12-14/rust-analyzer-aarch64-apple-darwin.gz", "ee92f8dc78d46b0e8929d18da8184f40f6e839c009a7bc1b64a3d4ad00ee9e4f"),
                           ("https://github.com/rust-lang/rust-analyzer/releases/download/2026-12-14/rust-analyzer-x86_64-apple-darwin.gz", "558f50537c3852ca9f911c08fbc9252def05aedfa45f9c0ad641e93b4eab04db"),
                       ], zip: false),
                       options: { _, data in ["checkOnSave": false, "cargo": ["targetDir": data.path]] }),
        LanguageServer(id: "shell", name: "Shell", program: "bash-language-server 5.8.1", size: "약 18MB", languages: ["shell": "shellscript"],
                       install: .npm(["bash-language-server@5.8.1"], bin: "bash-language-server/out/cli.js"), arguments: { _, _ in ["start"] }),
        LanguageServer(id: "yaml", name: "YAML", program: "yaml-language-server 2.0.0", size: "약 20MB", languages: ["yaml": "yaml"],
                       install: .npm(["yaml-language-server@2.0.0"], bin: "yaml-language-server/bin/yaml-language-server"),
                       arguments: { _, _ in ["--stdio"] },
                       // 파일을 여는 것만으로 밖에 요청하지 않게 한다
                       settings: { _ in ["yaml": ["schemaStore": ["enable": false]], "redhat": ["telemetry": ["enabled": false]]] }),
        LanguageServer(id: "docker", name: "Dockerfile", program: "dockerfile-language-server 0.15.0", size: "약 3MB", languages: ["dockerfile": "dockerfile"],
                       install: .npm(["dockerfile-language-server-nodejs@0.15.0"], bin: "dockerfile-language-server-nodejs/bin/docker-langserver"),
                       arguments: { _, _ in ["--stdio"] }),
    ]

    static var isARM: Bool {
        #if arch(arm64)
        true
        #else
        false
        #endif
    }
}
