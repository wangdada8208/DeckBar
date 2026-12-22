import Foundation
import DeckBarCore

public enum NotificationAuthorizationState: Equatable, Sendable {
    case notDetermined
    case authorized
    case denied
}

public protocol QuotaAlertSending: Sendable {
    func send(_ alert: QuotaAlert) async -> Bool
    func authorizationState() async -> NotificationAuthorizationState
    func requestAuthorizationIfNeeded() async -> Bool
}

public extension QuotaAlertSending {
    func authorizationState() async -> NotificationAuthorizationState {
        .notDetermined
    }

    func requestAuthorizationIfNeeded() async -> Bool {
        false
    }
}

#if os(macOS)
import UserNotifications

public actor MacQuotaNotifier: QuotaAlertSending {
    private let center: UNUserNotificationCenter

    public init(center: UNUserNotificationCenter = .current()) {
        self.center = center
    }

    public func authorizationState() async -> NotificationAuthorizationState {
        let status = await center.notificationSettings().authorizationStatus
        switch status {
        case .authorized, .provisional:
            return .authorized
        case .denied:
            return .denied
        case .notDetermined:
            return .notDetermined
        @unknown default:
            return .notDetermined
        }
    }

    /// Explicit, user-initiated authorization only (e.g. enabling alerts in Settings).
    /// The background poll path must never call this.
    public func requestAuthorizationIfNeeded() async -> Bool {
        let status = await center.notificationSettings().authorizationStatus
        switch status {
        case .authorized, .provisional:
            return true
        case .notDetermined:
            do {
                return try await center.requestAuthorization(options: [.alert, .sound])
            } catch {
                return false
            }
        default:
            return false
        }
    }

    public func send(_ alert: QuotaAlert) async -> Bool {
        // Check status first: only post when already authorized. Never prompt
        // from the background quota poll.
        let status = await center.notificationSettings().authorizationStatus
        guard status == .authorized || status == .provisional else { return false }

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
