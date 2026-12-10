import Foundation

public enum SystemMetricCategory: String, CaseIterable, Equatable, Hashable, Sendable, Codable, Identifiable {
    case cpu
    case network
    case memory
    case disk

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .cpu: "CPU"
        case .network: "实时网速"
        case .memory: "内存"
        case .disk: "磁盘"
        }
    }

    public var shortTitle: String {
        switch self {
        case .cpu: "CPU"
        case .network: "网速"
        case .memory: "内存"
        case .disk: "磁盘"
        }
    }

    public var detailTitle: String {
        switch self {
        case .cpu: "CPU 占用"
        case .network: "实时网速"
        case .memory: "内存占用"
        case .disk: "磁盘读写"
        }
    }

    public var symbolName: String {
        switch self {
        case .cpu: "cpu"
        case .network: "network"
        case .memory: "memorychip"
        case .disk: "internaldrive"
        }
    }

    public var samplingMessage: String {
        switch self {
        case .cpu: "正在采样 CPU 占用…"
        case .network: "正在采样实时网速…"
        case .memory: "正在读取进程内存…"
        case .disk: "正在采样磁盘读写…"
        }
    }

    public var emptyStateTitle: String {
        switch self {
        case .cpu: "暂无明显 CPU 占用"
        case .network: "当前暂无网络流量"
        case .memory: "暂无可读取的进程内存"
        case .disk: "当前暂无磁盘读写"
        }
    }

    public var emptyStateMessage: String {
        switch self {
        case .cpu: "目前各可读取进程的 CPU 占用率均接近 0%。"
        case .network: "目前未检测到活跃的进程上传或下载流量。"
        case .memory: "当前没有可读取到物理内存占用的进程。"
        case .disk: "目前未检测到活跃的进程磁盘读写。"
        }
    }
}

public struct ProcessUsageEntry: Identifiable, Equatable, Sendable, Codable {
    public let pid: Int32
    public let name: String
    public let bundleIdentifier: String?
    /// Mach absolute start time of this process instance. Carried through
    /// so termination can re-verify identity before signalling (a reused
    /// PID has a different start time). `nil` for entries composed
    /// without sampling (e.g. nettop-only fallbacks) and test fixtures.
    public let startAbsTime: UInt64?
    public let cpuPercent: Double
    public let memoryBytes: UInt64
    public let diskReadBytesPerSec: Double
    public let diskWriteBytesPerSec: Double
    public let networkDownBytesPerSec: Double
    public let networkUpBytesPerSec: Double
    public let isCurrentUserOwned: Bool

    public init(
        pid: Int32,
        name: String,
        bundleIdentifier: String? = nil,
        startAbsTime: UInt64? = nil,
        cpuPercent: Double = 0,
        memoryBytes: UInt64 = 0,
        diskReadBytesPerSec: Double = 0,
        diskWriteBytesPerSec: Double = 0,
        networkDownBytesPerSec: Double = 0,
        networkUpBytesPerSec: Double = 0,
        isCurrentUserOwned: Bool = false
    ) {
        self.pid = pid
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.startAbsTime = startAbsTime
        self.cpuPercent = cpuPercent
        self.memoryBytes = memoryBytes
        self.diskReadBytesPerSec = diskReadBytesPerSec
        self.diskWriteBytesPerSec = diskWriteBytesPerSec
        self.networkDownBytesPerSec = networkDownBytesPerSec
        self.networkUpBytesPerSec = networkUpBytesPerSec
        self.isCurrentUserOwned = isCurrentUserOwned
    }

    public var id: Int32 { pid }

    /// Mach absolute start time sampled with the entry. This is the
    /// process-instance identity: a reused PID carries a different
    /// value, which is how termination arming and re-verification
    /// distinguish instances.
    public func hasSameInstanceIdentity(as other: ProcessUsageEntry) -> Bool {
        guard pid == other.pid else { return false }
        if let ownStart = startAbsTime, let otherStart = other.startAbsTime {
            return ownStart == otherStart
        }
        return true
    }

