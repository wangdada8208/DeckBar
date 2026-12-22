import Foundation

public enum ProtectionIndicatorConstants {
    public static let agentBundleID = "com.apple.accessibility.AXVisualSupportAgent"
    public static let menuBarAgentBundleID = "com.apple.MenuBarAgent"
    public static let statusItemVisibilityKey = "NSStatusItem VisibleCC Item-0"
    public static let trackedApplicationsKey = "trackedApplications"
    public static let controlCenterRelativePreferencesDir =
        "Library/Group Containers/group.com.apple.controlcenter/Library/Preferences"
    public static let controlCenterDomainName = "group.com.apple.controlcenter"
    public static let controlCenterPlistFileName = "group.com.apple.controlcenter.plist"
    public static let universalAccessDomainName = "com.apple.universalaccess"
    public static let universalAccessRelativePlistPath =
        "Library/Preferences/com.apple.universalaccess.plist"
    public static let hiddenClientsKey = "APIUsageLiveActivityHiddenClients"
    public static let displayInUseStateKey = "DisplayInUseState"
    public static let hiddenClientsChangedNotification =
        "com.apple.accessibility.api-usage.live-activity-hidden-clients.changed"
    public static let eventTapAddedNotification = "com.apple.coregraphics.eventTapAdded"
    public static let liveAccessibilityDylibPath = "/usr/lib/libAccessibility.dylib"
    public static let setLiveActivityHiddenSymbol = "_AXAPIUsageSetLiveActivityHiddenForClient"
    public static let getLiveActivityHiddenSymbol = "_AXAPIUsageLiveActivityHiddenForClient"
    public static let minimumSupportedMacOSMajor = 27
    public static let minimumSupportedMacOSMinor = 3

    public static func isSupportedOSVersion(major: Int, minor: Int) -> Bool {
        if major != minimumSupportedMacOSMajor {
            return major > minimumSupportedMacOSMajor
        }
        return minor >= minimumSupportedMacOSMinor
    }
}

public enum VisibilitySnapshot: Codable, Equatable, Sendable {
    /// No original value has been captured yet.
    case unset
    /// The preference key did not exist before DeckBar modified it.
    case absent
    /// The preference key existed with this boolean value before DeckBar modified it.
    case value(Bool)
}

public struct ProtectionIndicatorConfig: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var managedLiveActivityClientIDs: [String]
    public var needsRestoreLiveActivities: Bool
    /// Serialized binary plist representing the original `[key, value]` pair from `trackedApplications`,
    /// or an empty array `[]` when the target entry did not exist originally. `nil` means no snapshot captured.
    public var originalTrackedEntryData: Data?
    public var originalVisibilityCurrentHost: VisibilitySnapshot
    public var originalVisibilityAnyHost: VisibilitySnapshot

    public init(
        isEnabled: Bool = false,
        managedLiveActivityClientIDs: [String] = [],
        needsRestoreLiveActivities: Bool = false,
        originalTrackedEntryData: Data? = nil,
        originalVisibilityCurrentHost: VisibilitySnapshot = .unset,
        originalVisibilityAnyHost: VisibilitySnapshot = .unset
    ) {
        self.isEnabled = isEnabled
        self.managedLiveActivityClientIDs = managedLiveActivityClientIDs
        self.needsRestoreLiveActivities = needsRestoreLiveActivities
        self.originalTrackedEntryData = originalTrackedEntryData
        self.originalVisibilityCurrentHost = originalVisibilityCurrentHost
        self.originalVisibilityAnyHost = originalVisibilityAnyHost
    }

    public var hasSavedControlCenterSnapshot: Bool {
        originalTrackedEntryData != nil
            || originalVisibilityCurrentHost != .unset
            || originalVisibilityAnyHost != .unset
    }

    public var hasPendingRestore: Bool {
        needsRestoreLiveActivities
            || !managedLiveActivityClientIDs.isEmpty
            || hasSavedControlCenterSnapshot
    }

    public mutating func clearControlCenterSnapshot() {
        originalTrackedEntryData = nil
        originalVisibilityCurrentHost = .unset
        originalVisibilityAnyHost = .unset
    }

    public mutating func clearLiveActivityTracking() {
        managedLiveActivityClientIDs = []
        needsRestoreLiveActivities = false
    }
}

public enum ProtectionIndicatorStatus: Equatable, Sendable {
    case unsupported(reason: String)
    case needsAuthorization(controlCenterGranted: Bool, universalAccessGranted: Bool)
    case ready
    case active
    case restored
    case error(message: String)

    public var badgeText: String {
        switch self {
        case .unsupported: "仅 macOS 27.3+"
        case .needsAuthorization: "需授权"
        case .ready: "已就绪"
        case .active: "已隐藏"
        case .restored: "已恢复"
        case .error: "需关注"
        }
    }

    public var isAuthorized: Bool {
        switch self {
        case .unsupported, .needsAuthorization:
            return false
        case .ready, .active, .restored, .error:
            return true
        }
    }
}

public enum ProtectionIndicatorHideReason: String, Equatable, Sendable {
    case manual
    case toggle
    case accessGranted
    case menuBarLaunch
    case agentLaunch
    case wake
    case unlock
    case preferencesChanged
    case eventTap
    case liveActivity
    case periodic

