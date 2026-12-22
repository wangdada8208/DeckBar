import Foundation

public struct BatteryPercentage: Hashable, Sendable, Codable, Comparable {
    public private(set) var value: Int

    public init(clamping value: Int) {
        self.value = min(100, max(0, value))
    }

    public static func < (lhs: BatteryPercentage, rhs: BatteryPercentage) -> Bool {
        lhs.value < rhs.value
    }
}

public enum SleepKeepMode: Equatable, Sendable, Codable {
    case off
    case indefinite
    case timed(until: Date)
    case untilBatteryBelow(percent: BatteryPercentage)
}

public struct PowerKeepState: Equatable, Sendable, Codable {
    public var preventIdleSleep: SleepKeepMode
    public var allowClosedLidOnBattery: Bool
    public var autoDisableBatteryThreshold: BatteryPercentage
    public var autoDisableTempCelsius: Double

    public init(
        preventIdleSleep: SleepKeepMode = .off,
        allowClosedLidOnBattery: Bool = false,
        autoDisableBatteryThreshold: BatteryPercentage = BatteryPercentage(clamping: 20),
        autoDisableTempCelsius: Double = 85
    ) {
        self.preventIdleSleep = preventIdleSleep
        self.allowClosedLidOnBattery = allowClosedLidOnBattery
        self.autoDisableBatteryThreshold = autoDisableBatteryThreshold
        self.autoDisableTempCelsius = autoDisableTempCelsius
    }
}

public struct BatteryStatus: Equatable, Sendable, Codable {
    public let percentage: BatteryPercentage?
    public let isCharging: Bool
    public let isOnACPower: Bool
    public let powerWatts: Double?
    public let healthFraction: Double?
    public let systemLoadWatts: Double?
    public let inputPowerWatts: Double?
    public let adapterWatts: Double?
    public let adapterVoltageVolts: Double?
    public let adapterCurrentAmps: Double?
    public let timeToFullMinutes: Int?
    public let timeToEmptyMinutes: Int?
    public let isFullyCharged: Bool

    public init(
        percentage: BatteryPercentage?, isCharging: Bool, isOnACPower: Bool,
        powerWatts: Double? = nil, healthFraction: Double? = nil,
        systemLoadWatts: Double? = nil, inputPowerWatts: Double? = nil,
        adapterWatts: Double? = nil, adapterVoltageVolts: Double? = nil,
        adapterCurrentAmps: Double? = nil, timeToFullMinutes: Int? = nil,
        timeToEmptyMinutes: Int? = nil, isFullyCharged: Bool = false
    ) {
        self.percentage = percentage
        self.isCharging = isCharging
        self.isOnACPower = isOnACPower
        self.powerWatts = powerWatts
        self.healthFraction = healthFraction
        self.systemLoadWatts = systemLoadWatts
        self.inputPowerWatts = inputPowerWatts
        self.adapterWatts = adapterWatts
        self.adapterVoltageVolts = adapterVoltageVolts
        self.adapterCurrentAmps = adapterCurrentAmps
        self.timeToFullMinutes = timeToFullMinutes
        self.timeToEmptyMinutes = timeToEmptyMinutes
        self.isFullyCharged = isFullyCharged
    }
}

public enum BatteryTelemetry {
    /// Plausible upper bound for a laptop battery voltage reading (30 V).
    public static let maximumPlausibleMillivolts: Int64 = 30_000
    /// Plausible upper bound for instantaneous battery power (300 W).
    public static let maximumPlausibleWatts: Double = 300

    /// Signed instantaneous power from a *signed* millivolt reading.
    ///
    /// Sign convention follows the firmware reading: discharging is
    /// positive on most hardware (some hardware reports the opposite).
    /// Implausible magnitudes (negative voltage, enormous currents) are
    /// discarded instead of surfacing astronomical wattage in the UI.
    public static func watts(signedMilliamps: Int64, millivoltsSigned value: Int64) -> Double? {
        guard value > 0, value <= maximumPlausibleMillivolts else { return nil }
        let watts = Double(signedMilliamps) * Double(value) / 1_000_000
        guard watts.isFinite, abs(watts) <= maximumPlausibleWatts else { return nil }
        return watts
    }

    /// Legacy unsigned entry point kept for existing callers/tests.
    /// Values above the plausible voltage bound are wrapped/negative
    /// encodings (e.g. a negative firmware voltage read as `UInt64`);
    /// they clamp to 0 W rather than producing astronomical wattage.
    /// New code should use the signed entry point above.
    public static func watts(signedMilliamps: Int64, millivolts: UInt64) -> Double {
        guard millivolts <= UInt64(maximumPlausibleMillivolts) else { return 0 }
        return watts(signedMilliamps: signedMilliamps, millivoltsSigned: Int64(millivolts)) ?? 0
    }

    public static func healthFraction(maximum: UInt64, design: UInt64) -> Double? {
        guard maximum > 0, design > 0 else { return nil }
        // Firmware can report raw capacity above design capacity; health
        // above 100% is noise, clamp it to the physical range.
        return min(1, Double(maximum) / Double(design))
    }
}

public enum PowerReleaseReason: String, Equatable, Sendable, Codable {
    case userRequest
    case timerExpired
    case lowBattery
    case overTemperature
    case applicationExit
}

public enum PowerAction: Equatable, Sendable {
    case acquireSleepPrevention(SleepKeepMode)
    case releaseSleepPrevention(reason: PowerReleaseReason)
    // Display sleep goes through
    // `DeckBarCoordinator.sleepDisplaysKeepingSystemAwake()` directly;
    // `PowerPolicy` never produces such an action, so no case exists.
}

public enum PowerAutoDisableReason: String, Equatable, Sendable, Codable {
    case timerExpired
    case lowBattery
    case overTemperature
}

public struct PowerSafetySample: Equatable, Sendable, Codable {
    public let now: Date
    public let batteryPercentage: BatteryPercentage?
    public let isCharging: Bool?
    public let maxTemperatureCelsius: Double?

}
