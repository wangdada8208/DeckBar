public struct CPUCoreTicks: Equatable, Sendable, Codable {
    public let coreID: Int
    public let cluster: CPUCoreCluster
    public let user: UInt64
    public let system: UInt64
    public let idle: UInt64
    public let nice: UInt64

    public init(coreID: Int, cluster: CPUCoreCluster, user: UInt64, system: UInt64, idle: UInt64, nice: UInt64) {
        self.coreID = coreID
        self.cluster = cluster
        self.user = user
        self.system = system
        self.idle = idle
        self.nice = nice
    }

    public var total: UInt64 {
        user + system + idle + nice
    }

    public var busy: UInt64 {
        user + system + nice
    }
}

public struct CPULoadBreakdown: Equatable, Sendable, Codable {
    public let total: Double
    public let performanceCores: Double?
    public let efficiencyCores: Double?
    public let perCore: [Int: Double]

    public init(total: Double, performanceCores: Double?, efficiencyCores: Double?, perCore: [Int: Double]) {
        self.total = total
        self.performanceCores = performanceCores
        self.efficiencyCores = efficiencyCores
        self.perCore = perCore
    }
}

public enum CPUUsageCalculator {
    public static func calculate(previous: [CPUCoreTicks], current: [CPUCoreTicks]) -> CPULoadBreakdown? {
        var perCore: [Int: Double] = [:]
        var totalBusyDelta: UInt64 = 0
        var totalDelta: UInt64 = 0
        var performanceBusyDelta: UInt64 = 0
        var performanceDelta: UInt64 = 0
        var efficiencyBusyDelta: UInt64 = 0
        var efficiencyDelta: UInt64 = 0

        // The OS emits both samples in core order. Match by ID if topology or ordering changes.
        var previousByID: [Int: CPUCoreTicks]?
        for (index, currentCore) in current.enumerated() {
            let previousCore: CPUCoreTicks
            if previous.indices.contains(index), previous[index].coreID == currentCore.coreID {
                previousCore = previous[index]
            } else {
                if previousByID == nil {
                    previousByID = Dictionary(previous.map { ($0.coreID, $0) }, uniquingKeysWith: { first, _ in first })
                }
                guard let matched = previousByID?[currentCore.coreID] else { continue }
                previousCore = matched
            }
            guard currentCore.total >= previousCore.total, currentCore.busy >= previousCore.busy else { continue }
            let deltaTotal = currentCore.total - previousCore.total
            let deltaBusy = currentCore.busy - previousCore.busy
            guard deltaTotal > 0 else { continue }

            perCore[currentCore.coreID] = min(1, max(0, Double(deltaBusy) / Double(deltaTotal)))
            totalBusyDelta += deltaBusy
            totalDelta += deltaTotal

            switch currentCore.cluster {
            case .performance:
                performanceBusyDelta += deltaBusy
                performanceDelta += deltaTotal
            case .efficiency:
                efficiencyBusyDelta += deltaBusy
                efficiencyDelta += deltaTotal
            case .unknown:
                break
            }
        }

        guard totalDelta > 0 else { return nil }
        return CPULoadBreakdown(
            total: min(1, max(0, Double(totalBusyDelta) / Double(totalDelta))),
            performanceCores: performanceDelta > 0 ? min(1, max(0, Double(performanceBusyDelta) / Double(performanceDelta))) : nil,
            efficiencyCores: efficiencyDelta > 0 ? min(1, max(0, Double(efficiencyBusyDelta) / Double(efficiencyDelta))) : nil,
            perCore: perCore
        )
    }
}

public struct NetworkInterfaceCounters: Equatable, Sendable, Codable {
    public let name: String
    public let isLoopback: Bool
    public let isActive: Bool
    public let bytesReceived: UInt64
    public let bytesSent: UInt64

    public init(name: String, isLoopback: Bool, isActive: Bool, bytesReceived: UInt64, bytesSent: UInt64) {
        self.name = name
        self.isLoopback = isLoopback
        self.isActive = isActive
        self.bytesReceived = bytesReceived
        self.bytesSent = bytesSent
    }
}

public struct NetworkRates: Equatable, Sendable, Codable {
    public let downBytesPerSec: UInt64
    public let upBytesPerSec: UInt64

    public init(downBytesPerSec: UInt64, upBytesPerSec: UInt64) {
        self.downBytesPerSec = downBytesPerSec
        self.upBytesPerSec = upBytesPerSec
    }

    public static let zero = NetworkRates(downBytesPerSec: 0, upBytesPerSec: 0)
}

public enum NetworkRateCalculator {
    public static func rates(
        previous: [NetworkInterfaceCounters],
        current: [NetworkInterfaceCounters],
        elapsedSeconds: Double
    ) -> NetworkRates? {
        guard elapsedSeconds.isFinite, elapsedSeconds > 0 else { return nil }
        var down: UInt64 = 0
        var up: UInt64 = 0

        for currentInterface in current where currentInterface.isActive && !currentInterface.isLoopback {
            guard let previousInterface = previous.first(where: { $0.name == currentInterface.name }) else { continue }
            guard currentInterface.bytesReceived >= previousInterface.bytesReceived,
                  currentInterface.bytesSent >= previousInterface.bytesSent else { continue }
            down += UInt64(Double(currentInterface.bytesReceived - previousInterface.bytesReceived) / elapsedSeconds)
            up += UInt64(Double(currentInterface.bytesSent - previousInterface.bytesSent) / elapsedSeconds)
        }

        return NetworkRates(downBytesPerSec: down, upBytesPerSec: up)
    }

    public static func smoothed(previous: NetworkRates?, new: NetworkRates, alpha: Double = 0.35) -> NetworkRates {
        guard let previous else { return new }
        let boundedAlpha = min(1, max(0, alpha))
        func smooth(_ old: UInt64, _ newValue: UInt64) -> UInt64 {
            UInt64((Double(old) * (1 - boundedAlpha) + Double(newValue) * boundedAlpha).rounded())
        }
        return NetworkRates(
            downBytesPerSec: smooth(previous.downBytesPerSec, new.downBytesPerSec),
            upBytesPerSec: smooth(previous.upBytesPerSec, new.upBytesPerSec)
        )
    }
}

public struct DiskIOCounters: Equatable, Sendable, Codable {
    public let bytesRead: UInt64
    public let bytesWritten: UInt64

    public init(bytesRead: UInt64, bytesWritten: UInt64) {
        self.bytesRead = bytesRead
        self.bytesWritten = bytesWritten
    }
}

public struct DiskIORates: Equatable, Sendable, Codable {
    public let readBytesPerSec: UInt64
    public let writeBytesPerSec: UInt64

    public init(readBytesPerSec: UInt64, writeBytesPerSec: UInt64) {
        self.readBytesPerSec = readBytesPerSec
        self.writeBytesPerSec = writeBytesPerSec
    }

    public static let zero = DiskIORates(readBytesPerSec: 0, writeBytesPerSec: 0)
}

public enum DiskRateCalculator {
    public static func rates(previous: DiskIOCounters, current: DiskIOCounters, elapsedSeconds: Double) -> DiskIORates? {
        guard elapsedSeconds.isFinite, elapsedSeconds > 0,
              current.bytesRead >= previous.bytesRead,
              current.bytesWritten >= previous.bytesWritten else { return nil }
        return DiskIORates(
            readBytesPerSec: UInt64(Double(current.bytesRead - previous.bytesRead) / elapsedSeconds),
            writeBytesPerSec: UInt64(Double(current.bytesWritten - previous.bytesWritten) / elapsedSeconds)
        )
    }
}