    /// Background recreation events only need to act when AppKit actually wrote
    /// `NSStatusItem VisibleCC Item-0 = true` to AnyHost (meaning a status item exists).
    public var requiresRecreationSignal: Bool {
        switch self {
        case .manual, .toggle, .accessGranted, .menuBarLaunch:
            return false
        case .agentLaunch, .wake, .unlock, .preferencesChanged, .eventTap, .liveActivity, .periodic:
            return true
        }
    }
}

public enum ProtectionIndicatorNudgeDecision: Equatable, Sendable {
    case skip
    case deferUntil(uptime: TimeInterval)
    case run(requiresNudgeCycle: Bool)
}

public struct ProtectionIndicatorStateMachine: Equatable, Sendable {
    public private(set) var isApplying = false
    public private(set) var isLocked = false
    public private(set) var isSleeping = false
    public private(set) var consecutiveFailures = 0
    public private(set) var nextAllowedAttemptUptime: TimeInterval = 0
    public private(set) var lastSuccessfulApplyUptime: TimeInterval?

    public static let baseBackoffSeconds: TimeInterval = 5
    public static let maxBackoffSeconds: TimeInterval = 120
    public static let minimumBackgroundIntervalSeconds: TimeInterval = 1.5

    public init() {}

    public mutating func setLocked(_ locked: Bool) {
        isLocked = locked
    }

    public mutating func setSleeping(_ sleeping: Bool) {
        isSleeping = sleeping
    }

    public mutating func resetBackoff() {
        consecutiveFailures = 0
        nextAllowedAttemptUptime = 0
    }

    public mutating func decide(
        isEnabled: Bool,
        reason: ProtectionIndicatorHideReason,
        currentAllowed: Bool?,
        autosaveVisible: Bool?,
        now: TimeInterval
    ) -> ProtectionIndicatorNudgeDecision {
        guard isEnabled, !isApplying else { return .skip }
        if isLocked || isSleeping {
            return .skip
        }
        if reason.requiresRecreationSignal && autosaveVisible != true {
            return .skip
        }
        let isForced = !reason.requiresRecreationSignal
        if !isForced && now < nextAllowedAttemptUptime {
            return .deferUntil(uptime: nextAllowedAttemptUptime)
        }
        // When `isAllowed` is already false, Control Center ignores a plain false->false write.
        // We nudge true -> settle -> false so MenuBarAgent actively tears down the status item.
        let needsCycle = currentAllowed != true
        return .run(requiresNudgeCycle: needsCycle)
    }

    public mutating func beginApply() {
        isApplying = true
    }

    public mutating func finishApplySuccess(now: TimeInterval) {
        isApplying = false
        consecutiveFailures = 0
        lastSuccessfulApplyUptime = now
        nextAllowedAttemptUptime = now + Self.minimumBackgroundIntervalSeconds
    }

    public mutating func finishApplyFailure(now: TimeInterval) {
        isApplying = false
        consecutiveFailures += 1
        let exponent = min(consecutiveFailures - 1, 5)
        let multiplier = pow(3.0, Double(exponent))
        let delay = min(Self.maxBackoffSeconds, Self.baseBackoffSeconds * multiplier)
        nextAllowedAttemptUptime = now + delay
    }
}

public enum ProtectionIndicatorError: Error, LocalizedError, Equatable, Sendable {
    case unrecognizedTrackedApplications
    case duplicateTrackedTarget
    case invalidSnapshot
    case malformedLiveActivityFormat
    case controlCenterAccessDenied
    case controlCenterMissing
    case controlCenterReadFailed
    case controlCenterWriteFailed
    case universalAccessAccessDenied
    case universalAccessReadFailed
    case universalAccessVerificationFailed
    case privateAPIUnavailable
    case visibilityFormatUnexpected
    case verificationFailed

    public var errorDescription: String? {
        switch self {
        case .unrecognizedTrackedApplications:
            "无法识别控制中心的菜单栏列表格式，已停止修改以避免影响其他图标。"
        case .duplicateTrackedTarget:
            "检测到重复的 AXVisualSupportAgent 条目，已跳过修改。"
        case .invalidSnapshot:
            "已保存的原始菜单栏快照无效，无法自动还原。"
        case .malformedLiveActivityFormat:
            "无法识别系统的实时活动偏好格式，已跳过修改。"
        case .controlCenterAccessDenied:
            "尚未获得控制中心偏好目录访问权限，请先完成授权。"
        case .controlCenterMissing:
            "未找到控制中心偏好文件，请先在系统设置中打开“菜单栏”后重试。"
        case .controlCenterReadFailed:
            "无法读取控制中心菜单栏设置。"
        case .controlCenterWriteFailed:
            "无法写入控制中心菜单栏设置，请确认已授权 Preferences 目录。"
        case .universalAccessAccessDenied:
            "尚未获得 com.apple.universalaccess.plist 写入权限，请先完成授权。"
        case .universalAccessReadFailed:
            "无法读取系统实时活动设置。"
        case .universalAccessVerificationFailed:
            "写入实时活动设置后未能验证生效。"
        case .privateAPIUnavailable:
            "当前 macOS 版本不包含实时活动控制接口，已自动跳过。"
        case .visibilityFormatUnexpected:
            "检测到未知的菜单栏可见性键值格式，已停止修改。"
        case .verificationFailed:
            "修改控制中心菜单栏设置后未能验证生效。"
        }
    }
}