    public var diskTotalBytesPerSec: Double {
        let read = diskReadBytesPerSec.isFinite ? max(0, diskReadBytesPerSec) : 0
        let write = diskWriteBytesPerSec.isFinite ? max(0, diskWriteBytesPerSec) : 0
        return read + write
    }

    public var networkTotalBytesPerSec: Double {
        let down = networkDownBytesPerSec.isFinite ? max(0, networkDownBytesPerSec) : 0
        let up = networkUpBytesPerSec.isFinite ? max(0, networkUpBytesPerSec) : 0
        return down + up
    }

    public func primaryValue(for category: SystemMetricCategory) -> Double {
        switch category {
        case .cpu:
            cpuPercent.isFinite ? max(0, cpuPercent) : 0
        case .network:
            networkTotalBytesPerSec
        case .memory:
            Double(memoryBytes)
        case .disk:
            diskTotalBytesPerSec
        }
    }

    public func replacingMetadata(name: String, bundleIdentifier: String?) -> ProcessUsageEntry {
        ProcessUsageEntry(
            pid: pid,
            name: name,
            bundleIdentifier: bundleIdentifier,
            startAbsTime: startAbsTime,
            cpuPercent: cpuPercent,
            memoryBytes: memoryBytes,
            diskReadBytesPerSec: diskReadBytesPerSec,
            diskWriteBytesPerSec: diskWriteBytesPerSec,
            networkDownBytesPerSec: networkDownBytesPerSec,
            networkUpBytesPerSec: networkUpBytesPerSec,
            isCurrentUserOwned: isCurrentUserOwned
        )
    }
}

public enum ProcessNetworkSamplingStatus: Equatable, Sendable, Codable {
    case idle
    case sampling
    case ready
    case unavailable(String)
}

public struct ProcessResourceSnapshot: Equatable, Sendable, Codable {
    public let timestamp: Date
    public let entries: [ProcessUsageEntry]
    public let hasRateBaseline: Bool
    public let networkStatus: ProcessNetworkSamplingStatus
    public let isPartialVisibility: Bool
    public let logicalCPUCount: Int

    public init(
        timestamp: Date,
        entries: [ProcessUsageEntry],
        hasRateBaseline: Bool,
        networkStatus: ProcessNetworkSamplingStatus = .idle,
        isPartialVisibility: Bool = false,
        logicalCPUCount: Int = 1
    ) {
        self.timestamp = timestamp
        self.entries = entries
        self.hasRateBaseline = hasRateBaseline
        self.networkStatus = networkStatus
        self.isPartialVisibility = isPartialVisibility
        self.logicalCPUCount = max(1, logicalCPUCount)
    }

    public static let empty = ProcessResourceSnapshot(
        timestamp: .distantPast,
        entries: [],
        hasRateBaseline: false,
        networkStatus: .idle,
        isPartialVisibility: false,
        logicalCPUCount: 1
    )
}

public struct MachTimebase: Equatable, Sendable, Codable {
    public let numer: UInt32
    public let denom: UInt32

    public init(numer: UInt32, denom: UInt32) {
        self.numer = numer
        self.denom = denom
    }

    public static let nanoseconds = MachTimebase(numer: 1, denom: 1)
    public static let appleSilicon24MHz = MachTimebase(numer: 125, denom: 3)

    public func seconds(fromTickDelta deltaTicks: UInt64) -> Double {
        guard numer > 0, denom > 0, deltaTicks > 0 else { return 0 }
        if numer == denom { return Double(deltaTicks) / 1_000_000_000 }
        let denominator = UInt64(denom)
        let product = deltaTicks.multipliedFullWidth(by: UInt64(numer))
        if product.high < denominator {
            let result = denominator.dividingFullWidth(product)
            return (Double(result.quotient) + Double(result.remainder) / Double(denominator)) / 1_000_000_000
        }
        let nanos = (Double(product.high) * 0x1p64 + Double(product.low)) / Double(denominator)
        return nanos / 1_000_000_000
    }
}

