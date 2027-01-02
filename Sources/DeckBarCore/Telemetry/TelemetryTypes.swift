import Foundation

public enum MemoryPressureLevel: String, Equatable, Sendable, Codable {
    case normal
    case warning
    case critical
    case unknown
}

public enum CPUCoreCluster: String, Equatable, Sendable, Codable {
    case performance
    case efficiency
    case unknown
}

public struct MemoryBreakdown: Equatable, Sendable, Codable {
    public let appBytes: UInt64
    public let wiredBytes: UInt64
    public let compressedBytes: UInt64
    public let cachedFileBytes: UInt64

    public init(internalPages: UInt32, purgeablePages: UInt32, wiredPages: UInt32,
                compressedPages: UInt32, externalPages: UInt32, pageSize: UInt64) {
        appBytes = UInt64(internalPages - min(internalPages, purgeablePages)) &* pageSize
        wiredBytes = UInt64(wiredPages) &* pageSize
        compressedBytes = UInt64(compressedPages) &* pageSize
        cachedFileBytes = (UInt64(externalPages) &+ UInt64(purgeablePages)) &* pageSize
    }

    public var usedBytes: UInt64 { (appBytes &+ wiredBytes) &+ compressedBytes }
}

public struct SystemSnapshot: Equatable, Sendable, Codable {
    public let timestamp: Date
    public let cpuTotal: Double
    public let cpuPerformanceCores: Double?
    public let cpuEfficiencyCores: Double?
    public let memoryUsedBytes: UInt64
    public let memoryTotalBytes: UInt64
    public let memoryPressure: MemoryPressureLevel
    public let diskFreeBytes: UInt64
    public let diskReadBytesPerSec: UInt64
    public let diskWriteBytesPerSec: UInt64
    public let cpuTempCelsius: Double?
    public let fanRpm: [Int]
    public let systemPowerWatts: Double?
    public let netDownBytesPerSec: UInt64
    public let netUpBytesPerSec: UInt64
    public let memoryBreakdown: MemoryBreakdown?
    public let diskImmediatelyAvailableBytes: UInt64?

    public init(
        timestamp: Date,
        cpuTotal: Double,
        cpuPerformanceCores: Double?,
        cpuEfficiencyCores: Double?,
        memoryUsedBytes: UInt64,
        memoryTotalBytes: UInt64,
        memoryPressure: MemoryPressureLevel,
        diskFreeBytes: UInt64,
        diskReadBytesPerSec: UInt64,
        diskWriteBytesPerSec: UInt64,
        cpuTempCelsius: Double?,
        fanRpm: [Int],
        systemPowerWatts: Double?,
        netDownBytesPerSec: UInt64,
        netUpBytesPerSec: UInt64,
        memoryBreakdown: MemoryBreakdown? = nil,
        diskImmediatelyAvailableBytes: UInt64? = nil
    ) {
        self.timestamp = timestamp
        self.cpuTotal = cpuTotal
        self.cpuPerformanceCores = cpuPerformanceCores
        self.cpuEfficiencyCores = cpuEfficiencyCores
        self.memoryUsedBytes = memoryUsedBytes
        self.memoryTotalBytes = memoryTotalBytes
        self.memoryPressure = memoryPressure
        self.diskFreeBytes = diskFreeBytes
        self.diskReadBytesPerSec = diskReadBytesPerSec
        self.diskWriteBytesPerSec = diskWriteBytesPerSec
        self.cpuTempCelsius = cpuTempCelsius
        self.fanRpm = fanRpm
        self.systemPowerWatts = systemPowerWatts
        self.netDownBytesPerSec = netDownBytesPerSec
        self.netUpBytesPerSec = netUpBytesPerSec
        self.memoryBreakdown = memoryBreakdown
        self.diskImmediatelyAvailableBytes = diskImmediatelyAvailableBytes
    }
}

public enum TelemetryRateProfile: String, Equatable, Sendable, Codable, CaseIterable {
    case popoverOpen
    case menuBarVisible
    case menuBarTemperature
    case backgroundIdle
    case backgroundTemperature

    public var interval: TimeInterval {
        switch self {
        case .popoverOpen: 1.5
        case .menuBarVisible, .menuBarTemperature: 2.5
        case .backgroundIdle, .backgroundTemperature: 15.0
        }
    }

    public var includesExpensiveSensors: Bool {
        self == .popoverOpen
    }

    public var includesTemperature: Bool {
        self == .popoverOpen || self == .menuBarTemperature || self == .backgroundTemperature
    }
}

public struct TelemetryDemand: OptionSet, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let cpu = Self(rawValue: 1 << 0)
    public static let memory = Self(rawValue: 1 << 1)
    public static let disk = Self(rawValue: 1 << 2)
    public static let network = Self(rawValue: 1 << 3)
    public static let temperature = Self(rawValue: 1 << 4)
    public static let sensors = Self(rawValue: 1 << 5)
    public static let system: Self = [.cpu, .memory, .disk, .network, .temperature, .sensors]

    public static func menuBar(_ metrics: Set<MenuBarMetric>) -> Self {
        var demand: Self = []
        if metrics.contains(.cpu) { demand.insert(.cpu) }
        if metrics.contains(.memory) { demand.insert(.memory) }
        if metrics.contains(.network) { demand.insert(.network) }
        if metrics.contains(.temperature) { demand.insert(.temperature) }
        return demand
    }
}

public struct TelemetryPresentationContext: Equatable, Sendable, Codable {
    public let isPopoverOpen: Bool
    public let showsMenuBarSummary: Bool

    public let needsTemperature: Bool

    public init(isPopoverOpen: Bool, showsMenuBarSummary: Bool, needsTemperature: Bool = false) {
        self.needsTemperature = needsTemperature
        self.isPopoverOpen = isPopoverOpen
        self.showsMenuBarSummary = showsMenuBarSummary
    }
}

public enum TelemetryRatePolicy {
    public static func profile(for context: TelemetryPresentationContext) -> TelemetryRateProfile {
        if context.isPopoverOpen { return .popoverOpen }
        if context.showsMenuBarSummary { return context.needsTemperature ? .menuBarTemperature : .menuBarVisible }
        return context.needsTemperature ? .backgroundTemperature : .backgroundIdle
    }
}

public struct RuntimeSuspensionState: Equatable, Sendable {
    public var isSystemSleeping: Bool
    public var isScreenSleeping: Bool
    public var isScreenLocked: Bool
    public var isSessionInactive: Bool

    public init(
        isSystemSleeping: Bool = false,
        isScreenSleeping: Bool = false,
        isScreenLocked: Bool = false,
        isSessionInactive: Bool = false
    ) {
        self.isSystemSleeping = isSystemSleeping
        self.isScreenSleeping = isScreenSleeping
        self.isScreenLocked = isScreenLocked
        self.isSessionInactive = isSessionInactive
    }

    public var isDisplayInactive: Bool {
        isSystemSleeping || isScreenSleeping || isScreenLocked || isSessionInactive
    }

    public var allowsNonSafetyBackgroundWork: Bool {
        !isDisplayInactive
    }

    public var allowsSafetyMonitoring: Bool {
        !isSystemSleeping
    }

    public mutating func clearAllForUserInteraction() {
        isSystemSleeping = false
        isScreenSleeping = false
        isScreenLocked = false
        isSessionInactive = false
    }
}
