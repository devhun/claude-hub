import Foundation
import CryptoKit

/// 원격 웹의 푸시 알림. 기기의 브라우저가 구독한 푸시 서비스(Apple·Google·Mozilla) 주소로 Mac 이 직접 보낸다.
/// - 내용은 기기의 키로 암호화한다 (RFC 8291 aes128gcm). 푸시 서비스는 내용을 볼 수 없다
/// - 이 앱이 보낸다는 것은 VAPID 서명으로 밝힌다 (RFC 8292)
/// - Tailscale 을 거치지 않으므로 폰에서 Tailscale 을 꺼 둬도 알림은 온다 (누르면 열리는 화면은 Mac 에 닿아야 한다)
enum RemotePush {
    struct Subscription: Codable, Equatable {
        let endpoint: String
        /// 기기의 공개키 (P-256, 65바이트 base64url)
        let p256dh: String
        /// 기기의 비밀 값 (16바이트 base64url)
        let auth: String
        var created = Date()
    }

    enum Result { case sent, gone, failed(String) }

    /// 구독 주소로 받을 수 있는 곳: 알려진 푸시 서비스만 (아무 주소로나 요청을 보내지 않게)
    private static let services = ["push.apple.com", "fcm.googleapis.com", "push.services.mozilla.com", "notify.windows.com"]

