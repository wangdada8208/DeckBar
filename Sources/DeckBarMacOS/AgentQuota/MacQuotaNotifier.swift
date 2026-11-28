import Foundation
import DeckBarCore

public protocol QuotaAlertSending: Sendable {
    func send(_ alert: QuotaAlert) async -> Bool
}

#if os(macOS)
import UserNotifications

public actor MacQuotaNotifier: QuotaAlertSending {
    private let center: UNUserNotificationCenter

    public init(center: UNUserNotificationCenter = .current()) {
        self.center = center
    }

    public func requestAuthorizationIfNeeded() async -> Bool {
        do {
            return try await center.requestAuthorization(options: [.alert, .sound])
        } catch {
            return false
        }
    }

    public func send(_ alert: QuotaAlert) async -> Bool {
        guard await requestAuthorizationIfNeeded() else { return false }

        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.body
        content.sound = .default

        let request = UNNotificationRequest(identifier: alert.id, content: content, trigger: nil)
        do {
            try await center.add(request)
            return true
        } catch {
            return false
        }
    }
}
#endif