public struct RawProcessSample: Equatable, Sendable, Codable {
    public let pid: Int32
    public let name: String
    public let bundleIdentifier: String?
    public let startAbsTime: UInt64?
    public let cpuUserTicks: UInt64
    public let cpuSystemTicks: UInt64
    public let memoryBytes: UInt64
    public let diskReadBytes: UInt64
    public let diskWriteBytes: UInt64
    public let isCurrentUserOwned: Bool

    public init(
        pid: Int32,
        name: String,
        bundleIdentifier: String? = nil,
        startAbsTime: UInt64? = nil,
        cpuUserTicks: UInt64,
        cpuSystemTicks: UInt64,
        memoryBytes: UInt64,
        diskReadBytes: UInt64,
        diskWriteBytes: UInt64,
        isCurrentUserOwned: Bool = false
    ) {
        self.pid = pid
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.startAbsTime = startAbsTime
        self.cpuUserTicks = cpuUserTicks
        self.cpuSystemTicks = cpuSystemTicks
        self.memoryBytes = memoryBytes
        self.diskReadBytes = diskReadBytes
        self.diskWriteBytes = diskWriteBytes
        self.isCurrentUserOwned = isCurrentUserOwned
    }
}

public struct RawProcessNetworkSample: Equatable, Sendable, Codable {
    public let pid: Int32
    public let processName: String
    public let bytesIn: UInt64
    public let bytesOut: UInt64

    public init(pid: Int32, processName: String, bytesIn: UInt64, bytesOut: UInt64) {
        self.pid = pid
        self.processName = processName
        self.bytesIn = bytesIn
        self.bytesOut = bytesOut
    }
}

public struct ProcessNetworkRate: Equatable, Sendable, Codable {
    public let downBytesPerSec: Double
    public let upBytesPerSec: Double

    public init(downBytesPerSec: Double, upBytesPerSec: Double) {
        self.downBytesPerSec = downBytesPerSec
        self.upBytesPerSec = upBytesPerSec
    }

    public static let zero = ProcessNetworkRate(downBytesPerSec: 0, upBytesPerSec: 0)
}

public enum NettopOutputParser {
    private struct HeaderLayout {
        let hasLeadingTimeColumn: Bool
        let processColumnIndex: Int
        let trailingColumnCount: Int
        let bytesInOffsetFromEnd: Int
        let bytesOutOffsetFromEnd: Int
        let minimumFieldCount: Int
    }

    public static func parseSnapshots(from text: String) -> [[Int32: RawProcessNetworkSample]] {
        var snapshots: [[Int32: RawProcessNetworkSample]] = []
        var currentSnapshot: [Int32: RawProcessNetworkSample] = [:]
        var layout: HeaderLayout?

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let fields = splitCSVFields(trimmed)
            if let nextLayout = parseHeaderLayout(from: fields) {
                if layout != nil {
                    snapshots.append(currentSnapshot)
                    currentSnapshot = [:]
                }
                layout = nextLayout
                continue
            }

            guard let activeLayout = layout,
                  fields.count >= activeLayout.minimumFieldCount else {
                continue
            }

            let processEndIndex = fields.count - activeLayout.trailingColumnCount
            guard processEndIndex > activeLayout.processColumnIndex else { continue }

            let rawProcessToken = fields[activeLayout.processColumnIndex..<processEndIndex]
                .joined(separator: ",")
                .trimmingCharacters(in: .whitespaces)
            guard let (processName, pid) = splitProcessToken(rawProcessToken) else { continue }

            let bytesInIndex = fields.count - 1 - activeLayout.bytesInOffsetFromEnd
            let bytesOutIndex = fields.count - 1 - activeLayout.bytesOutOffsetFromEnd
            guard let bytesIn = parseByteCount(fields[bytesInIndex]),
                  let bytesOut = parseByteCount(fields[bytesOutIndex]) else {
                continue
            }

            currentSnapshot[pid] = RawProcessNetworkSample(
                pid: pid,
                processName: processName,
                bytesIn: bytesIn,
                bytesOut: bytesOut
            )
        }

