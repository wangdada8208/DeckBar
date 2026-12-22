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
        case .unsupported: CoreL10n.protectionBadgeUnsupported
        case .needsAuthorization: CoreL10n.protectionBadgeNeedsAuth
        case .ready: CoreL10n.protectionBadgeReady
        case .active: CoreL10n.protectionBadgeActive
        case .restored: CoreL10n.protectionBadgeRestored
        case .error: CoreL10n.protectionBadgeError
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
            CoreL10n.protectionErrorUnrecognizedAllowlist
        case .duplicateTrackedTarget:
            CoreL10n.protectionErrorDuplicateAXEntry
        case .invalidSnapshot:
            CoreL10n.protectionErrorInvalidSnapshot
        case .malformedLiveActivityFormat:
            CoreL10n.protectionErrorUnrecognizedLiveActivity
        case .controlCenterAccessDenied:
            CoreL10n.protectionErrorMissingControlCenterAuth
        case .controlCenterMissing:
            CoreL10n.protectionErrorControlCenterPlistMissing
        case .controlCenterReadFailed:
            CoreL10n.protectionErrorControlCenterReadFailed
        case .controlCenterWriteFailed:
            CoreL10n.protectionErrorControlCenterWriteFailed
        case .universalAccessAccessDenied:
            CoreL10n.protectionErrorMissingUniversalAccessAuth
        case .universalAccessReadFailed:
            CoreL10n.protectionErrorLiveActivityReadFailed
        case .universalAccessVerificationFailed:
            CoreL10n.protectionErrorLiveActivityVerifyFailed
        case .privateAPIUnavailable:
            CoreL10n.protectionErrorLiveActivityUnsupported
        case .visibilityFormatUnexpected:
            CoreL10n.protectionErrorUnknownVisibilityFormat
        case .verificationFailed:
            CoreL10n.protectionErrorControlCenterVerifyFailed
        }
    }
}
