import CoreImage.CIFilterBuiltins
import SwiftUI

/// 툴바 버튼. 켜져 있으면 강조하고, 누르면 원격 접속 창을 띄운다.
/// 시트로 띄우면 열려 있는 동안 앱을 끌 수 없어 (macOS 가 종료를 거절) 따로 창을 쓴다
struct RemoteWebButton: View {
    @ObservedObject private var hub = RemoteHub.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button { openWindow(id: "remote") } label: {
            Label("원격 접속 (실험실)", systemImage: "ipad.and.iphone")
                .foregroundStyle(hub.running ? AnyShapeStyle(.green) : AnyShapeStyle(.primary))
        }
        .help(hub.running ? "원격 접속이 켜져 있어요" : "폰·태블릿 브라우저에서 세션을 보고 조작해요 (실험실)")
        // 창을 닫아 뒀어도 등록 요청이 오면 띄운다
        .onChange(of: hub.pending?.id) { if $0 != nil { openWindow(id: "remote") } }
    }
}

struct RemoteWindow: View {
    @ObservedObject private var hub = RemoteHub.shared
    @ObservedObject private var tunnel = RemoteHub.shared.tunnel
    /// 다른 방법이 켜져 있어 바꿀지 물어보는 중인 방법
    @State private var switchTo: RemoteTunnel.Method?
    @State private var askTakeOver = false
    /// 보고 있는 탭 (켜 둔 방법과 다를 수 있다)
    @State private var tab = RemoteHub.shared.tunnel.method