        if layout != nil {
            snapshots.append(currentSnapshot)
        }
        return snapshots
    }

    public static func parseLatestSnapshot(from text: String) -> [Int32: RawProcessNetworkSample] {
        parseSnapshots(from: text).last ?? [:]
    }

    private static func splitCSVFields(_ line: String) -> [String] {
        var fields = line.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        if fields.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
            fields.removeLast()
        }
        return fields
    }

    private static func parseHeaderLayout(from fields: [String]) -> HeaderLayout? {
        let normalized = fields.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard let bytesInIndex = normalized.lastIndex(of: "bytes_in"),
              let bytesOutIndex = normalized.lastIndex(of: "bytes_out"),
              !normalized.isEmpty else {
            return nil
        }

        let hasLeadingTimeColumn = normalized.first == "time"
        let processColumnIndex = hasLeadingTimeColumn ? 1 : 0
        guard bytesInIndex > processColumnIndex, bytesOutIndex > processColumnIndex else {
            return nil
        }

        let trailingColumnCount = normalized.count - 1 - processColumnIndex
        return HeaderLayout(
            hasLeadingTimeColumn: hasLeadingTimeColumn,
            processColumnIndex: processColumnIndex,
            trailingColumnCount: trailingColumnCount,
            bytesInOffsetFromEnd: normalized.count - 1 - bytesInIndex,
            bytesOutOffsetFromEnd: normalized.count - 1 - bytesOutIndex,
            minimumFieldCount: normalized.count
        )
    }

    private static func splitProcessToken(_ token: String) -> (name: String, pid: Int32)? {
        guard let dotIndex = token.lastIndex(of: ".") else { return nil }
        let name = String(token[..<dotIndex]).trimmingCharacters(in: .whitespaces)
        let pidString = String(token[token.index(after: dotIndex)...]).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty,
              !pidString.isEmpty,
              pidString.allSatisfy(\.isASCII),
              let pid = Int32(pidString),
              pid >= 0 else {
            return nil
        }
        return (name, pid)
    }

    private static func parseByteCount(_ raw: String) -> UInt64? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        if let direct = UInt64(trimmed) {
            return direct
        }

        let parts = trimmed.split(whereSeparator: \.isWhitespace)
        guard parts.count == 2,
              let number = Double(parts[0]),
              number.isFinite,
              number >= 0 else {
            return nil
        }

        let multiplier: Double? = switch parts[1].lowercased() {
        case "b": 1
        case "kib": 1_024
        case "mib": 1_024 * 1_024
        case "gib": 1_024 * 1_024 * 1_024
        case "tib": 1_024 * 1_024 * 1_024 * 1_024
        case "kb": 1_000
        case "mb": 1_000_000
        case "gb": 1_000_000_000
        case "tb": 1_000_000_000_000
        default: nil
        }
        guard let multiplier else { return nil }
        let scaled = (number * multiplier).rounded()
        return UInt64(exactly: scaled)
    }
}

public enum ProcessMetricsCalculator {
    public static let defaultTopLimit = 12

    public static func isSameProcessInstance(previous: RawProcessSample, current: RawProcessSample) -> Bool {
        guard previous.pid == current.pid else { return false }
        if let prevStart = previous.startAbsTime, let currStart = current.startAbsTime {
            return prevStart == currStart
        }
        let prevName = previous.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let currName = current.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !prevName.isEmpty && !currName.isEmpty && prevName != currName {
            return false
        }
        return true
    }

