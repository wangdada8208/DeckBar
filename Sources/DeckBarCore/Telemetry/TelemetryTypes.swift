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
        netUpBytesPerSec: UInt64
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
