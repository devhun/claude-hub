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

    func post(title: String, subtitle: String?, body: String, tabId: String?) {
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