    public static func calculateUsageEntries(
        previous: [RawProcessSample]?,
        current: [RawProcessSample],
        elapsedSeconds dt: Double,
        timebase: MachTimebase = .nanoseconds,
        logicalCPUCount: Int = 1,
        networkRates: [Int32: ProcessNetworkRate] = [:],
        networkNames: [Int32: String] = [:]
    ) -> [ProcessUsageEntry] {
        let validElapsed = dt.isFinite && dt > 0
        let maxCPUPercent = Double(max(1, logicalCPUCount)) * 100.0
        var previousByPID: [Int32: RawProcessSample] = [:]
        if let previous {
            previousByPID.reserveCapacity(previous.count)
            for sample in previous {
                previousByPID[sample.pid] = sample
            }
        }

        var seenPIDs = Set<Int32>()
        seenPIDs.reserveCapacity(current.count)

        var entries: [ProcessUsageEntry] = []
        entries.reserveCapacity(current.count)

        for sample in current {
            seenPIDs.insert(sample.pid)

            var cpuPercent = 0.0
            var diskReadRate = 0.0
            var diskWriteRate = 0.0

            if validElapsed,
               let prev = previousByPID[sample.pid],
               isSameProcessInstance(previous: prev, current: sample) {
                if sample.cpuUserTicks >= prev.cpuUserTicks, sample.cpuSystemTicks >= prev.cpuSystemTicks {
                    let userDelta = sample.cpuUserTicks - prev.cpuUserTicks
                    let systemDelta = sample.cpuSystemTicks - prev.cpuSystemTicks
                    let sum = userDelta.addingReportingOverflow(systemDelta)
                    let cpuSeconds = sum.overflow
                        ? timebase.seconds(fromTickDelta: userDelta) + timebase.seconds(fromTickDelta: systemDelta)
                        : timebase.seconds(fromTickDelta: sum.partialValue)
                    let rawPercent = (cpuSeconds / dt) * 100.0
                    if rawPercent.isFinite, rawPercent > 0 {
                        cpuPercent = min(maxCPUPercent, rawPercent)
                    }
                }

                if sample.diskReadBytes >= prev.diskReadBytes {
                    let deltaRead = sample.diskReadBytes - prev.diskReadBytes
                    let rate = Double(deltaRead) / dt
                    if rate.isFinite, rate > 0 {
                        diskReadRate = rate
                    }
                }

                if sample.diskWriteBytes >= prev.diskWriteBytes {
                    let deltaWrite = sample.diskWriteBytes - prev.diskWriteBytes
                    let rate = Double(deltaWrite) / dt
                    if rate.isFinite, rate > 0 {
                        diskWriteRate = rate
                    }
                }
            }

            let netRate = networkRates[sample.pid] ?? .zero
            entries.append(
                ProcessUsageEntry(
                    pid: sample.pid,
                    name: sample.name,
                    bundleIdentifier: sample.bundleIdentifier,
                    startAbsTime: sample.startAbsTime,
                    cpuPercent: cpuPercent,
                    memoryBytes: sample.memoryBytes,
                    diskReadBytesPerSec: diskReadRate,
                    diskWriteBytesPerSec: diskWriteRate,
                    networkDownBytesPerSec: sanitizedRate(netRate.downBytesPerSec),
                    networkUpBytesPerSec: sanitizedRate(netRate.upBytesPerSec),
                    isCurrentUserOwned: sample.isCurrentUserOwned
                )
            )
        }

        for (pid, rate) in networkRates where !seenPIDs.contains(pid) {
            let down = sanitizedRate(rate.downBytesPerSec)
            let up = sanitizedRate(rate.upBytesPerSec)
            guard down + up > 0 else { continue }
            let fallbackName = networkNames[pid]?.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = (fallbackName?.isEmpty == false) ? fallbackName! : "pid \(pid)"
            entries.append(
                ProcessUsageEntry(
                    pid: pid,
                    name: name,
                    bundleIdentifier: nil,
                    cpuPercent: 0,
                    memoryBytes: 0,
                    diskReadBytesPerSec: 0,
                    diskWriteBytesPerSec: 0,
                    networkDownBytesPerSec: down,
                    networkUpBytesPerSec: up,
                    isCurrentUserOwned: false
                )
            )
        }

        return entries
    }

