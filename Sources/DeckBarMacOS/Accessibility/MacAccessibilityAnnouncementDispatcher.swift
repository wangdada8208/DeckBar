#if os(macOS)
import AppKit
import DeckBarCore
import Foundation

extension AccessibilityAnnouncementPriority {
    var nsAccessibilityPriority: NSAccessibilityPriorityLevel {
        switch self {
        case .low: .low
        case .medium: .medium
        case .high: .high
        }
    }
}

@MainActor
public final class MacAccessibilityAnnouncementDispatcher: AccessibilityAnnouncementDispatcher {
    public init() {}

    public func announce(_ message: String, priority: AccessibilityAnnouncementPriority) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let app = NSApp else { return }
        NSAccessibility.post(
            element: app as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: trimmed,
                .priority: priority.nsAccessibilityPriority.rawValue
            ]
        )
    }
}
#endif
