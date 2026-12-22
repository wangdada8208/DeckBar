import Foundation

public enum AccessibilityAnnouncementPriority: Int, Equatable, Sendable {
    case low
    case medium
    case high
}

public struct AccessibilityAnnouncement: Equatable, Sendable {
    public let message: String
    public let priority: AccessibilityAnnouncementPriority

    public init(message: String, priority: AccessibilityAnnouncementPriority) {
        self.message = message
        self.priority = priority
    }
}

@MainActor
public protocol AccessibilityAnnouncementDispatcher {
    func announce(_ message: String, priority: AccessibilityAnnouncementPriority)
}

@MainActor
public final class NoopAccessibilityAnnouncementDispatcher: AccessibilityAnnouncementDispatcher {
    public init() {}

    public func announce(_ message: String, priority: AccessibilityAnnouncementPriority) {}
}

public typealias VoiceOverStatusProvider = @MainActor () -> Bool

public struct BannerAutoDismissPolicy: Equatable, Sendable {
    public var autoDismissEnabled: Bool
    public var isVoiceOverEnabled: Bool
    public var isInteracting: Bool

    public init(
        autoDismissEnabled: Bool,
        isVoiceOverEnabled: Bool,
        isInteracting: Bool = false
    ) {
        self.autoDismissEnabled = autoDismissEnabled
        self.isVoiceOverEnabled = isVoiceOverEnabled
        self.isInteracting = isInteracting
    }

    public var shouldAutoDismiss: Bool {
        autoDismissEnabled && !isVoiceOverEnabled && !isInteracting
    }

    public static func shouldAutoDisarmTermination(
        autoDismissEnabled: Bool,
        isVoiceOverEnabled: Bool,
        isRowFocusedOrHovered: Bool
    ) -> Bool {
        BannerAutoDismissPolicy(
            autoDismissEnabled: autoDismissEnabled,
            isVoiceOverEnabled: isVoiceOverEnabled,
            isInteracting: isRowFocusedOrHovered
        ).shouldAutoDismiss
    }
}

public struct StatusAnnouncementFilter: Equatable, Sendable {
    private var lastAnnouncement: AccessibilityAnnouncement?

    public init() {}

    public mutating func filter(
        message: String,
        priority: AccessibilityAnnouncementPriority,
        isPopoverVisible: Bool,
        requiresVisiblePopover: Bool = false
    ) -> AccessibilityAnnouncement? {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if requiresVisiblePopover && !isPopoverVisible && priority != .high {
            return nil
        }
        let candidate = AccessibilityAnnouncement(message: trimmed, priority: priority)
        guard candidate != lastAnnouncement else { return nil }
        lastAnnouncement = candidate
        return candidate
    }

    public mutating func resetDeduplication() {
        lastAnnouncement = nil
    }
}

public struct UpdateAnnouncementTracker: Equatable, Sendable {
    private var lastDownloadVersion: SemanticVersion?
    private var lastDownloadMilestone: Int?

    public init() {}

    public mutating func announcement(for state: UpdateState) -> AccessibilityAnnouncement? {
        switch state {
        case .idle:
            resetDownloadProgress()
            return nil
        case .checking:
            resetDownloadProgress()
            return AccessibilityAnnouncement(message: "正在检查更新…", priority: .low)
        case .upToDate:
            resetDownloadProgress()
            return AccessibilityAnnouncement(message: "已是最新版本。", priority: .medium)
        case .available(let update):
            resetDownloadProgress()
            return AccessibilityAnnouncement(message: "发现新版本 v\(update.version)。", priority: .medium)
        case .downloading(let version, let progress):
            let clampedPercent = Int((min(1, max(0, progress)) * 100).rounded())
            let milestone = (clampedPercent / 25) * 25
            if lastDownloadVersion == version && lastDownloadMilestone == milestone {
                return nil
            }
            lastDownloadVersion = version
            lastDownloadMilestone = milestone
            return AccessibilityAnnouncement(
                message: "正在下载 v\(version)，已完成 \(milestone)%。",
                priority: .low
            )
        case .verifying(let version):
            resetDownloadProgress()
            return AccessibilityAnnouncement(message: "正在校验 v\(version) 文件完整性。", priority: .low)
        case .installing(let version):
            resetDownloadProgress()
            return AccessibilityAnnouncement(message: "正在安装 v\(version) 并准备重启。", priority: .low)
        case .failed(let message):
            resetDownloadProgress()
            return AccessibilityAnnouncement(message: message, priority: .high)
        }
    }

    private mutating func resetDownloadProgress() {
        lastDownloadVersion = nil
        lastDownloadMilestone = nil
    }
}
