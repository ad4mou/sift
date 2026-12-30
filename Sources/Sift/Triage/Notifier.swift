import AppKit
import UserNotifications

/// macOS notifications for mail that matters. Clicking one opens it in Mail.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    /// Called with the Message-ID when you click a notification.
    var onOpen: ((String) -> Void)?

    func requestPermission() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    /// Settings → "Send a test": checks permission and how notifications look.
    func postTest() {
        let content = UNMutableNotificationContent()
        content.title = "Sift"
        content.subtitle = "Test notification"
        content.body = "Important mail and verification codes show up like this."
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "sift-test-\(Date().timeIntervalSince1970)", content: content, trigger: nil))
    }

    func post(_ m: MailMessage, decision: Decision, account: String) {
        let content = UNMutableNotificationContent()
        content.title = m.displaySender
        content.subtitle = m.subject
        content.body = decision.summary.isEmpty ? decision.reason : decision.summary
        content.sound = .default
        content.threadIdentifier = decision.category.rawValue
        if let mid = m.messageID { content.userInfo = ["messageID": mid] }
        let request = UNNotificationRequest(identifier: m.key, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let mid = response.notification.request.content.userInfo["messageID"] as? String else { return }
        await MainActor.run { self.onOpen?(mid) ?? MailLinks.open(messageID: mid) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}

enum MailLinks {
    /// `message://` links open the exact message in Mail.
    static func url(messageID: String) -> URL? {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "<>%/?#+&=")
        guard let enc = "<\(messageID)>".addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "message://\(enc)")
    }

    @MainActor
    static func open(messageID: String) {
        if !Demo.isOn, let url = url(messageID: messageID) { NSWorkspace.shared.open(url) }
    }
}
