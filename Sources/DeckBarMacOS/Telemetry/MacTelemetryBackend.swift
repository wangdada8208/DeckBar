#if os(macOS)
import Darwin
import DeckBarCore
import Foundation
import IOKit

actor MacTelemetryBackend: TelemetryBackend {
    private var previousCPUTicks: [CPUCoreTicks]?
    private var previousNetworkCounters: [NetworkInterfaceCounters]?
    private var previousNetworkDate: Date?
    private var smoothedNetworkRates: NetworkRates?
    private var previousDiskCounters: DiskIOCounters?
    private var previousDiskDate: Date?

    private lazy var smcReader = SMCSensorReader()
    private lazy var hidTemperatureReader = HIDTemperatureReader()
    private lazy var memoryTotal = Self.sysctlUInt64("hw.memsize") ?? ProcessInfo.processInfo.physicalMemory
    private lazy var pageSize = Self.sysctlUInt64("hw.pagesize") ?? UInt64(getpagesize())
    private var cpuClusters: [CPUCoreCluster] = []
    private var diskCapacity: (value: UInt64, expiresAt: ContinuousClock.Instant)?

    func captureSnapshot(using profile: TelemetryRateProfile) async throws -> SystemSnapshot {
        let now = Date()

        let cpuTicks = readCPUTicks()
        let cpuLoad = previousCPUTicks.flatMap { CPUUsageCalculator.calculate(previous: $0, current: cpuTicks) }
        previousCPUTicks = cpuTicks

        let memory = readMemoryInfo()
        let nowMonotonic = ContinuousClock.now
        if diskCapacity.map({ nowMonotonic >= $0.expiresAt }) ?? true {
            diskCapacity = (Self.readDiskFreeBytes(), nowMonotonic.advanced(by: .seconds(15)))
        }
        let diskFreeBytes = diskCapacity?.value ?? 0

        let diskCounters = Self.readDiskIOCounters()
        var diskRates = DiskIORates.zero
        if let previousDiskCounters, let previousDiskDate, let diskCounters {
            diskRates = DiskRateCalculator.rates(
                previous: previousDiskCounters,
                current: diskCounters,
                elapsedSeconds: now.timeIntervalSince(previousDiskDate)
            ) ?? .zero
        }
        previousDiskCounters = diskCounters
        previousDiskDate = now

        let networkCounters = Self.readNetworkCounters()
        var networkRates = NetworkRates.zero
        if let previousNetworkCounters, let previousNetworkDate {
            networkRates = NetworkRateCalculator.rates(
                previous: previousNetworkCounters,
                current: networkCounters,
                elapsedSeconds: now.timeIntervalSince(previousNetworkDate)
            ) ?? .zero
        }
        smoothedNetworkRates = NetworkRateCalculator.smoothed(previous: smoothedNetworkRates, new: networkRates)
        previousNetworkCounters = networkCounters
        previousNetworkDate = now

        let includeSensors = profile.includesExpensiveSensors
        let cpuTemperature = profile.includesTemperature
            ? hidTemperatureReader.cpuTemperatureCelsius() ?? smcReader.temperatureCelsius()
            : nil
        let fanRPMs = includeSensors ? smcReader.fanRPMs() : []
        let systemPower = includeSensors ? smcReader.systemPowerWatts() : nil

        return SystemSnapshot(
            timestamp: now,
            cpuTotal: cpuLoad?.total ?? 0,
            cpuPerformanceCores: cpuLoad?.performanceCores,
            cpuEfficiencyCores: cpuLoad?.efficiencyCores,
            memoryUsedBytes: memory.usedBytes,
            memoryTotalBytes: memory.totalBytes,
            memoryPressure: memory.pressure,
            diskFreeBytes: diskFreeBytes,
            diskReadBytesPerSec: diskRates.readBytesPerSec,
            diskWriteBytesPerSec: diskRates.writeBytesPerSec,
            cpuTempCelsius: cpuTemperature,
            fanRpm: fanRPMs,
            systemPowerWatts: systemPower,
            netDownBytesPerSec: smoothedNetworkRates?.downBytesPerSec ?? networkRates.downBytesPerSec,
            netUpBytesPerSec: smoothedNetworkRates?.upBytesPerSec ?? networkRates.upBytesPerSec
        )
    }

    private func readCPUTicks() -> [CPUCoreTicks] {
        var cpuInfo: processor_info_array_t?
        var cpuInfoCount: mach_msg_type_number_t = 0
        var cpuCount: natural_t = 0
        let result = host_processor_info(
            mach_host_self(),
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
            ticks.append(CPUCoreTicks(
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
              let levelCount = sysctlInt32("hw.nperflevels"), levelCount > 1 else {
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

    private func readMemoryInfo() -> (usedBytes: UInt64, totalBytes: UInt64, pressure: MemoryPressureLevel) {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) { statsPointer in
            statsPointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        let totalBytes = memoryTotal
        guard result == KERN_SUCCESS else {
            return (0, totalBytes, Self.memoryPressureLevel())
        }

        let used = (UInt64(stats.active_count) + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)) * pageSize
        return (min(used, totalBytes), totalBytes, Self.memoryPressureLevel())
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

    private static func readDiskFreeBytes() -> UInt64 {
        let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let capacity = values?.volumeAvailableCapacityForImportantUsage else { return 0 }
        return capacity > 0 ? UInt64(capacity) : 0
    }

    private static func readDiskIOCounters() -> DiskIOCounters? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        var readBytes: UInt64 = 0
        var writtenBytes: UInt64 = 0
        var foundService = false
        var service = IOIteratorNext(iterator)
        while service != IO_OBJECT_NULL {
            var properties: Unmanaged<CFMutableDictionary>?
            if IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
               let dictionary = properties?.takeRetainedValue() as? [String: Any],
               let statistics = dictionary["Statistics"] as? [String: Any] {
                foundService = true
                readBytes += uint64Value(statistics["Bytes (Read)"] ?? statistics["Bytes read from block device"])
                writtenBytes += uint64Value(statistics["Bytes (Write)"] ?? statistics["Bytes written to block device"])
            }
            IOObjectRelease(service)
            service = IOIteratorNext(iterator)
        }
        return foundService ? DiskIOCounters(bytesRead: readBytes, bytesWritten: writtenBytes) : nil
    }

    private static func readNetworkCounters() -> [NetworkInterfaceCounters] {
        var firstInterface: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&firstInterface) == 0, let firstInterface else { return [] }
        defer { freeifaddrs(firstInterface) }

        var seenNames = Set<String>()
        var result: [NetworkInterfaceCounters] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = firstInterface
        while let interface = cursor {
            defer { cursor = interface.pointee.ifa_next }
            guard let address = interface.pointee.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_LINK),
                  let rawData = interface.pointee.ifa_data else { continue }
            let name = String(cString: interface.pointee.ifa_name)
            guard seenNames.insert(name).inserted else { continue }

            let flags = UInt32(interface.pointee.ifa_flags)
            let data = rawData.load(as: if_data.self)
            result.append(NetworkInterfaceCounters(
                name: name,
                isLoopback: (flags & UInt32(IFF_LOOPBACK)) != 0,
                isActive: (flags & UInt32(IFF_UP)) != 0 && (flags & UInt32(IFF_RUNNING)) != 0,
                bytesReceived: UInt64(data.ifi_ibytes),
                bytesSent: UInt64(data.ifi_obytes)
            ))
        }
        return result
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
