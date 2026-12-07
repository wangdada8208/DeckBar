import Foundation

public enum ClamshellHelperStatus: Equatable, Sendable, Codable {
    case notInstalled
    case needsApproval
    case ready
    case unavailable(String)
}

public struct ClamshellSafetyConfig: Equatable, Sendable, Codable {
    public var batteryThresholdPercent: Int
    public var temperatureThresholdCelsius: Double
    public var autoRestoreOnExit: Bool

    public init(
        batteryThresholdPercent: Int = 20,
        temperatureThresholdCelsius: Double = 85.0,
        autoRestoreOnExit: Bool = true
    ) {
        self.batteryThresholdPercent = batteryThresholdPercent
        self.temperatureThresholdCelsius = temperatureThresholdCelsius
        self.autoRestoreOnExit = autoRestoreOnExit
    }
}

public enum ClamshellDisarmReason: Equatable, Sendable, Codable {
    case manual
    case lowBattery(Int)
    case highTemperature(Double)
    case appTerminating
    case watchdogExpired
}

public enum ClamshellPowerAction: Equatable, Sendable, Codable {
    case none
    case arm
    case disarm(ClamshellDisarmReason)
}

public struct ClamshellSafetyInput: Equatable, Sendable, Codable {
    public var requestedEnabled: Bool
    public var currentlyArmed: Bool
    public var isOnACPower: Bool
    public var batteryPercent: Int? = nil
    public var temperatureCelsius: Double? = nil
    public var isAppTerminating: Bool = false
    public var watchdogDidExpire: Bool = false

}

public struct ClamshellSafetyDecision: Equatable, Sendable, Codable {
    public var action: ClamshellPowerAction
    public var armingAllowed: Bool
    public var explanation: String

}

public struct ClamshellLeaseWatchdogState: Equatable, Sendable, Codable {
    public private(set) var leaseExpiresAt: Date?

    public init(leaseExpiresAt: Date? = nil) {
        self.leaseExpiresAt = leaseExpiresAt
    }

    @discardableResult
    public mutating func renew(leaseSeconds: Int, now: Date) -> Date? {
        guard leaseSeconds > 0 else {
            leaseExpiresAt = nil
            return nil
        }
        let expiresAt = now.addingTimeInterval(TimeInterval(leaseSeconds))
        leaseExpiresAt = expiresAt
        return expiresAt
    }

    public mutating func clear() {
        leaseExpiresAt = nil
    }

    public func isExpired(at now: Date) -> Bool {
        guard let leaseExpiresAt else { return false }
        return now >= leaseExpiresAt
    }
}
