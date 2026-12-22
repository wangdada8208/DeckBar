import Foundation

public enum DisplayMediaKeyTargetMode: String, CaseIterable, Hashable, Sendable, Codable {
    case displayUnderPointer
    case allExternalDisplays
}

public struct DisplayControlSettings: Equatable, Sendable, Codable {
    public var mediaKeysEnabled: Bool
    public var mediaKeyTargetMode: DisplayMediaKeyTargetMode
    public var floatingOSDEnabled: Bool
    public var continuousBrightnessSyncEnabled: Bool

    public init(
        mediaKeysEnabled: Bool = false,
        mediaKeyTargetMode: DisplayMediaKeyTargetMode = .displayUnderPointer,
        floatingOSDEnabled: Bool = true,
        continuousBrightnessSyncEnabled: Bool = false
    ) {
        self.mediaKeysEnabled = mediaKeysEnabled
        self.mediaKeyTargetMode = mediaKeyTargetMode
        self.floatingOSDEnabled = floatingOSDEnabled
        self.continuousBrightnessSyncEnabled = continuousBrightnessSyncEnabled
    }
}

public enum DisplayOSDKind: String, Equatable, Sendable {
    case brightness
    case volume
}

public struct DisplayOSDPayload: Equatable, Sendable {
    public let displayID: DisplayID
    public let displayName: String
    public let kind: DisplayOSDKind
    public let level: NormalizedLevel
    public let isMuted: Bool

    public init(
        displayID: DisplayID,
        displayName: String,
        kind: DisplayOSDKind,
        level: NormalizedLevel,
        isMuted: Bool = false
    ) {
        self.displayID = displayID
        self.displayName = displayName
        self.kind = kind
        self.level = level
        self.isMuted = isMuted
    }
}