    public static func calculateNetworkRates(
        previous: [Int32: RawProcessNetworkSample],
        current: [Int32: RawProcessNetworkSample],
        elapsedSeconds dt: Double
    ) -> [Int32: ProcessNetworkRate] {
        guard dt.isFinite, dt > 0 else { return [:] }

        var rates: [Int32: ProcessNetworkRate] = [:]
        rates.reserveCapacity(current.count)

        for (pid, cur) in current {
            guard let prev = previous[pid] else { continue }
            let prevName = prev.processName.trimmingCharacters(in: .whitespacesAndNewlines)
            let curName = cur.processName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !prevName.isEmpty && !curName.isEmpty && prevName != curName {
                continue
            }

            let downRate: Double
            if cur.bytesIn >= prev.bytesIn {
                downRate = sanitizedRate(Double(cur.bytesIn - prev.bytesIn) / dt)
            } else {
                downRate = 0
            }

            let upRate: Double
            if cur.bytesOut >= prev.bytesOut {
                upRate = sanitizedRate(Double(cur.bytesOut - prev.bytesOut) / dt)
            } else {
                upRate = 0
            }

            if downRate > 0 || upRate > 0 {
                rates[pid] = ProcessNetworkRate(downBytesPerSec: downRate, upBytesPerSec: upRate)
            }
        }

        return rates
    }

    public static func rankedEntries(
        from entries: [ProcessUsageEntry],
        category: SystemMetricCategory,
        limit: Int = defaultTopLimit
    ) -> [ProcessUsageEntry] {
        guard limit > 0 else { return [] }
        let filtered = entries.filter { entry in
            let value = entry.primaryValue(for: category)
            return value.isFinite && value > 0
        }

        let sorted = filtered.sorted { lhs, rhs in
            let lhsValue = lhs.primaryValue(for: category)
            let rhsValue = rhs.primaryValue(for: category)
            if lhsValue != rhsValue {
                return lhsValue > rhsValue
            }
            let lhsLower = lhs.name.lowercased()
            let rhsLower = rhs.name.lowercased()
            if lhsLower != rhsLower {
                return lhsLower < rhsLower
            }
            if lhs.name != rhs.name {
                return lhs.name < rhs.name
            }
            return lhs.pid < rhs.pid
        }

        return Array(sorted.prefix(limit))
    }

    public static func maxPrimaryValue(in entries: [ProcessUsageEntry], category: SystemMetricCategory) -> Double {
        entries.reduce(0) { currentMax, entry in
            let value = entry.primaryValue(for: category)
            return value.isFinite ? max(currentMax, value) : currentMax
        }
    }

    public static func relativeBarFraction(
        for entry: ProcessUsageEntry,
        in rankedEntries: [ProcessUsageEntry],
        category: SystemMetricCategory
    ) -> Double {
        relativeBarFraction(for: entry, maxValue: maxPrimaryValue(in: rankedEntries, category: category), category: category)
    }

    public static func relativeBarFraction(
        for entry: ProcessUsageEntry,
        maxValue: Double,
        category: SystemMetricCategory
    ) -> Double {
        let value = entry.primaryValue(for: category)
        guard value.isFinite, value > 0, maxValue.isFinite, maxValue > 0 else { return 0 }
        return min(1, max(0, value / maxValue))
    }

    private static func sanitizedRate(_ value: Double) -> Double {
        guard value.isFinite, value > 0 else { return 0 }
        return value
    }
}

