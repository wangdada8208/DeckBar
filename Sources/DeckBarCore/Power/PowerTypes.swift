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

    public init(
        percentage: BatteryPercentage?, isCharging: Bool, isOnACPower: Bool,
        powerWatts: Double? = nil, healthFraction: Double? = nil
    ) {
        self.percentage = percentage
        self.isCharging = isCharging
        self.isOnACPower = isOnACPower
        self.powerWatts = powerWatts
        self.healthFraction = healthFraction
    }
}

public enum BatteryTelemetry {
    public static func watts(signedMilliamps: Int64, millivolts: UInt64) -> Double {
        Double(signedMilliamps) * Double(millivolts) / 1_000_000
    }

    public static func healthFraction(maximum: UInt64, design: UInt64) -> Double? {
        guard maximum > 0, design > 0 else { return nil }
        return Double(maximum) / Double(design)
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
    case sleepDisplaysKeepingSystemAwake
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
