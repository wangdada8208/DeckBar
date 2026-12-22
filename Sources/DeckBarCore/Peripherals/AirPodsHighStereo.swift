import Foundation

public struct AirPodsHighStereoPreferences: Equatable, Sendable {
    public static let idleOptions = [0, 5, 10, 30]
    private static let prefix = "airPodsHighStereo."

    public var isEnabled = false
    public var instantMicEnabled = false
    public var autoEnableOnConnect = true
    public var pauseOnSleep = true
    public var pauseOnScreenLock = false
    public var idlePauseMinutes = 10
    public var keepActiveWhilePlaying = true
    public var selectedHeadsetUID: String?

    public init() {}

    public init(defaults: UserDefaults) {
        self.init()
        isEnabled = read(defaults, "isEnabled") ?? isEnabled
        instantMicEnabled = read(defaults, "instantMicEnabled") ?? instantMicEnabled
        autoEnableOnConnect = read(defaults, "autoEnableOnConnect") ?? autoEnableOnConnect
        pauseOnSleep = read(defaults, "pauseOnSleep") ?? pauseOnSleep
        pauseOnScreenLock = read(defaults, "pauseOnScreenLock") ?? pauseOnScreenLock
        idlePauseMinutes = Self.normalizedIdleMinutes(read(defaults, "idlePauseMinutes") ?? idlePauseMinutes)
        keepActiveWhilePlaying = read(defaults, "keepActiveWhilePlaying") ?? keepActiveWhilePlaying
        selectedHeadsetUID = read(defaults, "selectedHeadsetUID")
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(isEnabled, forKey: Self.prefix + "isEnabled")
        defaults.set(instantMicEnabled, forKey: Self.prefix + "instantMicEnabled")
        defaults.set(autoEnableOnConnect, forKey: Self.prefix + "autoEnableOnConnect")
        defaults.set(pauseOnSleep, forKey: Self.prefix + "pauseOnSleep")
        defaults.set(pauseOnScreenLock, forKey: Self.prefix + "pauseOnScreenLock")
        defaults.set(Self.normalizedIdleMinutes(idlePauseMinutes), forKey: Self.prefix + "idlePauseMinutes")
        defaults.set(keepActiveWhilePlaying, forKey: Self.prefix + "keepActiveWhilePlaying")
        defaults.set(selectedHeadsetUID, forKey: Self.prefix + "selectedHeadsetUID")
    }

    public static func normalizedIdleMinutes(_ minutes: Int) -> Int {
        idleOptions.contains(minutes) ? minutes : 10
    }

    private func read<T>(_ defaults: UserDefaults, _ key: String) -> T? {
        defaults.object(forKey: Self.prefix + key) as? T
    }
}

public enum AirPodsHighStereoState: Equatable, Sendable {
    case off, unavailable, standardAudio, noHeadset, awaitingReconnect, waitingForPlayback, waitingForMic
    case preparing, highStereo(micReady: Bool), lowStereo, mono, transitionFailed
    case blockedByBluetoothHID([String])
    case pausedForIdle, pausedForSleep, pausedForLock

    public var badge: String {
        switch self {
        case .off: CoreL10n.airpodsBadgeOff
        case .unavailable: CoreL10n.airpodsBadgeUnavailable
        case .standardAudio: CoreL10n.airpodsBadgeStandardAudio
        case .noHeadset: CoreL10n.airpodsBadgeNoHeadset
        case .awaitingReconnect: CoreL10n.airpodsBadgeAwaitingReconnect
        case .waitingForPlayback: CoreL10n.airpodsBadgeWaitingForPlayback
        case .waitingForMic: CoreL10n.airpodsBadgeWaitingForMic
        case .preparing: CoreL10n.airpodsBadgePreparing
        case .highStereo(let micReady): micReady ? CoreL10n.airpodsBadgeMicReady : CoreL10n.airpodsBadgeHighStereo
        case .lowStereo: CoreL10n.airpodsBadgeLowStereo
        case .mono: CoreL10n.airpodsBadgeMono
        case .transitionFailed: CoreL10n.airpodsBadgeTransitionFailed
        case .blockedByBluetoothHID: CoreL10n.airpodsBadgeBlockedByHID
        case .pausedForIdle: CoreL10n.airpodsBadgePausedForIdle
        case .pausedForSleep: CoreL10n.airpodsBadgePausedForSleep
        case .pausedForLock: CoreL10n.airpodsBadgePausedForLock
        }
    }

    public var detail: String? {
        switch self {
        case .waitingForPlayback: CoreL10n.airpodsDetailWaitingForPlayback
        case .waitingForMic: CoreL10n.airpodsDetailWaitingForMic
        case .blockedByBluetoothHID(let names):
            names.isEmpty
                ? CoreL10n.airpodsDetailBlockedByHIDGeneric
                : CoreL10n.airpodsDetailBlockedByHIDNamed(names.joined(separator: CoreL10n.airpodsListSeparator))
        case .lowStereo, .mono: CoreL10n.airpodsDetailDegraded
        case .transitionFailed: CoreL10n.airpodsDetailTransitionFailed
        case .awaitingReconnect: CoreL10n.airpodsDetailAwaitingReconnect
        default: nil
        }
    }

    public static func sampleRateLabel(_ hertz: Double) -> String? {
        guard hertz.isFinite, hertz > 0 else { return nil }
        let khz = hertz / 1000
        return String(format: khz.rounded() == khz ? "%.0f kHz" : "%.1f kHz", khz)
    }
}