public enum ProcessMetricFormatter {
    public static func cpuPercent(_ value: Double) -> String {
        guard value.isFinite, value > 0 else { return "0.0%" }
        if value < 0.1 {
            return "<0.1%"
        }
        return String(format: "%.1f%%", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    public static func memoryBytes(_ bytes: UInt64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(bytes)
        var unitIndex = 0
        while value >= 1000, unitIndex < units.count - 1 {
            value /= 1000
            unitIndex += 1
        }
        if unitIndex == 0 {
            return "\(bytes) B"
        }
        let format: String
        if unitIndex >= 3 {
            if value >= 100 {
                format = "%.0f %@"
            } else if value >= 10 {
                format = "%.1f %@"
            } else {
                format = "%.2f %@"
            }
        } else {
            format = value >= 100 ? "%.0f %@" : "%.1f %@"
        }
        return String(format: format, locale: Locale(identifier: "en_US_POSIX"), value, units[unitIndex])
    }

    public static func rate(_ bytesPerSec: Double) -> String {
        guard bytesPerSec.isFinite, bytesPerSec > 0 else { return "0 B/s" }
        let units = ["B/s", "KB/s", "MB/s", "GB/s", "TB/s"]
        var value = bytesPerSec
        var unitIndex = 0
        while value >= 1000, unitIndex < units.count - 1 {
            value /= 1000
            unitIndex += 1
        }
        if unitIndex == 0 {
            let rounded = min(999, max(1, Int(value.rounded())))
            return "\(rounded) B/s"
        }
        let format: String
        if unitIndex == 1 {
            format = value >= 10 ? "%.0f %@" : "%.1f %@"
        } else {
            format = value >= 100 ? "%.0f %@" : "%.1f %@"
        }
        return String(format: format, locale: Locale(identifier: "en_US_POSIX"), value, units[unitIndex])
    }

    public static func diskRates(readBytesPerSec: Double, writeBytesPerSec: Double) -> String {
        let hasRead = readBytesPerSec.isFinite && readBytesPerSec > 0
        let hasWrite = writeBytesPerSec.isFinite && writeBytesPerSec > 0
        switch (hasRead, hasWrite) {
        case (true, true):
            return "读 \(rate(readBytesPerSec)) · 写 \(rate(writeBytesPerSec))"
        case (true, false):
            return "读 \(rate(readBytesPerSec))"
        case (false, true):
            return "写 \(rate(writeBytesPerSec))"
        case (false, false):
            return "0 B/s"
        }
    }

    public static func networkRates(downBytesPerSec: Double, upBytesPerSec: Double) -> String {
        let hasDown = downBytesPerSec.isFinite && downBytesPerSec > 0
        let hasUp = upBytesPerSec.isFinite && upBytesPerSec > 0
        switch (hasDown, hasUp) {
        case (true, true):
            return "↓ \(rate(downBytesPerSec)) · ↑ \(rate(upBytesPerSec))"
        case (true, false):
            return "↓ \(rate(downBytesPerSec))"
        case (false, true):
            return "↑ \(rate(upBytesPerSec))"
        case (false, false):
            return "0 B/s"
        }
    }

    public static func metricValue(for entry: ProcessUsageEntry, category: SystemMetricCategory) -> String {
        switch category {
        case .cpu:
            cpuPercent(entry.cpuPercent)
        case .network:
            networkRates(downBytesPerSec: entry.networkDownBytesPerSec, upBytesPerSec: entry.networkUpBytesPerSec)
        case .memory:
            memoryBytes(entry.memoryBytes)
        case .disk:
            diskRates(readBytesPerSec: entry.diskReadBytesPerSec, writeBytesPerSec: entry.diskWriteBytesPerSec)
        }
    }
}

public enum ProcessSafetyPolicy {
    public static let protectedProcessNames: Set<String> = [
        "deckbar",
        "deckbarpowerhelper",
        "kernel_task",
        "launchd",
        "windowserver",
        "loginwindow",
        "finder",
        "访达",
        "dock",
        "程序坞",
        "systemuiserver",
        "bluetoothd",
        "coreaudiod",
        "controlcenter",
        "控制中心",
        "notificationcenter",
        "通知中心",
        "spotlight",
        "mds",
        "mds_stores",
        "diskarbitrationd",
        "opendirectoryd",
        "securityd",
        "trustd",
        "cfprefsd",
        "distnoted",
        "notifyd",
        "powerd",
        "thermald",
        "syslogd",
        "logd",
        "usermanagerd",
        "runningboardd",
        "backboardd",
        "corebrightnessd",
        "hidd",
        "fseventsd",
        "configd",
        "mdnsresponder",
        "coreduetd",
        "audiomxd",
        "displaypolicyd",
        "kernelmanagerd",
        "endpointsecurityd",
        "sandboxd",
        "syspolicyd",
        "windowmanager",
        "usernotificationcenter",
        "pboard",
        "talagentd",
        "suggestd",
        "sharingd",
        "bird",
        "fileproviderd",
        "mdworker",
        "mdworker_shared",
        "tccd"
    ]

    public static let protectedBundleIdentifiers: Set<String> = [
        "com.apple.finder",
        "com.apple.dock",
        "com.apple.loginwindow",
        "com.apple.systemuiserver",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.windowmanager",
        "com.apple.usernotificationcenter",
        "com.apple.suggestd",
        "com.deckbar.app"
    ]

    /// Bundles that may run from a system-library path yet are ordinary
    /// user applications the user is allowed to quit from here.
    public static let terminatableSystemBundleIdentifiers: Set<String> = [
        "com.apple.safari"
    ]

    public static func canTerminate(pid: Int32, name: String, selfPID: Int32) -> Bool {
        guard pid > 1, pid != selfPID else { return false }
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedName.isEmpty else { return false }
        if protectedProcessNames.contains(normalizedName) {
            return false
        }
        return true
    }

    public static func canTerminate(_ entry: ProcessUsageEntry, selfPID: Int32) -> Bool {
        canTerminate(entry, executablePath: nil, selfPID: selfPID)
    }

    /// Full entry check used at termination time. `executablePath` is the
    /// kernel-reported path (`proc_pidpath`) re-read immediately before
    /// signalling: anything living under `/System/Library/` is treated
    /// as a system agent/helper and refused unless its bundle is on the
    /// explicit terminatable allowlist. This structural fallback stops
    /// protection depending on an exhaustive name/bundle list.
    public static func canTerminate(_ entry: ProcessUsageEntry, executablePath: String?, selfPID: Int32) -> Bool {
        guard entry.isCurrentUserOwned else { return false }
        let bundleID = entry.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let bundleID, protectedBundleIdentifiers.contains(bundleID) {
            return false
        }
        if let executablePath {
            var normalizedPath = executablePath.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            // Firmlink alias: kernel paths may surface as
            // /System/Volumes/Data/System/... for the same system volume.
            if normalizedPath.hasPrefix("/system/volumes/data/") {
                normalizedPath = String(normalizedPath.dropFirst("/system/volumes/data".count))
            }
            // Ordinary system applications (/System/Applications/*.app) are
            // user-quittable apps, not agents: never caught by the rule below.
            let isSystemApplication = normalizedPath.hasPrefix("/system/applications/")
            // An app-bundle binary (…/*.app/Contents/MacOS/…) under a
            // system-library framework path is an application executable
            // (e.g. WebKit-spawned Safari helpers), not a daemon agent.
            // Protected bundles/names are still refused above/below.
            let isAppBundleBinary = normalizedPath.contains(".app/contents/macos/")
            if normalizedPath.hasPrefix("/system/library/"), !isSystemApplication, !isAppBundleBinary {
                let isAllowlisted = bundleID.map { terminatableSystemBundleIdentifiers.contains($0) } ?? false
                if !isAllowlisted {
                    return false
                }
            }
        }
        return canTerminate(pid: entry.pid, name: entry.name, selfPID: selfPID)
    }
}
