import Foundation

public enum MediaKeyType: Int, Equatable, Sendable {
    /// NX_KEYTYPE_SOUND_UP
    case volumeUp = 0
    /// NX_KEYTYPE_SOUND_DOWN
    case volumeDown = 1
    /// NX_KEYTYPE_BRIGHTNESS_UP
    case brightnessUp = 2
    /// NX_KEYTYPE_BRIGHTNESS_DOWN
    case brightnessDown = 3
    /// NX_KEYTYPE_MUTE
    case mute = 7
}

public struct SystemDefinedMediaKeyEvent: Equatable, Sendable {
    /// NX_SUBTYPE_AUX_CONTROL_BUTTONS
    public static let auxControlButtonsSubtype: Int16 = 8
    /// Key-down state nibble in NX_SYSDEFINED data1
    public static let keyDownState: Int = 0x0A
    /// Key-up state nibble in NX_SYSDEFINED data1
    public static let keyUpState: Int = 0x0B

    public let keyType: MediaKeyType
    public let isKeyDown: Bool
    public let isRepeat: Bool

    public init(keyType: MediaKeyType, isKeyDown: Bool, isRepeat: Bool = false) {
        self.keyType = keyType
        self.isKeyDown = isKeyDown
        self.isRepeat = isRepeat
    }

    public init?(subtype: Int16, data1: Int) {
        guard subtype == Self.auxControlButtonsSubtype else { return nil }
        let rawKeyCode = (data1 & 0xFFFF0000) >> 16
        guard let keyType = MediaKeyType(rawValue: rawKeyCode) else { return nil }
        let keyFlags = data1 & 0x0000FFFF
        let keyState = (keyFlags & 0xFF00) >> 8
        guard keyState == Self.keyDownState || keyState == Self.keyUpState else { return nil }
        self.keyType = keyType
        self.isKeyDown = keyState == Self.keyDownState
        self.isRepeat = (keyFlags & 0x1) != 0
    }
}

public enum MediaKeyAction: Equatable, Sendable {
    case adjustBrightness(displayIDs: [DisplayID], deltaSteps: Int)
    case adjustVolume(displayIDs: [DisplayID], deltaSteps: Int)
    case toggleMute(displayIDs: [DisplayID])
}

public enum MediaKeyEventDisposition: Equatable, Sendable {
    case passThrough
    case consumeOnly
    case handle(MediaKeyAction)
}

public enum DisplayMediaKeyRouter {
    public static func route(
        event: SystemDefinedMediaKeyEvent,
        settings: DisplayControlSettings,
        displays: [DisplayItem],
        pointerDisplayID: DisplayID?
    ) -> MediaKeyEventDisposition {
        guard settings.mediaKeysEnabled else { return .passThrough }

        let onlineDisplays = displays.filter(\.isOnline)
        let externalDisplays = onlineDisplays.filter { !$0.isBuiltIn }
        guard !externalDisplays.isEmpty else { return .passThrough }

        let candidateTargets: [DisplayItem]
        switch settings.mediaKeyTargetMode {
        case .displayUnderPointer:
            guard let pointerDisplayID,
                  let pointedDisplay = onlineDisplays.first(where: { $0.id == pointerDisplayID }) else {
                return .passThrough
            }
            // Requirement 3: Pass built-in display media keys through to macOS unchanged.
            guard !pointedDisplay.isBuiltIn else { return .passThrough }
            candidateTargets = [pointedDisplay]
        case .allExternalDisplays:
            candidateTargets = externalDisplays
        }

        let action: MediaKeyAction
        switch event.keyType {
        case .brightnessUp:
            action = .adjustBrightness(displayIDs: candidateTargets.map(\.id), deltaSteps: 1)
        case .brightnessDown:
            action = .adjustBrightness(displayIDs: candidateTargets.map(\.id), deltaSteps: -1)
        case .volumeUp:
            let volumeTargets = candidateTargets.filter(\.supportsVolume)
            guard !volumeTargets.isEmpty else { return .passThrough }
            action = .adjustVolume(displayIDs: volumeTargets.map(\.id), deltaSteps: 1)
        case .volumeDown:
            let volumeTargets = candidateTargets.filter(\.supportsVolume)
            guard !volumeTargets.isEmpty else { return .passThrough }
            action = .adjustVolume(displayIDs: volumeTargets.map(\.id), deltaSteps: -1)
        case .mute:
            let volumeTargets = candidateTargets.filter(\.supportsVolume)
            guard !volumeTargets.isEmpty else { return .passThrough }
            action = .toggleMute(displayIDs: volumeTargets.map(\.id))
        }

        // Consume matching key-up events without re-triggering the action.
        guard event.isKeyDown else { return .consumeOnly }
        // Ignore key repeats for mute so holding the mute key does not rapidly toggle.
        if event.keyType == .mute && event.isRepeat {
            return .consumeOnly
        }
        return .handle(action)
    }
}
