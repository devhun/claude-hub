import AppKit
import AVFoundation
import SwiftTerm

/// UI 확인용 원격 조작 (개발·시험 전용).
/// CLAUDE_HUB_CONTROL=<채널> 로 실행한 앱만 켜진다. 평소 실행에서는 아무것도 듣지 않는다.
/// 다른 프로세스가 분산 알림 "kr.huns.claudehub.control.<채널>" 로 명령을 보낸다:
///   cmd=snapshot name=<이름>   앱 창을 앱 데이터 폴더의 snapshots/<이름>-<번호>.png 로 저장
///   cmd=select id=<선택값>     사이드바 선택 (탭 id 등)
///   cmd=filter id=<프로필|all> 사이드바 프로필 탭
///   cmd=settings               설정 창 열기
///   cmd=scroll title=<제목> to=<top|bottom|0~1>  창 안의 목록을 스크롤
///   cmd=quit                   앱 종료
/// 명령을 처리하면 snapshots/last.txt 에 결과를 한 줄 남긴다
enum Control {
    static var channel: String? { ProcessInfo.processInfo.environment["CLAUDE_HUB_CONTROL"] }
    static var dir: URL { Paths.supportDir.appendingPathComponent("snapshots") }

    @MainActor
    static func start(_ model: AppModel) {
        guard let channel, !channel.isEmpty else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("kr.huns.claudehub.control." + channel), object: nil, queue: .main
        ) { note in
            let info = (note.userInfo as? [String: String]) ?? [:]
            MainActor.assumeIsolated { handle(info, model) }
        }
        report("ready")
    }

    @MainActor
    private static func handle(_ info: [String: String], _ model: AppModel) {
        switch info["cmd"] {
        case "snapshot":
            report("snapshot " + snapshot(name: info["name"] ?? "shot").joined(separator: " "))
        case "conductor":
            // 오케스트레이션 시험: 탭을 지휘 세션으로 켜고 토큰을 남긴다 (시험 인스턴스 전용)
            guard let t = model.tabs.first(where: { $0.id == info["id"] }) else { report("no tab"); return }
            model.setConductor(t, info["on"] != "0")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { report("conductor \(t.conductor) \(t.conductorToken ?? "-")") }
        case "attach":
            // 우클릭 "지휘 세션 아래로 넣기" 와 같은 동작 (id 를 parent 아래로)
            guard let t = model.tabs.first(where: { $0.id == info["id"] }),
                  let p = model.tabs.first(where: { $0.id == info["parent"] }) else { report("no tab"); return }
            let block = model.attachBlock(t, to: p)
            model.attach(t, to: p)
            report("attach \(block ?? "ok") \(t.parentId ?? "-")")
        case "move-profile":
            // 끌어서 놓기와 같은 순서 변경 (id 를 to 자리로)
            model.moveProfile(info["id"] ?? "", to: info["to"] ?? "")
            report("profiles " + model.profiles.map(\.id).joined(separator: ","))
        case "rename-profile":
            let e = model.renameProfile(info["id"] ?? "", to: info["name"] ?? "")
            report(e ?? ("profiles " + model.profiles.map(\.name).joined(separator: ",")))
        case "move-tabs":
            // 일부 탭의 새 순서 (ids=a,b,c)
            model.reorderTabs((info["ids"] ?? "").split(separator: ",").map(String.init))
            report("tabs " + model.tabs.map(\.id).joined(separator: ","))
        case "select":
            model.selectedId = info["id"].flatMap { $0.isEmpty ? nil : $0 }
            report("select \(model.selectedId ?? "nil")")
        case "shell":
            // 셸 패널 (id= do=add|close|next|type text=, add 에 zdotdir=셸 설정 폴더). 셸 목록과 고른 셸의 화면 끝부분을 알려 준다
            if let t = model.tabs.first(where: { $0.id == info["id"] }) {
                let p = t.shells
                switch info["do"] {
                case "add":
                    t.pane = .shell
                    var env = model.toolEnvironment
                    env.merge(model.profile(t.profileId).environment) { _, new in new }
                    env["TERM"] = "xterm-256color"
                    // 시연용: 실제 홈의 셸 설정·기록 대신 이 폴더의 것을 쓴다 (스크린샷에 사용자 정보가 찍히지 않게)
                    if let z = info["zdotdir"] { env["ZDOTDIR"] = z; env["HISTFILE"] = z + "/.zsh_history" }
                    p.add(cwd: t.cwd, environment: env)
                case "close": p.current.map(p.close)
                case "next": p.step(1)
                case "type": p.current?.terminal.send(txt: (info["text"] ?? "").replacingOccurrences(of: "\\n", with: "\n"))
                default: break
                }
                let cur = p.current?.terminal
                let screen = cur?.terminalContentSnapshot(region: .history(maximumScrollbackRows: 0))?.rows
                    .map { $0.cells.map { $0.isBlank ? " " : $0.text }.joined().trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }.suffix(4).joined(separator: " / ") ?? ""
                report("shell n=\(p.shells.count) sel=\(p.current?.name ?? "-") names=\(p.shells.map(\.name).joined(separator: ",")) running=\(cur?.process.running ?? false) screen=\(screen)")
            }
        case "appearance":
            // 화면 모드 (mode=system|light|dark). 시험 실행에서는 저장하지 않는다
            if let m = info["mode"].flatMap(AppAppearance.init) { AppAppearance.current = m }
            report("appearance \(AppAppearance.current.rawValue)")
        case "settings":
            NSApp.activate(ignoringOtherApps: true)
            // 앱 메뉴의 "설정…"(⌘,) 항목을 눌러 연다
            let appMenu = NSApp.mainMenu?.items.first?.submenu
            if let menu = appMenu, let i = menu.items.firstIndex(where: { $0.keyEquivalent == "," }) {
                menu.performActionForItem(at: i)
                report("settings")
            } else {
                report("settings 메뉴 없음")
            }
        case "close":
            // 제목에 title 이 들어간 창을 닫는다 (설정 창 다시 열기 확인용)
            let t = info["title"] ?? ""
            let list = NSApp.windows.filter { $0.isVisible && $0.title.contains(t) }
            list.forEach { $0.performClose(nil) }
            report("close \(list.count)")
        case "resize":
            // 제목에 title 이 들어간 창의 크기를 바꾼다 (README 스크린샷용). 실제 앱의 저장된 창 위치를 덮지 않게 자동 저장을 끈다
            let t = info["title"] ?? ""
            let w = Double(info["w"] ?? "") ?? 1280, h = Double(info["h"] ?? "") ?? 800
            let list = NSApp.windows.filter { $0.isVisible && (t.isEmpty || $0.title.contains(t)) && $0.frame.width > 100 }
            for win in list {
                win.setFrameAutosaveName("")
                let screen = win.screen?.visibleFrame ?? .zero
                win.setFrame(NSRect(x: screen.minX + 40, y: screen.maxY - h - 40, width: w, height: h), display: true)
            }
            report("resize \(list.count)")
        case "termsize":
            // 탭마다 터미널 칸 수와 웹 화면 모드 (원격 맞춤 확인용)
            report("termsize " + model.tabs.map { t in
                let d = t.terminal.terminalDimensions
                return "\(t.id)=\(d.cols)x\(d.rows)" + (t.remoteDark.map { $0 ? "(dark)" : "(light)" } ?? "")
            }.joined(separator: " "))
        case "gitop":
            // 세션 Git 탭에서 고른 저장소에 작업 (id=탭 id, do=status|hunk|discard|commit|fetch|pull|push|abort|continue,
            //  path= area=staged|unstaged hunk=번호 action=stage|unstage|discard, msg=커밋 메시지, mode=config|merge|rebase|ffOnly, remote=)
            guard let t = model.tabs.first(where: { $0.id == info["id"] }), let path = t.gitRepo else { report("gitop 저장소 없음"); break }
            let repo = t.gitModel(path)
            Task { @MainActor in
                repo.message = nil
                await repo.refresh()
                switch info["do"] ?? "status" {
                case "hunk":
                    let area = GitChange.Area(rawValue: info["area"] ?? "unstaged") ?? .unstaged
                    guard let c = repo.changes.first(where: { $0.path == info["path"] && $0.area == area }) else { break }
                    let d = ParsedDiff(await repo.rawDiff(c))
                    let action: GitRepo.HunkAction = info["action"] == "unstage" ? .unstage : info["action"] == "discard" ? .discard : .stage
                    // lines=블록 안 위치 (0 부터, 쉼표로 구분). 없으면 블록 전체
                    let lines = info["lines"].map { Set($0.split(separator: ",").compactMap { Int($0) }) }
                    await repo.apply(d, hunk: Int(info["hunk"] ?? "0") ?? 0, lines: lines, action)
                case "discard":
                    await repo.discard(repo.changes.filter { $0.path == info["path"] && $0.area != .staged })
                case "commit":
                    repo.draft = info["msg"] ?? ""
                    await repo.commit()
                case "fetch": await repo.fetch()
                case "pull": await repo.pull(GitRepo.PullMode(rawValue: info["mode"] ?? "config") ?? .config)
                case "push": await repo.push(remote: info["remote"])
                case "abort": await repo.resolvePending(continue: false)
                case "continue": await repo.resolvePending(continue: true)
                default: break
                }
                let b = repo.current
                let list = repo.changes.map { "\($0.area.rawValue.prefix(2)):\($0.code):\($0.path)" }.joined(separator: ",")
                var hunks = ""
                if let p = info["path"], let c = repo.changes.first(where: { $0.path == p && $0.area == .unstaged }) {
                    let d = ParsedDiff(await repo.rawDiff(c))
                    hunks = " hunks=\(d.lines.filter { $0.kind == .hunk }.count) split=\(d.splittable)"
                }
                self.report("gitop branch=\(repo.branch) up=\(b?.upstream ?? "-") ahead=\(b?.ahead ?? 0) behind=\(b?.behind ?? 0) "
                    + "pending=\(repo.pending?.title ?? "-") changes=[\(list)]\(hunks) msg=\(repo.message ?? "-") notice=\(repo.notice ?? "-")")
            }
        case "pane":
            // 세션 화면 탭 바꾸기 (id=탭 id, git=1 이면 Git 탭, pane=terminal|conversation|git|files, repo=고를 저장소 경로)
            if let t = model.tabs.first(where: { $0.id == info["id"] }) {
                t.pane = info["pane"].flatMap(SessionTab.Pane.init) ?? (info["git"] == "1" ? .git : .terminal)
                if let r = info["repo"] { t.gitRepo = r }
                report("pane \(t.pane.rawValue) repo=\(t.gitRepo ?? "nil")")
            } else {
                report("pane 탭 없음")
            }
        case "file":
            // 파일 탭에서 폴더를 펼치거나(open=경로) 파일을 고른다(path=경로). 경로는 세션 폴더 기준, mode=view|source|hex, go=-1|1 은 뒤로·앞으로, pin=경로 는 고정해서 열기, close=경로|all 은 탭 닫기
            if let t = model.tabs.first(where: { $0.id == info["id"] }) {
                let full = { (p: String) in (t.files.root as NSString).appendingPathComponent(p) }
                if let d = info["open"] { t.files.focused = full(d); t.files.toggle(full(d)) }
                if let p = info["path"] { t.files.select(full(p)) }
                if let m = info["mode"].flatMap(FileMode.init) { t.files.mode = m }
                if let p = info["pin"] { t.files.select(full(p), pin: true) }
                if let p = info["close"] { t.files.close(p == "all" ? t.files.tabs.map(\.path) : [full(p)]) }
                if let p = info["hover"] { t.files.hovered = full(p) }
                if let g = info["go"].flatMap(Int.init) { t.files.go(g) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    let v = CodeViewer.shared
                    self.report("file \(t.files.selected ?? "nil") tabs=\(t.files.tabs.map { ($0.path == t.files.selected ? "*" : "") + ($0.path as NSString).lastPathComponent + ($0.pinned ? "" : "~") }.joined(separator: ",")) mode=\(t.files.mode.rawValue) rows=\(t.files.rows.count) ready=\(v.ready) lang=\(v.language) error=\(v.error ?? "-")")
                }
            }
        case "find":
            // 파일 탭 Markdown·HTML·PDF 보기의 찾기 (id=탭, q=찾을 글, step=1|-1, close=1, scripts=1|0 은 HTML 스크립트 켜기)
            if let t = model.tabs.first(where: { $0.id == info["id"] }) {
                let f = t.files.find
                if let s = info["scripts"] { t.files.htmlScripts = s == "1" }
                if info["close"] == "1" { f.close() }
                else {
                    if !f.open { f.show() }
                    if let q = info["q"] { f.query = q; f.search(scroll: true) }
                    if let d = info["step"].flatMap(Int.init) { f.step(d) }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    self.report("find findable=\(t.files.findable) open=\(f.open) \(f.index)/\(f.total)")
                }
            }
        case "click":
            // 창의 x,y(왼쪽 위 기준 포인트)를 실제 마우스로 누른 것처럼 클릭한다 (이벤트 대기열을 거쳐 다른 화면이 가로채는지도 본다)
            if let w = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 600 }),
               let x = info["x"].flatMap(Double.init), let y = info["y"].flatMap(Double.init) {
                let at = NSPoint(x: x, y: (w.contentView?.frame.height ?? w.frame.height) - y)
                let hit = w.contentView?.hitTest(at)
                // front=1: 앱을 앞으로 가져와 실제 클릭처럼 처리되게 한다 (뒤에 있으면 SwiftUI 가 탭으로 받지 않음)
                if info["front"] == "1" { NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil) }
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let e = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                        if info["direct"] == "1" { w.sendEvent(e) } else { NSApp.postEvent(e, atStart: false) }
                    }
                }
                var chain: [String] = []
                var v = hit
                while let x = v, chain.count < 8 {
                    let f = x.convert(x.bounds, to: nil)
                    chain.append("\(String(describing: type(of: x)).prefix(40))@\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))")
                    v = x.superview
                }
                report("click win=\(Int(w.frame.width))x\(Int(w.frame.height)) at=\(Int(at.x)),\(Int(at.y)) hit=" + chain.joined(separator: " < "))
            }
        case "input":
            // 창에 입력을 보낸다 (button=3|4 마우스 엄지 버튼, key=자판 번호 를 ⌘ 와 함께, mod=control|shift)
            if let w = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 600 }) {
                let at = NSPoint(x: w.frame.width * 0.7, y: w.frame.height / 2)
                var events: [NSEvent?] = []
                if let b = info["button"].flatMap(Int64.init) {
                    for type in [NSEvent.EventType.otherMouseDown, .otherMouseUp] {
                        let cg = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)?.cgEvent
                        cg?.setIntegerValueField(.mouseEventButtonNumber, value: b)
                        events.append(cg.flatMap(NSEvent.init(cgEvent:)))
                    }
                }
                if let k = info["key"].flatMap(UInt16.init) {
                    let mods: NSEvent.ModifierFlags = ["control": .control, "shift": [.command, .shift], "ctrlshift": [.control, .shift], "none": []][info["mod"] ?? ""] ?? .command
                    let ch = info["chars"] ?? ""
                    events.append(NSEvent.keyEvent(with: .keyDown, location: at, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: w.windowNumber, context: nil, characters: ch, charactersIgnoringModifiers: ch, isARepeat: false, keyCode: k))
                }
                events.compactMap { $0 }.forEach { NSApp.postEvent($0, atStart: false) }
                report("input " + events.map { e in e.map { "\($0.type.rawValue) window=\($0.window === w)" } ?? "nil" }.joined(separator: ", "))
            }
        case "server":
            // 언어 서버 (id=, do=install|remove|recheck). 결과에 상태를 적는다
            let all = LanguageServers.shared
            if let s = LanguageServer.all.first(where: { $0.id == info["id"] }) {
                if info["do"] == "install" { all.install(s) } else if info["do"] == "remove" { all.remove(s) } else if info["do"] == "recheck" { all.recheck(s) }
                report("server \(s.id) \(all.status[s.id].map { "\($0)" } ?? "-") running=\(all.running.contains(s.id)) activity=\(all.activity[s.id] ?? "-")")
            }
        case "js":
            // 코드 보기 화면에서 자바스크립트를 실행한다 (code=…)
            CodeViewer.shared.web.evaluateJavaScript(info["code"] ?? "") { r, e in
                self.report("js \(r.map { "\($0)" } ?? "-") \(e.map { "\(($0 as NSError).userInfo)" } ?? "")")
            }
        case "record":
            // 메인 창 녹화 (시연 영상용). do=start name= | caption text= | stop. 자막은 화면 아래에 그린다
            switch info["do"] {
            case "start":
                let url = dir.appendingPathComponent((info["name"] ?? "demo") + ".mp4")
                ScreenRecorder.current?.stop {}
                ScreenRecorder.current = ScreenRecorder(url: url)
                report("record start \(ScreenRecorder.current?.started == true)")
            case "caption":
                ScreenRecorder.current?.caption = info["text"] ?? ""
                report("record caption")
            case "stop":
                guard let r = ScreenRecorder.current else { report("record 없음"); break }
                ScreenRecorder.current = nil
                r.stop { self.report("record stop \(r.frames) frames \(r.url.lastPathComponent)") }
            default: report("record ?")
            }
        case "editor":
            // 파일 편집 (do=reload|keep|discard|save, path=전체 경로). 저장하지 않은 파일과 충돌 상태를 알려 준다
            let v = CodeViewer.shared
            Task { @MainActor in
                switch info["do"] {
                case "reload": v.reloadFromDisk()
                case "keep": v.keepMine()
                case "discard": if let p = info["path"] { v.discard([p]) }
                case "save": if let p = info["path"] { _ = await v.save(p) }
                default: break
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
                self.report("editor dirty=\(v.dirty.map { ($0 as NSString).lastPathComponent }.sorted()) conflict=\(v.conflict.map { ($0 as NSString).lastPathComponent } ?? "-")")
            }
        case "mdjs":
            // Markdown 보기 화면에서 자바스크립트를 실행한다 (code=…)
            guard let web = MarkdownWebView.current else { report("mdjs 화면 없음"); break }
            web.evaluateJavaScript(info["code"] ?? "") { r, e in
                self.report("mdjs \(r.map { "\($0)" } ?? "-") \(e.map { "\(($0 as NSError).userInfo)" } ?? "")")
            }
        case "branch":
            // 상태 막대 브랜치 누르기 (id=탭 id, dir=작업 폴더, 없으면 세션을 연 폴더)
            if let t = model.tabs.first(where: { $0.id == info["id"] }) {
                model.openGit(dir: info["dir"] ?? t.cwd, tab: t)
                report("branch \(t.pane == .git ? "git" : "window") repo=\(t.gitRepo ?? "nil")")
            } else {
                report("branch 탭 없음")
            }
        case "focus":
            // 알림을 누른 것처럼 세션으로 간다 (id=탭 id)
            if let id = info["id"] {
                model.focus(tabId: id)
                let t = model.tabs.first { $0.id == id }
                report("focus \(model.selectedId ?? "nil") \(t?.pane.rawValue ?? "nil")")
            }
        case "hit":
            // 고른 세션 터미널 한가운데를 누르면 어떤 뷰가 받는지, 첫 응답자는 무엇인지 (클릭이 막혔는지 확인용)
            if let t = model.selected?.terminal, let w = t.window, let cv = w.contentView {
                let p = t.convert(NSPoint(x: t.bounds.midX, y: t.bounds.midY), to: nil)
                let v = cv.hitTest(cv.convert(p, from: nil))
                let isTerm = v.map { $0 === t || $0.isDescendant(of: t) } ?? false
                report("hit \(v.map { String(describing: type(of: $0)) } ?? "nil") terminal=\(isTerm) first=\(w.firstResponder.map { String(describing: type(of: $0)) } ?? "nil")")
            } else {
                report("hit 터미널 없음")
            }
        case "filter":
            // 사이드바 프로필 탭 (id=all 이면 전체)
            model.profileFilter = info["id"] == "all" ? nil : info["id"]
            report("filter \(model.profileFilter ?? "all")")
        case "scroll":
            // 제목에 title 이 들어간 창의 스크롤 위치를 to 로 옮긴다 (top·bottom 또는 0~1)
            report(scroll(title: info["title"] ?? "", to: info["to"] ?? "bottom"))
        case "git":
            // dir 폴더의 git 창을 연다. tab=changes|branches|log 이면 그 탭으로
            if let dir = info["dir"] { model.gitWindowRequest = dir }
            if let tab = info["tab"] {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    NotificationCenter.default.post(name: .gitWindowTab, object: tab)
                }
            }
            report("git \(info["dir"] ?? "") \(info["tab"] ?? "")")
        case "click":
            // 제목에 title 이 들어간 창의 (x, y) 를 마우스로 누른다. 좌표는 창 왼쪽 위 기준 포인트. n=횟수
            let t = info["title"] ?? ""
            guard let w = NSApp.windows.first(where: { $0.isVisible && (t.isEmpty || $0.title.contains(t)) }) else { report("click 창 없음"); break }
            let x = Double(info["x"] ?? "") ?? 0, y = Double(info["y"] ?? "") ?? 0
            let p = NSPoint(x: x, y: w.frame.height - y)
            let hit = w.contentView?.hitTest(w.contentView!.convert(p, from: nil))
            w.makeKeyAndOrderFront(nil)
            // 실제 연타처럼 clickCount 를 1, 2, 3… 으로 올려 큐에 넣는다 (sendEvent 는 추적 루프에서 멈춘다)
            let n = Int(info["n"] ?? "1") ?? 1
            // right=1: 오른쪽 클릭. 메뉴가 떠 있는 동안은 이 채널이 막히므로, 메뉴째로 찍어 shot=이름.png 에 두고 Esc 로 닫는다
            let right = info["right"] == "1"
            if right, let name = info["shot"] {
                let dir = Self.dir
                let timer = Timer(timeInterval: 0.8, repeats: false) { _ in
                    let r = CGRect(x: w.frame.minX, y: (NSScreen.screens.first?.frame.height ?? 0) - w.frame.maxY, width: w.frame.width, height: w.frame.height)
                    // 이 앱의 창(메뉴 포함)만 찍는다. 다른 앱 창까지 찍으면 화면 기록 권한을 묻는다
                    let mine = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
                        .filter { ($0[kCGWindowOwnerPID as String] as? Int32) == getpid() }
                        .compactMap { ($0[kCGWindowNumber as String] as? NSNumber).map { UnsafeRawPointer(bitPattern: $0.uintValue) } }
                    var raw = mine
                    if let ids = CFArrayCreate(nil, &raw, raw.count, nil),
                       let img = CGImage(windowListFromArrayScreenBounds: r, windowArray: ids, imageOption: .bestResolution),
                       let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) {
                        try? png.write(to: dir.appendingPathComponent(name + ".png"))
                    }
                    if let esc = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: w.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) {
                        NSApp.postEvent(esc, atStart: false)
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
            }
            for i in 0..<n {
                for type in right ? [NSEvent.EventType.rightMouseDown, .rightMouseUp] : [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: w.windowNumber, context: nil, eventNumber: i, clickCount: i + 1, pressure: 1) {
                        NSApp.postEvent(e, atStart: false)
                    }
                }
            }
            let hitName = hit.map { String(describing: type(of: $0)) } ?? "nil"
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self.report("click \(hitName)")
            }
        case "push":
            // do=selftest: RFC 8291 시험 값으로 암호화 확인 / do=notify id=탭 kind=waiting|done|failed: 알림을 켠 기기로 보내기
            switch info["do"] {
            case "selftest": report("push selftest \(RemotePush.selfTest() ? "ok" : "fail")")
            case "notify":
                guard let t = model.tabs.first(where: { $0.id == info["id"] }) else { report("push 탭 없음"); break }
                let kind = info["kind"] ?? "waiting"
                RemoteHub.shared.notify(kind, tab: t, title: (kind == "done" ? "✅ 작업 완료 · " : "✋ 입력 필요 · ") + t.displayName,
                                        body: kind == "done" ? "작업을 마쳤어요." : "🔐 Claude needs your permission to use Bash")
                report("push notify \(kind) \(t.id) devices=\(RemoteHub.shared.devices.filter { $0.push != nil }.count)")
            default: report("push ?")
            }
        case "lab":
            // 설정 창 실험실의 원격 접속 (on=1|0)
            model.setRemoteLab(info["on"] == "1")
            report("lab \(model.remoteLab)")
        case "remote":
            // 원격 접속 시험 (do=server|on|off|stop|code|local|approve|reject|remove|rename|retry, method= domain=)
            let hub = RemoteHub.shared, tunnel = hub.tunnel
            let method = info["method"].flatMap(RemoteTunnel.Method.init(rawValue:)) ?? tunnel.method
            if let d = info["domain"] { tunnel.settings.domain = d }
            switch info["do"] {
            case "on": hub.turnOn(method)
            case "off": hub.turnOff()
            case "server": hub.setEnabled(true)
            case "stop": hub.setEnabled(false)
            case "code": hub.newCode()
            case "local": hub.newCode(local: true)
            case "approve": hub.approve()
            case "reject": hub.reject()
            case "remove": hub.devices.forEach(hub.remove)
            case "rename": hub.devices.first.map { hub.rename($0, to: info["name"] ?? "") }
            case "mackey":
                // 고른 탭의 터미널에 실제 키 이벤트를 보낸다
                if let t = model.tabs.first(where: { $0.id == info["id"] }), let w = t.terminal.window,
                   let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: w.windowNumber, context: nil, characters: "x", charactersIgnoringModifiers: "x", isARepeat: false, keyCode: 7) {
                    w.makeFirstResponder(t.terminal)
                    NSApp.postEvent(e, atStart: false)
                }
            case "retry": tunnel.retry()
            case "take": tunnel.takeOver()
            default: break
            }
            report("remote \(hub.pairURL ?? "-") on=\(hub.running) method=\(tunnel.method.rawValue) url=\(tunnel.address?.url ?? "-") link=\(tunnel.link) typed=\(hub.typedCode ?? "-") pending=\(hub.pending?.number ?? "-") devices=\(hub.devices.count) online=\(hub.online.count)")
        case "quit":
            report("quit")
            CodeViewer.skipUnsavedCheck = true
            // 메인 큐 블록 안에서 바로 끝내면 세션 종료를 기다리는 단계가 돌지 못해 멈춘다
            quitApp(force: true)
        default:
            report("unknown \(info["cmd"] ?? "")")
        }
    }

    static func report(_ line: String) {
        try? (line + "\n").write(to: dir.appendingPathComponent("last.txt"), atomically: true, encoding: .utf8)
    }

    @MainActor
    private static func scroll(title: String, to: String) -> String {
        guard let w = NSApp.windows.first(where: { $0.isVisible && $0.title.contains(title) }) else { return "scroll 창 없음" }
        func find(_ v: NSView) -> NSScrollView? {
            if let s = v as? NSScrollView, let doc = s.documentView, doc.frame.height > s.contentSize.height { return s }
            for sub in v.subviews { if let s = find(sub) { return s } }
            return nil
        }
        guard let sv = w.contentView.flatMap(find), let doc = sv.documentView else { return "scroll 대상 없음" }
        let fraction = to == "top" ? 0 : to == "bottom" ? 1 : min(max(Double(to) ?? 1, 0), 1)
        let range = doc.frame.height - sv.contentSize.height
        // 뒤집힌 좌표계면 위가 0, 아니면 아래가 0
        let y = doc.isFlipped ? range * fraction : range * (1 - fraction)
        sv.contentView.scroll(to: NSPoint(x: 0, y: y))
        sv.reflectScrolledClipView(sv.contentView)
        return "scroll \(w.title) \(to)"
    }

    /// 보이는 앱 창을 하나씩 PNG 로 저장한다. 자기 창만 찍으므로 화면 기록 권한이 필요 없다
    @MainActor
    private static func snapshot(name: String) -> [String] {
        var files: [String] = []
        let windows = NSApp.windows.filter { $0.isVisible && $0.windowNumber > 0 && $0.frame.width > 100 }
        for (i, w) in windows.enumerated() {
            guard let cg = CGWindowListCreateImage(
                .null, .optionIncludingWindow, CGWindowID(w.windowNumber), [.boundsIgnoreFraming, .bestResolution])
            else { continue }
            let rep = NSBitmapImageRep(cgImage: cg)
            guard let png = rep.representation(using: .png, properties: [:]) else { continue }
            let url = dir.appendingPathComponent("\(name)-\(i).png")
            if (try? png.write(to: url)) != nil { files.append(url.lastPathComponent) }
        }
        return files
    }
}


