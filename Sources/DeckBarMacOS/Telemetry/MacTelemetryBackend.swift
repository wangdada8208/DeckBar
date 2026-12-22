#if os(macOS)
import Darwin
import DeckBarCore
import Foundation
import IOKit

actor MacTelemetryBackend: TelemetryBackend {
    /// Cached host port. `mach_host_self()` returns one send right per
    /// call that the caller owns; sampling at 2.5s intervals leaked two
    /// rights per sample if each call site kept its own. The host port
    /// is process-lifetime constant, so hold exactly one and never
    /// deallocate it (releasing it would be equally wrong).
    private let hostPort = mach_host_self()
    private var previousCPUTicks: [CPUCoreTicks]?
    private var previousNetwork: (counters: [NetworkInterfaceCounters], time: UInt64)?
    private var previousDisk: (counters: DiskIOCounters, time: UInt64)?

    private lazy var smcReader = SMCSensorReader()
    private lazy var hidTemperatureReader = HIDTemperatureReader()
    private lazy var memoryTotal = Self.sysctlUInt64("hw.memsize") ?? ProcessInfo.processInfo.physicalMemory
    private lazy var pageSize = Self.sysctlUInt64("hw.pagesize") ?? UInt64(getpagesize())
    private var cpuClusters: [CPUCoreCluster] = []
    private var diskCapacity: (important: UInt64, immediate: UInt64?, expiresAt: ContinuousClock.Instant)?

    func invalidateRateBaselines(for demand: TelemetryDemand) {
        if demand.contains(.cpu) { previousCPUTicks = nil }
        if demand.contains(.network) { previousNetwork = nil }
        if demand.contains(.disk) { previousDisk = nil }
    }

    func captureSnapshot(using profile: TelemetryRateProfile) async throws -> SystemSnapshot {
        var demand: TelemetryDemand = [.cpu, .memory, .disk, .network]
        if profile.includesExpensiveSensors { demand.insert(.sensors) }
        if profile.includesTemperature { demand.insert(.temperature) }
        return try await captureSnapshot(using: profile, demand: demand)
    }

    func captureSnapshot(using profile: TelemetryRateProfile, demand: TelemetryDemand) async throws -> SystemSnapshot {
        try Task.checkCancellation()
        let now = Date()
        let cpuTicks = demand.contains(.cpu) ? readCPUTicks() : []
        let cpuLoad = previousCPUTicks.flatMap {
            CPUUsageCalculator.calculate(previous: $0, current: cpuTicks, wrapping32BitCounters: true)
        }
        previousCPUTicks = cpuTicks.isEmpty ? nil : cpuTicks

        let memory = demand.contains(.memory) ? readMemoryInfo() : nil
        let diskRates = demand.contains(.disk) ? readDiskRates() : .zero
        if !demand.contains(.disk) { previousDisk = nil }
        let networkRates = demand.contains(.network) ? readNetworkRates() : .zero
        if !demand.contains(.network) { previousNetwork = nil }

        let cpuTemperature =
            demand.contains(.temperature)
            ? hidTemperatureReader.cpuTemperatureCelsius() ?? smcReader.temperatureCelsius()
            : nil
        let fanRPMs = demand.contains(.sensors) ? smcReader.fanRPMs() : []
        let systemPower =
            demand.contains(.sensors)
            ? (smcReader.systemPowerWatts()
                ?? SmartBatteryTelemetryParser.systemLoadWatts(
                    from: MacIORegistry.properties(matchingServiceClass: "AppleSmartBattery").first
                ))
            : nil

        if demand.contains(.disk) {
            let monotonic = ContinuousClock.now
            if diskCapacity.map({ monotonic >= $0.expiresAt }) ?? true {
                let capacity = Self.readDiskCapacity()
                diskCapacity = (capacity.important, capacity.immediate, monotonic.advanced(by: .seconds(15)))
            }
        }
        let diskFreeBytes = demand.contains(.disk) ? diskCapacity?.important ?? 0 : 0

        return SystemSnapshot(
            timestamp: now,
            cpuTotal: cpuLoad?.total ?? 0,
            cpuPerformanceCores: cpuLoad?.performanceCores,
            cpuEfficiencyCores: cpuLoad?.efficiencyCores,
            memoryUsedBytes: min(memory?.breakdown?.usedBytes ?? 0, memory?.total ?? 0),
            memoryTotalBytes: memory?.total ?? 0,
            memoryPressure: memory?.pressure ?? .unknown,
            diskFreeBytes: diskFreeBytes,
            diskReadBytesPerSec: diskRates.readBytesPerSec,
            diskWriteBytesPerSec: diskRates.writeBytesPerSec,
            cpuTempCelsius: cpuTemperature,
            fanRpm: fanRPMs,
            systemPowerWatts: systemPower,
            netDownBytesPerSec: networkRates.downBytesPerSec,
            netUpBytesPerSec: networkRates.upBytesPerSec,
            memoryBreakdown: memory?.breakdown,
            diskImmediatelyAvailableBytes: demand.contains(.disk) ? diskCapacity?.immediate : nil
        )
    }

    private func readDiskRates() -> DiskIORates {
        let counters = Self.readDiskIOCounters()
        let now = DispatchTime.now().uptimeNanoseconds
        let previous = previousDisk
        previousDisk = counters.map { ($0, now) }
        guard let previous, let counters, now > previous.time else { return .zero }
        return DiskRateCalculator.rates(
            previous: previous.counters, current: counters, elapsedNanoseconds: now - previous.time
        ) ?? .zero
    }

    private func readNetworkRates() -> NetworkRates {
        let counters = Self.readNetworkCounters()
        let now = DispatchTime.now().uptimeNanoseconds
        let previous = previousNetwork
        previousNetwork = counters.isEmpty ? nil : (counters, now)
        guard let previous, now > previous.time else { return .zero }
        return NetworkRateCalculator.rates(
            previous: previous.counters, current: counters, elapsedNanoseconds: now - previous.time
        ) ?? .zero
    }

    private func readCPUTicks() -> [CPUCoreTicks] {
        var cpuInfo: processor_info_array_t?
        var cpuInfoCount: mach_msg_type_number_t = 0
        var cpuCount: natural_t = 0
        let result = host_processor_info(
            hostPort,
            PROCESSOR_CPU_LOAD_INFO,
            &cpuCount,
            &cpuInfo,
            &cpuInfoCount
        )
        guard result == KERN_SUCCESS, let cpuInfo else { return [] }
        defer {
            let byteCount = vm_size_t(cpuInfoCount) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: cpuInfo), byteCount)
        }

        if cpuClusters.count != Int(cpuCount) {
            cpuClusters = Self.coreClusters(totalCoreCount: Int(cpuCount))
        }
        var ticks: [CPUCoreTicks] = []
        for index in 0..<Int(cpuCount) {
            let base = index * Int(CPU_STATE_MAX)
            guard base + Int(CPU_STATE_NICE) < Int(cpuInfoCount) else { break }
            ticks.append(
                CPUCoreTicks(
                    coreID: index,
                    cluster: cpuClusters[index],
                    user: UInt64(UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_USER)])),
                    system: UInt64(UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_SYSTEM)])),
                    idle: UInt64(UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_IDLE)])),
                    nice: UInt64(UInt32(bitPattern: cpuInfo[base + Int(CPU_STATE_NICE)]))
                ))
        }
        return ticks
    }

    private static func coreClusters(totalCoreCount: Int) -> [CPUCoreCluster] {
        guard totalCoreCount > 0,
            let levelCount = sysctlInt32("hw.nperflevels"), levelCount > 1
        else {
            return Array(repeating: .unknown, count: totalCoreCount)
        }

        var counts: [Int] = []
        for level in 0..<Int(levelCount) {
            guard let count = sysctlInt32("hw.perflevel\(level).physicalcpu") else { break }
            counts.append(Int(count))
        }
        guard counts.count == Int(levelCount), counts.reduce(0, +) == totalCoreCount else {
            return Array(repeating: .unknown, count: totalCoreCount)
        }

        var clusters = Array(repeating: CPUCoreCluster.unknown, count: totalCoreCount)
        let performanceCount = counts[0]
        if performanceCount > 0 {
            for index in max(0, totalCoreCount - performanceCount)..<totalCoreCount {
                clusters[index] = .performance
            }
        }
        if let efficiencyCount = counts.last, efficiencyCount > 0 {
            for index in 0..<min(efficiencyCount, totalCoreCount) where clusters[index] != .performance {
                clusters[index] = .efficiency
            }
        }
        return clusters
    }

    private func readMemoryInfo() -> (total: UInt64, pressure: MemoryPressureLevel, breakdown: MemoryBreakdown?) {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) { statsPointer in
            statsPointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(hostPort, HOST_VM_INFO64, $0, &count)
            }
        }
        let totalBytes = memoryTotal
        guard result == KERN_SUCCESS else {
            return (totalBytes, Self.memoryPressureLevel(), nil)
        }

        let breakdown = MemoryBreakdown(
            internalPages: stats.internal_page_count, purgeablePages: stats.purgeable_count,
            wiredPages: stats.wire_count, compressedPages: stats.compressor_page_count,
            externalPages: stats.external_page_count, pageSize: pageSize
        )
        return (totalBytes, Self.memoryPressureLevel(), breakdown)
    }

    private static func memoryPressureLevel() -> MemoryPressureLevel {
        guard let level = sysctlInt32("kern.memorystatus_vm_pressure_level") else { return .unknown }
        switch level {
        case 1: return .normal
        case 2: return .warning
        case 4: return .critical
        default: return .unknown
        }
    }

    private static func readDiskCapacity() -> (important: UInt64, immediate: UInt64?) {
        let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [
            .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey
        ])
        let immediate = values?.volumeAvailableCapacity.flatMap(UInt64.init(exactly:))
        let important = values?.volumeAvailableCapacityForImportantUsage.flatMap(UInt64.init(exactly:))
        return (important ?? immediate ?? 0, immediate)
    }

    private static func readDiskIOCounters() -> DiskIOCounters? {
        var readBytes: UInt64 = 0
        var writtenBytes: UInt64 = 0
        var foundService = false
        for dictionary in MacIORegistry.properties(matchingServiceClass: "IOBlockStorageDriver") {
            guard let statistics = dictionary["Statistics"] as? [String: Any] else { continue }
            foundService = true
            readBytes += uint64Value(statistics["Bytes (Read)"] ?? statistics["Bytes read from block device"])
            writtenBytes += uint64Value(statistics["Bytes (Write)"] ?? statistics["Bytes written to block device"])
        }
        return foundService ? DiskIOCounters(bytesRead: readBytes, bytesWritten: writtenBytes) : nil
    }

    private static func readNetworkCounters() -> [NetworkInterfaceCounters] {
        var mib = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        let mibLength = u_int(mib.count)
        guard sysctl(&mib, mibLength, nil, &length, nil, 0) == 0, length > 0 else { return [] }
        var buffer = [UInt8](repeating: 0, count: length)
        let result = buffer.withUnsafeMutableBytes { sysctl(&mib, mibLength, $0.baseAddress, &length, nil, 0) }
        guard result == 0, length <= buffer.count else { return [] }

        return buffer.withUnsafeBytes { bytes in
            var result: [NetworkInterfaceCounters] = []
            var cursor = 0
            let headerSize = MemoryLayout<if_msghdr2>.size
            let addressNameOffset = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data)!
            while length - cursor >= 4 {
                let size = Int(bytes.loadUnaligned(fromByteOffset: cursor, as: UInt16.self))
                guard size >= 4, size <= length - cursor else { break }
                let offset = cursor
                cursor += size
                guard bytes[offset + 2] == UInt8(RTM_VERSION), bytes[offset + 3] == UInt8(RTM_IFINFO2),
                    size >= headerSize + addressNameOffset
                else { continue }
                let header = bytes.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                let nameStart = offset + headerSize + addressNameOffset
                let nameLength = Int(bytes[offset + headerSize + 5])
                guard nameLength > 0, nameStart + nameLength <= cursor else { continue }
                let name = String(decoding: bytes[nameStart..<(nameStart + nameLength)], as: UTF8.self)
                // A bridge, tunnel or Apple side interface can report the same traffic as its en uplink.
                guard name.hasPrefix("en"), name.dropFirst(2).allSatisfy(\.isNumber) else { continue }
                let flags = UInt32(bitPattern: header.ifm_flags)
                result.append(
                    NetworkInterfaceCounters(
                        name: name,
                        isLoopback: (flags & UInt32(IFF_LOOPBACK)) != 0,
                        isActive: (flags & UInt32(IFF_UP)) != 0 && (flags & UInt32(IFF_RUNNING)) != 0,
                        bytesReceived: header.ifm_data.ifi_ibytes,
                        bytesSent: header.ifm_data.ifi_obytes
                    ))
            }
            return result
        }
    }

    private static func uint64Value(_ value: Any?) -> UInt64 {
        if let value = value as? UInt64 { return value }
        if let value = value as? NSNumber { return value.uint64Value }
        if let value = value as? Int, value >= 0 { return UInt64(value) }
        return 0
    }

    private static func sysctlInt32(_ name: String) -> Int32? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }

    private static func sysctlUInt64(_ name: String) -> UInt64? {
        var value: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }
}
#endif