    var body: some View {
        VStack(spacing: 0) {
            Form {
                if let p = hub.pending { request(p) }
                Section {
                    SettingRow(title: "원격 접속 켜기") {
                        SettingNote("접속한 기기는 이 Mac 에서 무엇이든 실행할 수 있어요. 켜 둔 채 앱을 끄면 같이 꺼지고, 앱을 다시 켜면 다시 이어져요.")
                        if let e = hub.error { SettingNote(e, .red) }
                    } control: {
                        SettingSwitch("원격 접속 켜기", isOn: Binding(get: { hub.running }, set: { hub.setEnabled($0) }))
                    }
                }
                if hub.running {
                    Section("밖에서 접속하는 방법") {
                        // 켜 둔 방법은 다른 탭을 보고 있어도 알 수 있게 점을 붙인다
                        Picker("방법", selection: $tab) {
                            ForEach(RemoteTunnel.Method.allCases) { Text((hub.active == $0 ? "● " : "") + $0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        switch tab {
                        case .tailscale: tailscale
                        case .funnel: funnel
                        case .cloudflare: cloudflare
                        case .quick: quick
                        }
                    }
                    pair
                }
                if !hub.devices.isEmpty { devices }
            }
            .formStyle(.grouped)
        }
        .frame(width: 560, height: hub.running ? 680 : 300)
        .alert("이미 \(hub.active?.titleBy ?? "") 열려 있어요", isPresented: Binding(get: { switchTo != nil }, set: { if !$0 { switchTo = nil } }),
               presenting: switchTo) { m in
            Button("\(m.titleBy) 바꾸기") { hub.turnOn(m) }
            Button("취소", role: .cancel) {}
        } message: { _ in
            Text("한 번에 하나만 쓸 수 있어요. 지금 방법을 끄고 바꾸면 접속 중인 기기는 끊겨요.")
        }
    }

    private func request(_ p: RemoteHub.Pending) -> some View {
        Section("등록 요청") {
            HStack(spacing: 14) {
                Text(p.number).font(.system(size: 28, weight: .bold, design: .monospaced))
                VStack(alignment: .leading) {
                    Text(p.name).lineLimit(1)
                    Text([p.address, p.via, p.browser].joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                    Text("기기에 같은 숫자가 보일 때만 허용하세요.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("거절") { hub.reject() }
                Button("허용") { hub.approve() }.buttonStyle(.borderedProminent)
            }
        }
    }

    /// 방법 하나: 설명과 켜고 끄는 스위치, 켜 둔 동안의 상태와 주소, 그 방법에 필요한 설정 (켜 둔 동안 잠근다)
    @ViewBuilder private func way<D: View, C: View>(_ m: RemoteTunnel.Method, ready: Bool,
                                                    @ViewBuilder about: @escaping () -> D, @ViewBuilder settings: () -> C) -> some View {
        let on = hub.active == m
        SettingRow(title: "\(m.titleBy) 열기", detail: about) {
            SettingSwitch("\(m.titleBy) 열기", isOn: Binding(get: { hub.active == m }, set: { want in
                if !want { hub.turnOff() } else if hub.active != nil { switchTo = m } else { hub.turnOn(m) }
            }))
            .disabled(!ready && !on)
        }
        if on {
            VStack(alignment: .leading, spacing: 4) {
                if let a = tunnel.address {
                    LabeledContent("접속 주소") { Text(a.url).textSelection(.enabled) }
                }
                linkStatus
            }
        }
        settings().disabled(on)
    }

    private var tailscale: some View {
        way(.tailscale, ready: RemoteTunnel.tool("tailscale") != nil) {
            SettingNote("내 Tailscale 네트워크 안에서만 열려요. 폰·태블릿에 Tailscale 앱을 설치하고 로그인하세요. 주소는 https://Mac이름.tailnet이름.ts.net\(RemoteTunnel.servePath)/ 이고(http·짧은 이름으로 들어와도 이 주소로 옮겨 줘요), 같은 이름에 다른 서비스를 경로로 나눠 열어 둬도 돼요.")
            if hub.active == .tailscale, tunnel.plainHTTP, tunnel.address != nil {
                HStack(alignment: .firstTextBaseline) {
                    SettingNote("Tailscale 의 HTTPS 인증서가 꺼져 있어 http 로 열었어요. 관리 화면 DNS 에서 HTTPS Certificates 를 켜고 원격 접속을 다시 켜면 https 로 열려요. 주소가 바뀌어 기기는 다시 등록해야 해요.", .orange)
                    Spacer()
                    Button("관리 화면 열기") { Self.open("https://login.tailscale.com/admin/dns") }
                }
            }
        } settings: {
            if RemoteTunnel.tool("tailscale") == nil { noTailscale }
        }
    }

    private var funnel: some View {
        way(.funnel, ready: RemoteTunnel.tool("tailscale") != nil) {
            SettingNote("인터넷에 공개되어, 주소를 아는 누구나 접속 화면까지 올 수 있어요.", .orange)
            SettingNote("대신 폰·태블릿에 Tailscale 앱 없이 브라우저만 있으면 돼요. Tailscale 네트워크 관리자가 Funnel 을 허용해 둬야 해요.")
        } settings: {
            if RemoteTunnel.tool("tailscale") == nil { noTailscale }
        }
    }

    private var noTailscale: some View {
        missing("Tailscale 이 없어요", "설치하고 로그인해 주세요.", "https://tailscale.com/download/mac")
    }

    private var cloudflare: some View {
        way(.cloudflare, ready: RemoteTunnel.tool("cloudflared") != nil && RemoteTunnel.cloudflareLoggedIn && tunnel.domainHost != nil) {
            SettingNote("인터넷에 공개되는 주소예요.", .orange)
            SettingNote("켜면 터널을 만들고 내 도메인에 연결하는 것까지 앱이 해요.")
        } settings: {
            SettingRow("내 도메인", "Cloudflare 에 등록한 도메인 아래 쓸 주소예요.") {
                TextField("내 도메인", text: $tunnel.settings.domain, prompt: Text("hub.example.com"))
                    .labelsHidden().multilineTextAlignment(.trailing).frame(width: 220)
            }
            if RemoteTunnel.tool("cloudflared") == nil {
                noCloudflared
            } else if tunnel.loggingIn {
                SettingRow("Cloudflare 로그인 중", "브라우저에서 쓸 도메인을 고르세요.") {
                    ProgressView().controlSize(.small)
                    Button("취소") { tunnel.cancelLogin() }
                }
            } else if !RemoteTunnel.cloudflareLoggedIn {
                SettingRow("Cloudflare 로그인", "이 Mac 에서 한 번 로그인해야 해요.", .red) {
                    Button("로그인") { tunnel.loginCloudflare() }
                }
            }
            SettingRow("Cloudflare Access (강력 추천)", "내 이메일만 허용해 두면 다른 사람은 이 앱 화면까지 오지 못해요.") {
                Button("열기") { Self.open("https://one.dash.cloudflare.com/") }.accessibilityLabel("Cloudflare Access 열기")
            }
        }
    }

    private var quick: some View {
        way(.quick, ready: RemoteTunnel.tool("cloudflared") != nil) {
            SettingNote("인터넷에 공개되고, 회사망에서는 막혀 있을 수 있어요.", .orange)
            SettingNote("계정·도메인 없이 쓰고 주소는 앱이 자동으로 받아 와요. 켤 때마다 주소가 바뀌어서, 앱을 다시 켜면 폰·태블릿도 다시 등록해야 해요.")
        } settings: {
            if RemoteTunnel.tool("cloudflared") == nil { noCloudflared }
        }
    }

    private var noCloudflared: some View {
        missing("cloudflared 가 없어요", "설치한 뒤 다시 확인해 주세요.", "https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/downloads/")
    }

    private func missing(_ title: String, _ text: String, _ url: String) -> some View {
        SettingRow(title, text, .red) {
            Button("설치 페이지 열기") { Self.open(url) }
            Button("다시 확인") { tunnel.recheck() }
        }
    }

    @ViewBuilder private var linkStatus: some View {
        switch tunnel.link {
        case .off: EmptyView()
        case .working(let what):
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                SettingNote(what)
            }
        case .action(let why, let url):
            HStack {
                SettingNote(why, .orange)
                Spacer()
                Button("허용하러 가기") { NSWorkspace.shared.open(url) }
            }
        case .ok:
            Label("연결됐어요. 이 주소로 이 Mac 에 접속할 수 있어요.", systemImage: "checkmark.circle.fill")
                .font(.caption).foregroundStyle(.green)
        case .gated:
            Label("연결됐어요. 앞에 로그인 화면이 있어 끝까지 확인하지는 못했어요.", systemImage: "lock.fill")
                .font(.caption).foregroundStyle(.green)
        case .taken(let name):
            HStack(alignment: .firstTextBaseline) {
                SettingNote("\(name) 은 이미 다른 곳에 연결돼 있어요. 다른 Mac 에서 쓰던 주소라면 이 Mac 으로 가져올 수 있어요.", .orange)
                Spacer()
                Button("이 Mac 으로 가져오기…") { askTakeOver = true }
            }
            .alert("\(name) 을 이 Mac 으로 바꿀까요?", isPresented: $askTakeOver) {
                Button("가져오기", role: .destructive) { tunnel.takeOver() }
                Button("취소", role: .cancel) {}
            } message: {
                Text("Cloudflare 에 있는 이 이름의 DNS 레코드를 이 Mac 의 터널로 덮어써요. 다른 Mac 에서는 이 주소가 끊기고, 웹사이트 등 다른 용도로 쓰던 레코드라면 그 서비스도 끊겨요. 앱에서 되돌릴 수 없어요.")
            }
        case .failed(let why):
            HStack(alignment: .firstTextBaseline) {
                Label(why, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("다시 연결") { tunnel.retry() }.controlSize(.small)
            }
        }
    }

    private var linked: Bool { tunnel.link == .ok || tunnel.link == .gated }

    private var pair: some View {
        Section("기기 등록") {
            if let url = hub.pairURL, hub.codeIsLocal {
                SettingRow("이 Mac 브라우저에서 열었어요", "같은 숫자가 뜨면 위에서 허용하세요. 한 번만 쓸 수 있고 5분 뒤 만료돼요.") {
                    Button("다시 열기") { Self.open(url) }
                    Button("취소") { hub.cancelCode() }
                }
            } else if let url = hub.pairURL {
                HStack(alignment: .top, spacing: 16) {
                    if let img = Self.qr(url) {
                        Image(nsImage: img).interpolation(.none).resizable().frame(width: 150, height: 150)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("폰·태블릿: 카메라로 찍어 여세요.")
                        if let typed = hub.typedCode {
                            Text("다른 컴퓨터: 접속 주소를 열고 이 코드를 입력하세요.")
                            Text(typed.prefix(4) + " " + typed.suffix(4))
                                .font(.system(size: 24, weight: .bold, design: .monospaced)).textSelection(.enabled)
                        } else {
                            SettingNote("입력 코드는 여러 번 틀려서 막았어요. 취소하고 새로 만드세요.", .red)
                        }
                        SettingNote("한 번만 쓸 수 있고 5분 뒤 만료돼요. 다른 사람에게 보내지 마세요.")
                        CopyText(text: url, title: "주소 복사")
                        Button("취소") { hub.cancelCode() }
                    }
                }
            } else {
                SettingRow("다른 기기 등록", linked ? "폰·태블릿은 QR 을 찍고, 컴퓨터는 코드를 입력해요." : "위에서 방법 하나를 켜고 연결된 뒤에 등록할 수 있어요.") {
                    Button("등록하기") { hub.newCode() }.disabled(!linked)
                }
                SettingRow("이 Mac 브라우저", "밖으로 열지 않아도 이 Mac 에서는 볼 수 있어요.") {
                    Button("열기") {
                        hub.newCode(local: true)
                        if let url = hub.pairURL { Self.open(url) }
                    }
                    .accessibilityLabel("이 Mac 브라우저에서 열기")
                }
            }
        }
    }

    private var devices: some View {
        Section {
            ForEach(hub.devices) { d in DeviceRow(device: d, online: hub.online.contains(d.id), pushError: hub.pushError[d.id]) }
        } header: {
            Text("등록한 기기")
        } footer: {
            SettingFooter("30일 동안 접속하지 않으면 다시 등록해야 해요. http 주소로 쓰는 기기는 등록한 지 180일이 지나도 다시 등록해요. 잃어버린 기기는 여기서 삭제하세요.")
        }
    }

    private static func qr(_ s: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(s.utf8)
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        let rep = NSCIImageRep(ciImage: out)
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        return img
    }
}

private struct DeviceRow: View {
    let device: RemoteHub.Device
    let online: Bool
    /// 마지막 푸시 알림이 실패한 이유
    let pushError: String?
    /// 고치는 중인 이름 (nil 이면 보기만)
    @State private var draft: String?
    @FocusState private var focused: Bool

    var body: some View {
        HStack {
            Circle().fill(online ? SwiftUI.Color.green : .gray).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 3) {
                if draft != nil {
                    TextField("", text: Binding(get: { draft ?? "" }, set: { draft = $0 }), prompt: Text("기기 이름"))
                        .labelsHidden().textFieldStyle(.roundedBorder).multilineTextAlignment(.leading)
                        .focused($focused)
                        .onSubmit(commit)
                        .onExitCommand { draft = nil }
                        .onAppear { focused = true }
                } else {
                    Text(device.name).lineLimit(1)
                }
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                Text(device.created.formatted(date: .abbreviated, time: .omitted) + " 등록 · 마지막 접속 " + device.lastSeen.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption).foregroundStyle(.secondary)
                if device.push == nil, let note = device.pushNote {
                    Label("알림 켜기 실패 · " + note, systemImage: "bell.slash")
                        .font(.caption).foregroundStyle(.orange).lineLimit(2).textSelection(.enabled)
                }
                if device.push != nil {
                    Label(pushError.map { "알림 받는 중 · 마지막 전송 실패: " + $0 } ?? "알림 받는 중", systemImage: "bell.fill")
                        .font(.caption).foregroundStyle(pushError == nil ? SwiftUI.Color.secondary : .orange)
                        .lineLimit(2)
                }
            }
            Spacer()
            if draft != nil {
                Button("취소") { draft = nil }
                Button("저장", action: commit)
            } else {
                Button("이름 수정") { draft = device.name }
                Button("삭제") { RemoteHub.shared.remove(device) }
            }
        }
    }

    private var detail: String {
        [device.address, device.via, device.browser].compactMap { $0 }.joined(separator: " · ")
    }

    private func commit() {
        if let draft { RemoteHub.shared.rename(device, to: draft) }
        draft = nil
    }
}

private struct CopyText: View {
    let text: String
    var title = "복사"
    @State private var done = false
    var body: some View {
        Button(done ? "복사했어요" : title) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            done = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { done = false }
        }
        .buttonStyle(.link)
    }
}

extension RemoteWindow {
    static func open(_ url: String) {
        if let u = URL(string: url) { NSWorkspace.shared.open(u) }
    }
}
