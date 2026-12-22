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
    case preparing
    case highStereo(micReady: Bool)
    case lowStereo, mono, transitionFailed
    case blockedByBluetoothHID([String])
    case pausedForIdle, pausedForSleep, pausedForLock

    public var badge: String {
        switch self {
        case .off: "已关闭"
        case .unavailable: "仅输入调度"
        case .standardAudio: "标准蓝牙音频"
        case .noHeadset: "未连接支持的耳机"
        case .awaitingReconnect: "等待手动开启"
        case .waitingForPlayback: "等待播放停顿"
        case .waitingForMic: "等待麦克风空闲"
        case .preparing: "正在切换音质"
        case .highStereo(let micReady): micReady ? "麦克风就绪" : "48 kHz 高清立体声"
        case .lowStereo: "24 kHz 低采样率立体声"
        case .mono: "16 kHz 或更低 · 单声道"
        case .transitionFailed: "暂未切换成功"
        case .blockedByBluetoothHID: "受蓝牙键鼠限制"
        case .pausedForIdle: "空闲已暂停"
        case .pausedForSleep: "休眠已暂停"
        case .pausedForLock: "锁屏已暂停"
        }
    }

    public var detail: String? {
        switch self {
        case .waitingForPlayback: "暂停播放片刻，耳机就能切换到 48 kHz。"
        case .waitingForMic: "结束当前通话或关闭正在使用耳机麦克风的应用后，将自动重试。"
        case .blockedByBluetoothHID(let names):
            names.isEmpty
                ? "系统暂时限制高清开麦。断开蓝牙键盘、鼠标、触控板或手柄后会自动重试。"
                : "系统暂时限制高清开麦。断开以下蓝牙设备后会自动重试：\(names.joined(separator: "、"))。"
        case .lowStereo, .mono: "耳机已降低音质。暂停播放并结束当前麦克风使用后会尝试恢复。"
        case .transitionFailed: "可以重新连接耳机，或重新开启高清开麦后再试。"
        case .awaitingReconnect: "已关闭连接时自动开启。重新打开总开关即可使用。"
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

        public init(
            formatAllowed: Bool, isPlaying: Bool, isInHandsFreeProfile: Bool, sampleRate: Double,
            supportsHighStereo: Bool = true
        ) {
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
            !preferences.keepActiveWhilePlaying || !headset.isPlaying
        {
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
                !name.isEmpty, seen.insert(name).inserted
            else { return nil }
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
