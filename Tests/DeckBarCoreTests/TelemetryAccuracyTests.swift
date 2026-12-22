import XCTest

@testable import DeckBarCore

final class TelemetryAccuracyTests: XCTestCase {
    func testCPUCounterWrapPreservesAllFourStates() throws {
        let before = CPUCoreTicks(
            coreID: 0, cluster: .efficiency, user: UInt64(UInt32.max),
            system: 8, idle: UInt64(UInt32.max) - 1, nice: 100)
        let after = CPUCoreTicks(coreID: 0, cluster: .efficiency, user: 2, system: 11, idle: 7, nice: 104)
        let load = try XCTUnwrap(
            CPUUsageCalculator.calculate(
                previous: [before], current: [after], wrapping32BitCounters: true
            ))
        XCTAssertEqual(load.total, 10.0 / 19, accuracy: 1e-15)
        XCTAssertEqual(load.efficiencyCores, load.total)
    }

    func testNetworkRateCrossesFourGiBAndCombinesFractionalInterfaceRates() {
        let before = UInt64(1) << 32
        let snapshots = ["en0", "en1"].map { interface in
            NetworkInterfaceCounters(
                name: interface, isLoopback: false, isActive: true,
                bytesReceived: before - 1, bytesSent: 10)
        }
        let after = snapshots.map {
            NetworkInterfaceCounters(
                name: $0.name, isLoopback: false, isActive: true,
                bytesReceived: before, bytesSent: 11)
        }
        XCTAssertEqual(
            NetworkRateCalculator.rates(
                previous: snapshots, current: after + after, elapsedNanoseconds: 1_500_000_000
            ), NetworkRates(downBytesPerSec: 1, upBytesPerSec: 1))
    }

    func testDiskMeasuredIntervalAndHighDynamicRange() {
        let before = DiskIOCounters(bytesRead: 0, bytesWritten: 10)
        let after = DiskIOCounters(bytesRead: .max, bytesWritten: 1_500_000_010)
        XCTAssertEqual(
            DiskRateCalculator.rates(previous: before, current: after, elapsedNanoseconds: 1_500_000_000),
            DiskIORates(readBytesPerSec: 12_297_829_382_473_034_410, writeBytesPerSec: 1_000_000_000))
        XCTAssertEqual(
            DiskRateCalculator.rates(previous: before, current: after, elapsedNanoseconds: 1)?.readBytesPerSec,
            UInt64.max)
    }

    func testMemoryUsesSixteenKiBPagesAndNonoverlappingCategories() {
        let memory = MemoryBreakdown(
            internalPages: 100, purgeablePages: 21, wiredPages: 11,
            compressedPages: 27, externalPages: 5, pageSize: 16_384)
        XCTAssertEqual(memory.appBytes, 79 * 16_384)
        XCTAssertEqual(memory.cachedFileBytes, 26 * 16_384)
        XCTAssertEqual(memory.usedBytes, 117 * 16_384)
    }

    func testBatteryDischargeRetainsTheCurrentSignAndPrecision() {
        XCTAssertEqual(BatteryTelemetry.watts(signedMilliamps: -1_249, millivolts: 12_113), -15.129137, accuracy: 1e-12)
        XCTAssertEqual(BatteryTelemetry.healthFraction(maximum: 4_407, design: 5_000), 0.8814)
        XCTAssertNil(BatteryTelemetry.healthFraction(maximum: 4_407, design: 0))
    }

    func testQuotaAndIconOnlySummariesDoNotRequestSystemTelemetry() {
        XCTAssertTrue(TelemetryDemand.menuBar([.quota]).isEmpty)
        XCTAssertEqual(TelemetryDemand.menuBar([.temperature, .cpu, .quota]), [.temperature, .cpu])
    }
}
