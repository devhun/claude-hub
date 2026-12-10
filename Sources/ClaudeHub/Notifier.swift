import Foundation
import UserNotifications

/// macOS 알림. 알림을 누르면 해당 세션 탭으로 이동한다
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    private var onClick: ((String) -> Void)?

    func setup(onClick: @escaping (String) -> Void) {
        self.onClick = onClick
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, error in
            if let error { NSLog("[ClaudeHub] 알림 권한 요청 실패: \(error)") }
        }
    }

    /// 시스템 설정의 이 앱 알림 상태 (권한·배지·배너)를 사람이 읽을 문장으로
    func describeSettings(_ done: @escaping (String) -> Void) {
        UNUserNotificationCenter.current().getNotificationSettings { s in
            func on(_ v: UNNotificationSetting) -> String {
                switch v {
                case .enabled: return "켜짐"
                case .disabled: return "꺼짐"
                default: return "해당 없음"
                }
            }
            let auth: String
            switch s.authorizationStatus {
            case .authorized: auth = "허용"
            case .denied: auth = "거부"
            case .notDetermined: auth = "아직 묻지 않음"
            case .provisional: auth = "임시 허용"
            default: auth = "알 수 없음"
            }
            let text = "권한 \(auth) · 배지 \(on(s.badgeSetting)) · 배너 \(on(s.alertSetting)) · 소리 \(on(s.soundSetting))"
            DispatchQueue.main.async { done(text) }
        }
    }

    /// 업데이트·재설치로 빌드가 바뀌면 이전 빌드가 남긴 알림은 눌러도 이 앱에 전달되지 않는다
    /// (ad-hoc 서명이라 macOS 가 다른 앱으로 봄). 빌드가 바뀐 뒤 처음 켤 때 그 알림을 지운다
    func clearStaleIfBuildChanged() {
        let key = "lastNotificationBuild"
        let exe = Bundle.main.executableURL
        let mtime = exe.flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = "\(version)|\(mtime?.timeIntervalSince1970 ?? 0)"
        let defaults = UserDefaults.standard
        let last = defaults.string(forKey: key)
        defaults.set(build, forKey: key)
        guard let last, last != build else { return }
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
    }

    func post(title: String, subtitle: String?, body: String, tabId: String?) {
        // 시연 인스턴스(README 스크린샷)에서는 진짜 알림을 띄우지 않는다
        if Paths.quietNotifications { return }
        let content = UNMutableNotificationContent()
        content.title = title
        if let subtitle { content.subtitle = subtitle }
        content.body = body
        content.sound = .default
        if let tabId { content.userInfo = ["tab": tabId] }
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if let id = response.notification.request.content.userInfo["tab"] as? String {
            DispatchQueue.main.async { self.onClick?(id) }
        }
        completionHandler()
    }
}