    static func allowed(_ endpoint: String) -> Bool {
        guard let u = URL(string: endpoint), u.scheme == "https", let host = u.host?.lowercased() else { return false }
        return services.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    // MARK: VAPID 키

    /// 앱 지원 폴더에 0600 으로 둔다 (시험 인스턴스는 CLAUDE_HUB_HOME 아래라 섞이지 않는다)
    private static var keyFile: URL { Paths.supportDir.appendingPathComponent("push-key") }

    static let signingKey: P256.Signing.PrivateKey = {
        if let d = try? Data(contentsOf: keyFile), let k = try? P256.Signing.PrivateKey(rawRepresentation: d) { return k }
        let k = P256.Signing.PrivateKey()
        try? FileManager.default.createDirectory(at: Paths.supportDir, withIntermediateDirectories: true)
        try? k.rawRepresentation.write(to: keyFile, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyFile.path)
        return k
    }()

    /// 브라우저의 applicationServerKey (65바이트 공개키 base64url)
    static var publicKey: String { b64url(signingKey.publicKey.x963Representation) }

    /// VAPID 서명. aud 는 푸시 서비스의 출처, sub 는 연락처 (개인 메일 대신 저장소 주소)
    static func vapid(for endpoint: URL, now: Date = Date()) -> String {
        let aud = "https://" + (endpoint.host ?? "") + (endpoint.port.map { ":\($0)" } ?? "")
        let header = b64url(Data(#"{"typ":"JWT","alg":"ES256"}"#.utf8))
        let claims: [String: Any] = ["aud": aud, "exp": Int(now.timeIntervalSince1970) + 12 * 3600, "sub": "https://github.com/devhun/claude-hub"]
        let body = b64url((try? JSONSerialization.data(withJSONObject: claims, options: [.sortedKeys])) ?? Data())
        let input = header + "." + body
        let sig = (try? signingKey.signature(for: Data(input.utf8)).rawRepresentation) ?? Data()
        return "vapid t=\(input).\(b64url(sig)), k=\(publicKey)"
    }

    // MARK: 암호화 (RFC 8291)

    /// 기기 키로 암호화한 본문. asKey·salt 는 시험할 때만 넘긴다 (평소에는 매번 새로 만든다)
    static func encrypt(_ plain: Data, p256dh: Data, auth: Data,
                        asKey: P256.KeyAgreement.PrivateKey = .init(), salt: Data? = nil) throws -> Data {
        let ua = try P256.KeyAgreement.PublicKey(x963Representation: p256dh)
        let asPublic = asKey.publicKey.x963Representation
        let shared = try asKey.sharedSecretFromKeyAgreement(with: ua).withUnsafeBytes { Data($0) }
        let keyInfo = Data("WebPush: info".utf8) + [0] + p256dh + asPublic
        let ikm = expand(extract(salt: auth, ikm: shared), info: keyInfo, count: 32)
        let salt = salt ?? Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        let prk = extract(salt: salt, ikm: ikm)
        let cek = expand(prk, info: Data("Content-Encoding: aes128gcm".utf8) + [0], count: 16)
        let nonce = expand(prk, info: Data("Content-Encoding: nonce".utf8) + [0], count: 12)
        // 레코드 하나: 내용 + 마지막 레코드 표시(0x02), 채우기 없음
        let box = try AES.GCM.seal(plain + [2], using: SymmetricKey(data: cek), nonce: AES.GCM.Nonce(data: nonce))
        var head = salt
        head += [0, 0, 0x10, 0]                      // 레코드 크기 4096
        head += [UInt8(asPublic.count)] + asPublic
        return head + box.ciphertext + box.tag
    }

    private static func extract(salt: Data, ikm: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: ikm, using: SymmetricKey(data: salt)))
    }

    /// HKDF-Expand (32바이트 이하만 쓰므로 한 블록)
    private static func expand(_ prk: Data, info: Data, count: Int) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: info + [1], using: SymmetricKey(data: prk))).prefix(count)
    }

    // MARK: 보내기

    /// topic: 같은 세션·종류의 알림은 아직 전달되지 않은 앞 알림을 대신한다 (url-safe 32자 이하)
    static func send(_ payload: [String: Any], to sub: Subscription, urgent: Bool, topic: String) async -> Result {
        guard allowed(sub.endpoint), let url = URL(string: sub.endpoint),
              let key = data(b64url: sub.p256dh), let auth = data(b64url: sub.auth) else { return .gone }
        do {
            let plain = try JSONSerialization.data(withJSONObject: payload)
            var r = URLRequest(url: url, timeoutInterval: 20)
            r.httpMethod = "POST"
            r.httpBody = try encrypt(plain, p256dh: key, auth: auth)
            r.setValue("aes128gcm", forHTTPHeaderField: "Content-Encoding")
            r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            r.setValue("3600", forHTTPHeaderField: "TTL")
            r.setValue(urgent ? "high" : "normal", forHTTPHeaderField: "Urgency")
            r.setValue(String(topic.prefix(32)), forHTTPHeaderField: "Topic")
            r.setValue(vapid(for: url), forHTTPHeaderField: "Authorization")
            let (body, response) = try await URLSession.shared.data(for: r)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(status) { return .sent }
            // 구독이 끝났거나 없는 주소: 지운다
            if [404, 410].contains(status) { return .gone }
            let why = String(decoding: body.prefix(200), as: UTF8.self)
            return .failed("푸시 서비스 응답 \(status)" + (why.isEmpty ? "" : ": " + why))
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    // MARK: base64url

    static func b64url(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func data(b64url s: String) -> Data? {
        var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while t.count % 4 != 0 { t += "=" }
        return Data(base64Encoded: t)
    }

    // MARK: 시험 (RFC 8291 부록 A)

    /// RFC 의 키·salt 로 암호화해 RFC 에 적힌 결과와 같은지
    static func selfTest() -> Bool {
        guard let asKey = data(b64url: "yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw").flatMap({ try? P256.KeyAgreement.PrivateKey(rawRepresentation: $0) }),
              let ua = data(b64url: "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4"),
              let auth = data(b64url: "BTBZMqHH6r4Tts7J_aSIgg"), let salt = data(b64url: "DGv6ra1nlYgDCS1FRnbzlw"),
              let out = try? encrypt(Data("When I grow up, I want to be a watermelon".utf8), p256dh: ua, auth: auth, asKey: asKey, salt: salt)
        else { return false }
        return b64url(out) == "DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A_yl95bQpu6cVPTpK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN"
    }
}
