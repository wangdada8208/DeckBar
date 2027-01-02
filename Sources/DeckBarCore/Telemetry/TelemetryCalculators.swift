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
        // Saturating addition: this public value type must never trap on
        // adversarial near-`UInt64.max` components (the production Mach
        // counters are 32-bit and cannot overflow in practice).
        var result = user
        result = saturatingAdd(result, system)
        result = saturatingAdd(result, idle)
        result = saturatingAdd(result, nice)
        return result
    }

    public var busy: UInt64 {
        var result = user
        result = saturatingAdd(result, system)
        result = saturatingAdd(result, nice)
        return result
    }

    private func saturatingAdd(_ lhs: UInt64, _ rhs: UInt64) -> UInt64 {
        let sum = lhs.addingReportingOverflow(rhs)
        return sum.overflow ? UInt64.max : sum.partialValue
    }
}

public struct CPULoadBreakdown: Equatable, Sendable, Codable {
    public let total: Double
    public let performanceCores: Double?
    public let efficiencyCores: Double?
    public let perCore: [Int: Double]

}

public enum CPUUsageCalculator {
    public static func calculate(
        previous: [CPUCoreTicks],
        current: [CPUCoreTicks],
        wrapping32BitCounters: Bool = false
    ) -> CPULoadBreakdown? {
        var perCore: [Int: Double] = [:]
        var totalBusyDelta: UInt64 = 0
        var totalDelta: UInt64 = 0
        var performanceBusyDelta: UInt64 = 0
        var performanceDelta: UInt64 = 0
        var efficiencyBusyDelta: UInt64 = 0
        var efficiencyDelta: UInt64 = 0

        for (index, currentCore) in current.enumerated() {
            let previousCore: CPUCoreTicks
            if index < previous.count && previous[index].coreID == currentCore.coreID {
                previousCore = previous[index]
            } else if let matched = previous.first(where: { $0.coreID == currentCore.coreID }) {
                previousCore = matched
            } else {
                continue
            }
            let deltaBusy: UInt64
            let deltaTotal: UInt64
            if wrapping32BitCounters {
                func delta(_ current: UInt64, _ previous: UInt64) -> UInt64 {
                    UInt64(UInt32(truncatingIfNeeded: current) &- UInt32(truncatingIfNeeded: previous))
                }
                let busyDelta = delta(currentCore.user, previousCore.user)
                    &+ delta(currentCore.system, previousCore.system)
                    &+ delta(currentCore.nice, previousCore.nice)
                deltaBusy = busyDelta
                deltaTotal = busyDelta &+ delta(currentCore.idle, previousCore.idle)
            } else {
                guard currentCore.total >= previousCore.total, currentCore.busy >= previousCore.busy else { continue }
                deltaTotal = currentCore.total - previousCore.total
                deltaBusy = currentCore.busy - previousCore.busy
            }
            guard deltaTotal > 0 else { continue }

            perCore[currentCore.coreID] = min(1, max(0, Double(deltaBusy) / Double(deltaTotal)))
            totalBusyDelta &+= deltaBusy
            totalDelta &+= deltaTotal

            switch currentCore.cluster {
            case .performance:
                performanceBusyDelta &+= deltaBusy
                performanceDelta &+= deltaTotal
            case .efficiency:
                efficiencyBusyDelta &+= deltaBusy
                efficiencyDelta &+= deltaTotal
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

    public static let zero = NetworkRates(downBytesPerSec: 0, upBytesPerSec: 0)
}

public enum NetworkRateCalculator {
    public static func rates(
        previous: [NetworkInterfaceCounters],
        current: [NetworkInterfaceCounters],
        elapsedSeconds: Double
    ) -> NetworkRates? {
        guard let elapsedNanoseconds = RateInterval.nanoseconds(elapsedSeconds) else { return nil }
        return rates(previous: previous, current: current, elapsedNanoseconds: elapsedNanoseconds)
    }

    public static func rates(
        previous: [NetworkInterfaceCounters],
        current: [NetworkInterfaceCounters],
        elapsedNanoseconds: UInt64
    ) -> NetworkRates? {
        guard elapsedNanoseconds > 0 else { return nil }
        var down = ByteDelta()
        var up = ByteDelta()
        var seen = Set<String>()

        for currentInterface in current where currentInterface.isActive && !currentInterface.isLoopback {
            // Only the current end's activity gates the rate: an interface
            // that flapped DOWN between samples must not drop a whole
            // interval of traffic (Wi-Fi roam / sleep-wake).
            guard seen.insert(currentInterface.name).inserted,
                  let previousInterface = previous.first(where: { $0.name == currentInterface.name && !$0.isLoopback }) else { continue }
            if currentInterface.bytesReceived >= previousInterface.bytesReceived {
                down.add(currentInterface.bytesReceived - previousInterface.bytesReceived)
            }
            if currentInterface.bytesSent >= previousInterface.bytesSent {
                up.add(currentInterface.bytesSent - previousInterface.bytesSent)
            }
        }

        return NetworkRates(downBytesPerSec: down.rate(over: elapsedNanoseconds), upBytesPerSec: up.rate(over: elapsedNanoseconds))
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

    public static let zero = DiskIORates(readBytesPerSec: 0, writeBytesPerSec: 0)
}

public enum DiskRateCalculator {
    public static func rates(previous: DiskIOCounters, current: DiskIOCounters, elapsedSeconds: Double) -> DiskIORates? {
        guard let elapsedNanoseconds = RateInterval.nanoseconds(elapsedSeconds) else { return nil }
        return rates(previous: previous, current: current, elapsedNanoseconds: elapsedNanoseconds)
    }

    public static func rates(previous: DiskIOCounters, current: DiskIOCounters, elapsedNanoseconds: UInt64) -> DiskIORates? {
        guard elapsedNanoseconds > 0 else { return nil }
        // A single counter moving backwards (e.g. a removable volume was
        // ejected between samples) must not zero out the whole interval:
        // that direction contributes nothing, the other still reports.
        let readDelta = current.bytesRead >= previous.bytesRead ? current.bytesRead - previous.bytesRead : 0
        let writeDelta = current.bytesWritten >= previous.bytesWritten ? current.bytesWritten - previous.bytesWritten : 0
        return DiskIORates(
            readBytesPerSec: ByteDelta(low: readDelta).rate(over: elapsedNanoseconds),
            writeBytesPerSec: ByteDelta(low: writeDelta).rate(over: elapsedNanoseconds)
        )
    }
}

private enum RateInterval {
    static func nanoseconds(_ seconds: Double) -> UInt64? {
        UInt64(exactly: (seconds * 1_000_000_000).rounded())
    }
}

private struct ByteDelta {
    var low: UInt64 = 0
    private var high: UInt64 = 0

    init(low: UInt64 = 0) {
        self.low = low
    }

    mutating func add(_ bytes: UInt64) {
        let sum = low.addingReportingOverflow(bytes)
        low = sum.partialValue
        if sum.overflow { high &+= 1 }
    }

    func rate(over nanoseconds: UInt64) -> UInt64 {
        let scaledLow = low.multipliedFullWidth(by: 1_000_000_000)
        let scaledHigh = high.multipliedReportingOverflow(by: 1_000_000_000)
        let upper = scaledLow.high.addingReportingOverflow(scaledHigh.partialValue)
        guard !scaledHigh.overflow, !upper.overflow, upper.partialValue < nanoseconds else { return .max }
        return nanoseconds.dividingFullWidth((upper.partialValue, scaledLow.low)).quotient
    }
}
