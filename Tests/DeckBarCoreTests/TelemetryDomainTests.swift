import XCTest
@testable import DeckBarCore

final class TelemetryDomainTests: XCTestCase {
    func testCPUUsageSeparatesTotalPerformanceAndEfficiencyClusters() {
        let previous = [
            CPUCoreTicks(coreID: 0, cluster: .efficiency, user: 10, system: 5, idle: 85, nice: 0),
            CPUCoreTicks(coreID: 1, cluster: .efficiency, user: 10, system: 10, idle: 80, nice: 0),
            CPUCoreTicks(coreID: 2, cluster: .performance, user: 30, system: 20, idle: 50, nice: 0),
            CPUCoreTicks(coreID: 3, cluster: .performance, user: 15, system: 10, idle: 75, nice: 0)
        ]
        let current = [
            CPUCoreTicks(coreID: 0, cluster: .efficiency, user: 20, system: 10, idle: 170, nice: 0),
            CPUCoreTicks(coreID: 1, cluster: .efficiency, user: 30, system: 30, idle: 140, nice: 0),
            CPUCoreTicks(coreID: 2, cluster: .performance, user: 90, system: 60, idle: 50, nice: 0),
            CPUCoreTicks(coreID: 3, cluster: .performance, user: 30, system: 20, idle: 150, nice: 0)
        ]

        let result = CPUUsageCalculator.calculate(previous: previous, current: current)
        XCTAssertNotNil(result)
        XCTAssertEqual(result?.total ?? 0, 0.45, accuracy: 0.0001)
        XCTAssertEqual(result?.efficiencyCores ?? 0, 0.275, accuracy: 0.0001)
        XCTAssertEqual(result?.performanceCores ?? 0, 0.625, accuracy: 0.0001)
        XCTAssertEqual(result?.perCore[2] ?? 0, 1.0, accuracy: 0.0001)
    }

    func testCPUUsageReturnsNilWhenCountersResetOrDoNotAdvance() {
        let previous = [CPUCoreTicks(coreID: 0, cluster: .unknown, user: 20, system: 20, idle: 60, nice: 0)]
        let reset = [CPUCoreTicks(coreID: 0, cluster: .unknown, user: 1, system: 1, idle: 1, nice: 0)]
        XCTAssertNil(CPUUsageCalculator.calculate(previous: previous, current: reset))
        XCTAssertNil(CPUUsageCalculator.calculate(previous: previous, current: previous))
    }

    func testNetworkRatesExcludeLoopbackAndInactiveInterfaces() {
        let previous = [
            NetworkInterfaceCounters(name: "en0", isLoopback: false, isActive: true, bytesReceived: 1000, bytesSent: 2000),
            NetworkInterfaceCounters(name: "lo0", isLoopback: true, isActive: true, bytesReceived: 10_000, bytesSent: 10_000),
            NetworkInterfaceCounters(name: "en1", isLoopback: false, isActive: false, bytesReceived: 500, bytesSent: 500)
        ]
        let current = [
            NetworkInterfaceCounters(name: "en0", isLoopback: false, isActive: true, bytesReceived: 3000, bytesSent: 5000),
            NetworkInterfaceCounters(name: "lo0", isLoopback: true, isActive: true, bytesReceived: 30_000, bytesSent: 30_000),
            NetworkInterfaceCounters(name: "en1", isLoopback: false, isActive: false, bytesReceived: 2500, bytesSent: 2500)
        ]
        XCTAssertEqual(
            NetworkRateCalculator.rates(previous: previous, current: current, elapsedSeconds: 2),
            NetworkRates(downBytesPerSec: 1000, upBytesPerSec: 1500)
        )
    }

    func testNetworkRatesIgnoreCounterResetAndRejectNonPositiveElapsedTime() {
        let previous = [NetworkInterfaceCounters(name: "en0", isLoopback: false, isActive: true, bytesReceived: 5000, bytesSent: 5000)]
        let current = [NetworkInterfaceCounters(name: "en0", isLoopback: false, isActive: true, bytesReceived: 100, bytesSent: 100)]
        XCTAssertEqual(NetworkRateCalculator.rates(previous: previous, current: current, elapsedSeconds: 1), .zero)
        XCTAssertNil(NetworkRateCalculator.rates(previous: previous, current: current, elapsedSeconds: 0))
    }

    func testNetworkSmoothingUsesExponentialMovingAverage() {
        let result = NetworkRateCalculator.smoothed(
            previous: NetworkRates(downBytesPerSec: 1000, upBytesPerSec: 2000),
            new: NetworkRates(downBytesPerSec: 2000, upBytesPerSec: 1000),
            alpha: 0.5
        )
        XCTAssertEqual(result, NetworkRates(downBytesPerSec: 1500, upBytesPerSec: 1500))
    }

    func testDiskRatesUseCounterDeltaPerSecond() {
        XCTAssertEqual(
            DiskRateCalculator.rates(
                previous: DiskIOCounters(bytesRead: 1000, bytesWritten: 2000),
                current: DiskIOCounters(bytesRead: 5000, bytesWritten: 3000),
                elapsedSeconds: 2
            ),
            DiskIORates(readBytesPerSec: 2000, writeBytesPerSec: 500)
        )
    }

    func testDiskRatesRejectCounterReset() {
        XCTAssertNil(DiskRateCalculator.rates(
            previous: DiskIOCounters(bytesRead: 1000, bytesWritten: 2000),
            current: DiskIOCounters(bytesRead: 999, bytesWritten: 2000),
            elapsedSeconds: 1
        ))
    }

    func testTelemetryFormattingIsDeterministic() {
        XCTAssertEqual(TelemetryFormatting.byteCount(999), "999 B")
        XCTAssertEqual(TelemetryFormatting.byteCount(1_500), "1.5 KB")
        XCTAssertEqual(TelemetryFormatting.byteCount(250_000_000), "250 MB")
        XCTAssertEqual(TelemetryFormatting.bytesPerSecond(1_500), "1.5 KB/s")
        XCTAssertEqual(TelemetryFormatting.diskFree(2_000_000), "2.0 MB free")
        XCTAssertEqual(TelemetryFormatting.temperature(55.4), "55°C")
        XCTAssertEqual(TelemetryFormatting.temperature(nil), "--")
        XCTAssertEqual(TelemetryFormatting.power(9.24), "9.2 W")
        XCTAssertEqual(TelemetryFormatting.percent(0.624), "62%")
    }

    func testAdaptiveProfilePrefersPopoverThenMenuBarThenIdle() {
        XCTAssertEqual(
            TelemetryRatePolicy.profile(for: TelemetryPresentationContext(isPopoverOpen: true, showsMenuBarSummary: true)),
            .popoverOpen
        )
        XCTAssertEqual(
            TelemetryRatePolicy.profile(for: TelemetryPresentationContext(isPopoverOpen: false, showsMenuBarSummary: true)),
            .menuBarVisible
        )
        XCTAssertEqual(
            TelemetryRatePolicy.profile(for: TelemetryPresentationContext(isPopoverOpen: false, showsMenuBarSummary: false)),
            .backgroundIdle
        )
    }

    func testAdaptiveProfileIntervalsIncreaseAsVisibilityDecreases() {
        XCTAssertLessThan(TelemetryRateProfile.popoverOpen.interval, TelemetryRateProfile.menuBarVisible.interval)
        XCTAssertLessThan(TelemetryRateProfile.menuBarVisible.interval, TelemetryRateProfile.backgroundIdle.interval)
        XCTAssertFalse(TelemetryRateProfile.backgroundIdle.includesExpensiveSensors)
    }
}