public enum AirPodsHighStereoPolicy {
    public static func isHeadset(name: String, isBluetooth: Bool, hasInput: Bool, hasOutput: Bool) -> Bool {
        guard isBluetooth, hasInput || hasOutput else { return false }
        return !["speaker", "homepod", "音箱", "扬声器"].contains { name.lowercased().contains($0) }
    }

    /// Minimum nominal sample rate (Hz) that counts as high stereo.
    /// Single source of truth shared with the HAL engine's keeper gating.
    public static let highStereoMinSampleRate: Double = 47_950
    public static let monoMaxSampleRate: Double = 16_050

    public struct Headset: Sendable {
        public var supportsHighStereo: Bool
        public var formatAllowed: Bool
        public var isPlaying: Bool
        public var isInHandsFreeProfile: Bool
        public var sampleRate: Double

        public init(formatAllowed: Bool, isPlaying: Bool, isInHandsFreeProfile: Bool, sampleRate: Double,
                    supportsHighStereo: Bool = true) {
            self.supportsHighStereo = supportsHighStereo
            self.formatAllowed = formatAllowed
            self.isPlaying = isPlaying
            self.isInHandsFreeProfile = isInHandsFreeProfile
            self.sampleRate = sampleRate
        }
    }

    public enum Action: Equatable, Sendable {
        case release, wait, engage
    }

    public struct Decision: Equatable, Sendable {
        public let state: AirPodsHighStereoState
        public let action: Action
    }

    public static func evaluate(
        preferences: AirPodsHighStereoPreferences,
        headset: Headset?,
        bluetoothHIDNames: [String] = [],
        reconnectRequiresManualStart: Bool = false,
        isSleeping: Bool = false,
        isScreenLocked: Bool = false,
        idleSeconds: Double = 0,
        requestedHighStereo: Bool = false,
        micReady: Bool = false
    ) -> Decision {
        guard preferences.isEnabled else { return Decision(state: .off, action: .release) }
        if isSleeping {
            return Decision(state: preferences.pauseOnSleep ? .pausedForSleep : .preparing, action: .release)
        }
        if isScreenLocked && preferences.pauseOnScreenLock {
            return Decision(state: .pausedForLock, action: .release)
        }
        guard let headset else { return Decision(state: .noHeadset, action: .release) }
        if reconnectRequiresManualStart && !preferences.autoEnableOnConnect {
            return Decision(state: .awaitingReconnect, action: .release)
        }
        guard headset.supportsHighStereo else { return Decision(state: .standardAudio, action: .release) }
        guard headset.formatAllowed else {
            return Decision(state: .blockedByBluetoothHID(bluetoothHIDNames), action: .release)
        }
        let idleMinutes = AirPodsHighStereoPreferences.normalizedIdleMinutes(preferences.idlePauseMinutes)
        if idleMinutes > 0, idleSeconds >= Double(idleMinutes * 60),
           !preferences.keepActiveWhilePlaying || !headset.isPlaying {
            return Decision(state: .pausedForIdle, action: .release)
        }
        let handsFree = handsFreeState(headset, micReady: micReady)
        if requestedHighStereo {
            return Decision(state: handsFree ?? .preparing, action: .wait)
        }
        if headset.isInHandsFreeProfile {
            let degraded = handsFree == .mono || handsFree == .lowStereo
            return Decision(state: degraded ? handsFree ?? .waitingForMic : .waitingForMic, action: .wait)
        }
        if headset.isPlaying {
            return Decision(state: .waitingForPlayback, action: .wait)
        }
        return Decision(state: .preparing, action: .engage)
    }

    private static func handsFreeState(_ headset: Headset, micReady: Bool) -> AirPodsHighStereoState? {
        guard headset.isInHandsFreeProfile, headset.sampleRate.isFinite, headset.sampleRate > 0 else { return nil }
        if headset.sampleRate >= highStereoMinSampleRate { return .highStereo(micReady: micReady) }
        if headset.sampleRate <= monoMaxSampleRate { return .mono }
        return .lowStereo
    }

    private static let classicHIDUsages: Set<Int> = [1, 2, 4, 5, 6, 7, 8]

    public static func bluetoothHIDNames(from records: [AirPodsHIDDevice]) -> [String] {
        var seen = Set<String>()
        return records.compactMap { record in
            guard record.transport?.localizedCaseInsensitiveContains("bluetooth") == true,
                  record.usagePage == 0x0D || (record.usagePage == 0x01 && classicHIDUsages.contains(record.usage ?? 0)),
                  let name = record.name?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty, seen.insert(name).inserted else { return nil }
            return name
        }
    }
}

public struct AirPodsHIDDevice: Sendable {
    public let name: String?
    public let transport: String?
    public let usagePage: Int?
    public let usage: Int?

    public init(name: String?, transport: String?, usagePage: Int?, usage: Int?) {
        self.name = name
        self.transport = transport
        self.usagePage = usagePage
        self.usage = usage
    }
}

public struct AirPodsStereoVolume: Equatable, Sendable {
    public let left: Float
    public let right: Float

    public init(left: Float, right: Float) {
        self.left = Self.clamp(left)
        self.right = Self.clamp(right)
    }

    public init(centered level: Float) {
        self.init(left: level, right: level)
    }

    public var peak: Float { max(left, right) }

    public static func clamp(_ level: Float) -> Float {
        level.isFinite ? min(max(level, 0), 1) : 0
    }
}
