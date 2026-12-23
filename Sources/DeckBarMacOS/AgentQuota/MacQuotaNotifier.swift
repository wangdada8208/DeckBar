import Foundation
import DeckBarCore

public protocol QuotaAlertSending: Sendable {
    func send(_ alert: QuotaAlert) async -> Bool
}

#if os(macOS)
import UserNotifications

public actor MacQuotaNotifier: QuotaAlertSending {
    private enum AuthorizationState: Sendable {
        case authorized
        case notDetermined
        case other
    }

    private let center: UNUserNotificationCenter

    public init(center: UNUserNotificationCenter = .current()) {
        self.center = center
    }

    private func authorizationState() async -> AuthorizationState {
        await withCheckedContinuation { continuation in
            center.getNotificationSettings { settings in
                let state: AuthorizationState
                switch settings.authorizationStatus {
                case .authorized, .provisional:
                    state = .authorized
                case .notDetermined:
                    state = .notDetermined
                default:
                    state = .other
                }
                continuation.resume(returning: state)
            }
        }
    }

    /// Explicit, user-initiated authorization only (e.g. enabling alerts in Settings).
    /// The background poll path must never call this.
    public func requestAuthorizationIfNeeded() async -> Bool {
        switch await authorizationState() {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                center.requestAuthorization(options: [.alert, .sound]) { granted, error in
                    continuation.resume(returning: error == nil && granted)
                }
            }
        case .other:
            return false
        }
    }

    public func send(_ alert: QuotaAlert) async -> Bool {
        // Check status first: only post when already authorized. Never prompt
        // from the background quota poll.
        guard await authorizationState() == .authorized else { return false }

        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.body
        content.sound = .default

        let request = UNNotificationRequest(identifier: alert.id, content: content, trigger: nil)
        return await withCheckedContinuation { continuation in
            center.add(request) { error in
                continuation.resume(returning: error == nil)
            }
        }
    }
}
#endif