// MARK: - 녹화 (시험·시연용)

/// 메인 창을 일정 간격으로 찍어 H.264 영상으로 쓴다. 앱 자신의 창만 찍으므로 화면 기록 권한이 필요 없다
@MainActor
final class ScreenRecorder {
    static var current: ScreenRecorder?
    let url: URL
    private(set) var frames = 0
    private(set) var started = false
    var caption = ""
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var timer: Timer?
    private var start = Date()
    private let size: CGSize
    private let window: NSWindow?
    private static let fps = 15.0
    /// 창 크기 대비 영상 크기 (화면 배율 2 에서 1.5 배)
    private static let scale: CGFloat = 1.5

    init(url: URL) {
        self.url = url
        window = NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.hasPrefix("main") == true }
            ?? NSApp.windows.filter { $0.isVisible && $0.frame.width > 400 }.max { $0.frame.width < $1.frame.width }
        let f = window?.frame.size ?? CGSize(width: 1440, height: 880)
        size = CGSize(width: (f.width * Self.scale / 2).rounded() * 2, height: (f.height * Self.scale / 2).rounded() * 2)
        try? FileManager.default.removeItem(at: url)
        guard window != nil, let w = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 3_000_000, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel],
        ])
        input.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: size.width, kCVPixelBufferHeightKey as String: size.height,
        ])
        w.add(input)
        guard w.startWriting() else { return }
        w.startSession(atSourceTime: .zero)
        writer = w; self.input = input; self.adaptor = adaptor
        started = true
        start = Date()
        capture()
        timer = Timer.scheduledTimer(withTimeInterval: 1 / Self.fps, repeats: true) { _ in MainActor.assumeIsolated { ScreenRecorder.current?.capture() } }
        RunLoop.main.add(timer!, forMode: .common)
    }

    private func capture() {
        guard let window, let input, let adaptor, input.isReadyForMoreMediaData, let pool = adaptor.pixelBufferPool,
              let cg = CGWindowListCreateImage(.null, .optionIncludingWindow, CGWindowID(window.windowNumber), [.boundsIgnoreFraming, .bestResolution])
        else { return }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { return }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
        ctx.setFillColor(NSColor(white: 0.08, alpha: 1).cgColor)
        ctx.fill(CGRect(origin: .zero, size: size))
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(origin: .zero, size: size))
        if !caption.isEmpty { drawCaption(ctx) }
        let t = CMTime(seconds: Date().timeIntervalSince(start), preferredTimescale: 600)
        if adaptor.append(buffer, withPresentationTime: t) { frames += 1 }
    }

    /// 화면 아래 가운데에 반투명 상자와 자막
    private func drawCaption(_ ctx: CGContext) {
        let font = NSFont.systemFont(ofSize: 15 * Self.scale, weight: .semibold)
        let text = NSAttributedString(string: caption, attributes: [.font: font, .foregroundColor: NSColor.white])
        let line = CTLineCreateWithAttributedString(text)
        let b = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
        let pad = 14 * Self.scale
        let box = CGRect(x: (size.width - b.width) / 2 - pad, y: 70 * Self.scale, width: b.width + pad * 2, height: b.height + pad * 1.2)
        ctx.setFillColor(NSColor(white: 0, alpha: 0.78).cgColor)
        ctx.addPath(CGPath(roundedRect: box, cornerWidth: 10 * Self.scale, cornerHeight: 10 * Self.scale, transform: nil))
        ctx.fillPath()
        ctx.textPosition = CGPoint(x: box.minX + pad, y: box.minY + pad * 0.6 - b.minY)
        CTLineDraw(line, ctx)
    }

    func stop(_ done: @escaping () -> Void) {
        timer?.invalidate(); timer = nil
        guard let writer, let input else { done(); return }
        input.markAsFinished()
        writer.finishWriting { DispatchQueue.main.async { done() } }
    }
}
