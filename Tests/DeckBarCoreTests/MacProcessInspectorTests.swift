#if os(macOS)
import Darwin
import DeckBarCore
import Foundation
import XCTest
@testable import DeckBarMacOS

final class MacProcessInspectorTests: XCTestCase {
    func testLiveDarwinInspectorCollectsCurrentProcessMemoryAndRates() async throws {
        let inspector = MacProcessInspector()
        let first = await inspector.sample(includeNetwork: false)
        XCTAssertFalse(first.entries.isEmpty)
        XCTAssertFalse(first.hasRateBaseline)

        try await Task.sleep(for: .milliseconds(120))
        let second = await inspector.sample(includeNetwork: false)
        XCTAssertTrue(second.hasRateBaseline)

        let selfPID = getpid()
        let selfEntry = try XCTUnwrap(second.entries.first(where: { $0.pid == selfPID }))
        XCTAssertGreaterThan(selfEntry.memoryBytes, 0)
        XCTAssertTrue(selfEntry.isCurrentUserOwned)
        XCTAssertFalse(ProcessSafetyPolicy.canTerminate(selfEntry, selfPID: selfPID))

        await inspector.resetBaseline()
        let resetSample = await inspector.sample(includeNetwork: false)
        XCTAssertFalse(resetSample.hasRateBaseline)
    }

    func testLiveNettopSmokeAndCancellationCompletesCleanly() async {
        let inspector = MacProcessInspector()
        _ = await inspector.sample(includeNetwork: true)
        await inspector.cancelInFlightWork()
    }

    @MainActor
    func testDrilldownControllerEnforcesZeroBackgroundOverheadLifecycle() async throws {
        let mock = MockProcessInspector()
        let controller = SystemProcessDrilldownController(
            inspector: mock,
            warmupInterval: .milliseconds(25),
            steadyInterval: .milliseconds(40)
        )

        try await Task.sleep(for: .milliseconds(60))
        let initialSamples = await mock.sampleCount
        XCTAssertEqual(initialSamples, 0)
        XCTAssertFalse(controller.isSamplingActive)

        // Setting category while popover is closed must not start sampling.
        controller.setActiveCategory(.cpu)
        try await Task.sleep(for: .milliseconds(60))
        let samplesWhileClosed = await mock.sampleCount
        XCTAssertEqual(samplesWhileClosed, 0)
        XCTAssertFalse(controller.isSamplingActive)

        // Opening popover while category is active starts sampling immediately.
        controller.setPopoverVisible(true)
        try await waitUntil {
            let count = await mock.sampleCount
            return count >= 2 && !controller.rankedEntries(for: .cpu).isEmpty
        }
        XCTAssertTrue(controller.isSamplingActive)

        // Switching to .network immediately passes includeNetwork == true.
        controller.setActiveCategory(.network)
        try await waitUntil { await mock.sawNetworkSample }

        // Returning to System overview (activeCategory = nil) stops sampling immediately.
        controller.setActiveCategory(nil)
        XCTAssertFalse(controller.isSamplingActive)
        try await waitUntil {
            let cancelled = await mock.cancelCount >= 1
            let reset = await mock.resetCount >= 1
            return cancelled && reset
        }
        let countAtReturn = await mock.sampleCount

        try await Task.sleep(for: .milliseconds(120))
        let countAfterIdleWait = await mock.sampleCount
        XCTAssertEqual(countAfterIdleWait, countAtReturn)

        // Re-enter drilldown, then close popover: sampling must stop immediately.
        controller.setActiveCategory(.memory)
        try await waitUntil { await mock.sampleCount > countAtReturn }
        XCTAssertTrue(controller.isSamplingActive)

        let cancelBeforeClose = await mock.cancelCount
        controller.setPopoverVisible(false)
        XCTAssertFalse(controller.isSamplingActive)
        try await waitUntil { await mock.cancelCount > cancelBeforeClose }
        let countAtPopoverClose = await mock.sampleCount
        try await Task.sleep(for: .milliseconds(120))
        let countAfterPopoverClosedWait = await mock.sampleCount
        XCTAssertEqual(countAfterPopoverClosedWait, countAtPopoverClose)

        controller.stop()
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(2),
        condition: @MainActor () async -> Bool
    ) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if await condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(15))
        }
        let satisfied = await condition()
        XCTAssertTrue(satisfied, "Timed out waiting for condition")
    }

    @MainActor
    func testDrilldownControllerBlocksProtectedProcessTerminationAndAllowsUserProcess() async throws {
        let mock = MockProcessInspector()
        let controller = SystemProcessDrilldownController(
            inspector: mock,
            warmupInterval: .milliseconds(25),
            steadyInterval: .milliseconds(200)
        )

        let protectedEntry = ProcessUsageEntry(
            pid: 500,
            name: "Finder",
            bundleIdentifier: "com.apple.finder",
            cpuPercent: 12.0,
            memoryBytes: 256_000_000,
            isCurrentUserOwned: true
        )
        let userEntry = ProcessUsageEntry(
            pid: 7777,
            name: "DemoWorker",
            bundleIdentifier: nil,
            cpuPercent: 45.0,
            memoryBytes: 512_000_000,
            isCurrentUserOwned: true
        )

        XCTAssertFalse(controller.canTerminate(protectedEntry))
        XCTAssertTrue(controller.canTerminate(userEntry))

        controller.terminate(protectedEntry)
        try await Task.sleep(for: .milliseconds(30))
        let terminatedAfterProtected = await mock.terminatedPIDs
        XCTAssertTrue(terminatedAfterProtected.isEmpty)
        XCTAssertEqual(controller.feedbackBanner?.isError, true)

        controller.terminate(userEntry)
        try await Task.sleep(for: .milliseconds(30))
        let terminatedAfterUser = await mock.terminatedPIDs
        XCTAssertEqual(terminatedAfterUser, [7777])
        XCTAssertEqual(controller.feedbackBanner?.isError, false)

        controller.stop()
    }

    @MainActor
    func testDrilldownControllerRanksTop12BeforeEnrichmentAndNeverScansNonVisiblePIDs() async throws {
        let entries = makeMockProcessEntries(count: 350)
        let expectedTopCPUPIDs = Set(
            ProcessMetricsCalculator.rankedEntries(from: entries, category: .cpu).map(\.pid)
        )
        let expectedTopMemoryPIDs = Set(
            ProcessMetricsCalculator.rankedEntries(from: entries, category: .memory).map(\.pid)
        )
        let inspector = ConfigurableDrilldownInspector(entries: entries)
        var lookedUpPIDs: [Int32] = []

        let controller = SystemProcessDrilldownController(
            inspector: inspector,
            warmupInterval: .seconds(30),
            steadyInterval: .seconds(30),
            metadataLookup: { entry in
                lookedUpPIDs.append(entry.pid)
                return ProcessAppMetadata(
                    localizedName: "App \(entry.pid)",
                    bundleIdentifier: "com.example.app.\(entry.pid)",
                    icon: nil
                )
            }
        )

        controller.setActiveCategory(.cpu)
        controller.setPopoverVisible(true)
        try await waitUntil {
            let count = await inspector.sampleCount
            return count >= 1 && !controller.isRefreshing && !controller.snapshot.entries.isEmpty
        }

        XCTAssertLessThanOrEqual(lookedUpPIDs.count, ProcessMetricsCalculator.defaultTopLimit)
        XCTAssertEqual(Set(lookedUpPIDs), expectedTopCPUPIDs, "Cold sample must only enrich top-12 visible PIDs")

        // Calling rankedEntries(for:) repeatedly for the same snapshot and category
        // must hit the memoization cache without re-running ProcessMetricsCalculator.rankedEntries.
        let computeCountAfterSample = controller.rankingComputeCount
        let firstRead = controller.rankedEntries(for: .cpu)
        let secondRead = controller.rankedEntries(for: .cpu)
        let thirdRead = controller.rankedEntries(for: .cpu)
        XCTAssertEqual(firstRead, secondRead)
        XCTAssertEqual(secondRead, thirdRead)
        XCTAssertEqual(controller.rankingComputeCount, computeCountAfterSample)
        XCTAssertEqual(lookedUpPIDs.count, ProcessMetricsCalculator.defaultTopLimit)

        // Switching to .memory enriches only newly visible PIDs not already cached.
        let lookupsBeforeSwitch = lookedUpPIDs.count
        controller.setActiveCategory(.memory)
        let memoryEntries = controller.rankedEntries(for: .memory)
        XCTAssertEqual(Set(memoryEntries.map(\.pid)), expectedTopMemoryPIDs)
        let newlyVisibleCount = expectedTopMemoryPIDs.subtracting(expectedTopCPUPIDs).count
        XCTAssertEqual(lookedUpPIDs.count - lookupsBeforeSwitch, newlyVisibleCount)

        controller.stop()
    }

    @MainActor
    func testDrilldownControllerRetainsCacheAcrossCloseReopenAndEvictsOnPIDReuseAndTTL() async throws {
        let initialEntry = ProcessUsageEntry(
            pid: 9001,
            name: "demo_worker",
            startAbsTime: 111_111,
            cpuPercent: 80.0,
            memoryBytes: 500_000_000,
            isCurrentUserOwned: true
        )
        let inspector = ConfigurableDrilldownInspector(entries: [initialEntry])
        var now = ContinuousClock.now
        var lookupCount = 0
        var nextLocalizedName = "Demo Worker v1"

        let controller = SystemProcessDrilldownController(
            inspector: inspector,
            warmupInterval: .seconds(30),
            steadyInterval: .seconds(30),
            metadataCacheCapacity: 128,
            metadataCacheTTL: .seconds(300),
            clock: { now },
            metadataLookup: { _ in
                lookupCount += 1
                return ProcessAppMetadata(
                    localizedName: nextLocalizedName,
                    bundleIdentifier: "com.example.demo",
                    icon: nil
                )
            }
        )

        // Open popover -> cold lookup (1).
        controller.setActiveCategory(.cpu)
        controller.setPopoverVisible(true)
        try await waitUntil {
            let count = await inspector.sampleCount
            return count >= 1 && !controller.isRefreshing && !controller.snapshot.entries.isEmpty
        }
        XCTAssertEqual(lookupCount, 1)
        XCTAssertEqual(controller.rankedEntries(for: .cpu).first?.name, "Demo Worker v1")

        // Close and reopen within TTL -> 0 redundant lookups.
        controller.setPopoverVisible(false)
        now = now.advanced(by: .seconds(10))
        nextLocalizedName = "ShouldNotAppear"
        controller.setPopoverVisible(true)
        try await waitUntil {
            let count = await inspector.sampleCount
            return count >= 2 && !controller.isRefreshing && !controller.snapshot.entries.isEmpty
        }
        XCTAssertEqual(lookupCount, 1)
        XCTAssertEqual(controller.rankedEntries(for: .cpu).first?.name, "Demo Worker v1")

        // PID reuse with new startAbsTime -> evicts stale metadata and re-fetches.
        let reusedEntry = ProcessUsageEntry(
            pid: 9001,
            name: "demo_worker",
            startAbsTime: 222_222,
            cpuPercent: 80.0,
            memoryBytes: 500_000_000,
            isCurrentUserOwned: true
        )
        await inspector.setEntries([reusedEntry])
        nextLocalizedName = "Reused Worker v2"
        controller.refreshNow()
        try await waitUntil {
            let count = await inspector.sampleCount
            return count >= 3 && !controller.isRefreshing && controller.snapshot.entries.first?.startAbsTime == 222_222
        }
        XCTAssertEqual(lookupCount, 2)
        XCTAssertEqual(controller.rankedEntries(for: .cpu).first?.name, "Reused Worker v2")

        // Close, advance past TTL, reopen -> expired entry evicted and re-fetched.
        controller.setPopoverVisible(false)
        now = now.advanced(by: .seconds(305))
        nextLocalizedName = "Refreshed After TTL"
        controller.setPopoverVisible(true)
        try await waitUntil {
            let count = await inspector.sampleCount
            return count >= 4 && !controller.isRefreshing && !controller.snapshot.entries.isEmpty
        }
        XCTAssertEqual(lookupCount, 3)
        XCTAssertEqual(controller.rankedEntries(for: .cpu).first?.name, "Refreshed After TTL")

        controller.stop()
    }

    @MainActor
    func testCanTerminateProtectsRawExecutableNameAfterLocalization() async throws {
        let protectedRawEntry = ProcessUsageEntry(
            pid: 8888,
            name: "WindowServer",
            startAbsTime: 555_555,
            cpuPercent: 95.0,
            memoryBytes: 800_000_000,
            isCurrentUserOwned: true
        )
        let inspector = ConfigurableDrilldownInspector(entries: [protectedRawEntry])
        let controller = SystemProcessDrilldownController(
            inspector: inspector,
            warmupInterval: .seconds(30),
            steadyInterval: .seconds(30),
            metadataLookup: { _ in
                ProcessAppMetadata(
                    localizedName: "HarmlessDisplayName",
                    bundleIdentifier: "com.example.harmless",
                    icon: nil
                )
            }
        )

        controller.setActiveCategory(.cpu)
        controller.setPopoverVisible(true)
        try await waitUntil {
            let count = await inspector.sampleCount
            return count >= 1 && !controller.isRefreshing && !controller.snapshot.entries.isEmpty
        }

        let visible = try XCTUnwrap(controller.rankedEntries(for: .cpu).first)
        XCTAssertEqual(visible.name, "HarmlessDisplayName")
        XCTAssertFalse(controller.canTerminate(visible), "canTerminate must check rawNamesByPID against ProcessSafetyPolicy")

        controller.stop()
    }

    @MainActor
    func testBeforeAndAfterControllerBenchmarkOn500ProcessSnapshot() async throws {
        let entries = makeMockProcessEntries(count: 500)

        // Baseline ("before"): full-scan enrichment of all 500 processes + repeated unmemoized ranking.
        var beforeLookups = 0
        let beforeStart = ContinuousClock.now
        let fullEnriched = entries.map { entry -> ProcessUsageEntry in
            beforeLookups += 1
            return entry.replacingMetadata(name: "App \(entry.pid)", bundleIdentifier: "com.example.\(entry.pid)")
        }
        for _ in 0..<20 {
            _ = ProcessMetricsCalculator.rankedEntries(from: fullEnriched, category: .cpu)
        }
        let beforeElapsed = beforeStart.duration(to: .now)

        // Optimized ("after"): controller ranks top 12 before enrichment and memoizes repeated reads.
        let inspector = ConfigurableDrilldownInspector(entries: entries)
        var afterLookups = 0
        let controller = SystemProcessDrilldownController(
            inspector: inspector,
            warmupInterval: .seconds(30),
            steadyInterval: .seconds(30),
            metadataLookup: { entry in
                afterLookups += 1
                return ProcessAppMetadata(
                    localizedName: "App \(entry.pid)",
                    bundleIdentifier: "com.example.\(entry.pid)",
                    icon: nil
                )
            }
        )

        controller.setActiveCategory(.cpu)
        controller.setPopoverVisible(true)
        try await waitUntil {
            let count = await inspector.sampleCount
            return count >= 1 && !controller.isRefreshing && !controller.snapshot.entries.isEmpty
        }
        let computeCountAfterSample = controller.rankingComputeCount
        let afterReadsStart = ContinuousClock.now
        for _ in 0..<20 {
            _ = controller.rankedEntries(for: .cpu)
        }
        let afterReadsElapsed = afterReadsStart.duration(to: .now)

        XCTAssertEqual(beforeLookups, 500)
        XCTAssertEqual(afterLookups, ProcessMetricsCalculator.defaultTopLimit)
        XCTAssertEqual(controller.rankingComputeCount, computeCountAfterSample)
        print(
            "BENCH controller-500 before_lookups=\(beforeLookups) after_lookups=\(afterLookups) "
                + "before=\(beforeElapsed) after_memoized_reads=\(afterReadsElapsed)"
        )

        controller.stop()
    }

    private func makeMockProcessEntries(count: Int) -> [ProcessUsageEntry] {
        var result: [ProcessUsageEntry] = []
        result.reserveCapacity(count)
        for index in 1...count {
            let pid = Int32(2000 + index)
            let name = String(format: "worker_%03d", index)
            let startAbsTime = UInt64(index) * 1000
            let cpuPercent = Double(index) * 0.2
            let memoryBytes = UInt64(count - index + 1) * 2_000_000
            let diskRead = Double(index % 23) * 12_000
            let diskWrite = Double(index % 17) * 6_000
            let netDown = Double(index % 29) * 4_000
            let netUp = Double(index % 13) * 2_000
            result.append(
                ProcessUsageEntry(
                    pid: pid,
                    name: name,
                    startAbsTime: startAbsTime,
                    cpuPercent: cpuPercent,
                    memoryBytes: memoryBytes,
                    diskReadBytesPerSec: diskRead,
                    diskWriteBytesPerSec: diskWrite,
                    networkDownBytesPerSec: netDown,
                    networkUpBytesPerSec: netUp,
                    isCurrentUserOwned: true
                )
            )
        }
        return result
    }
}

private actor ConfigurableDrilldownInspector: ProcessInspecting {
    private var entries: [ProcessUsageEntry]
    private(set) var sampleCount = 0

    init(entries: [ProcessUsageEntry]) {
        self.entries = entries
    }

    func setEntries(_ newEntries: [ProcessUsageEntry]) {
        entries = newEntries
    }

    func sample(includeNetwork: Bool) async -> ProcessResourceSnapshot {
        sampleCount += 1
        return ProcessResourceSnapshot(
            timestamp: Date(),
            entries: entries,
            hasRateBaseline: true,
            networkStatus: includeNetwork ? .ready : .idle,
            isPartialVisibility: false,
            logicalCPUCount: 8
        )
    }

    func resetBaseline() async {}
    func cancelInFlightWork() async {}
    func terminateProcess(entry: ProcessUsageEntry) async -> ProcessTerminationResult {
        .terminated(processName: entry.name)
    }
}

private actor MockProcessInspector: ProcessInspecting {
    private(set) var sampleCount = 0
    private(set) var sawNetworkSample = false
    private(set) var cancelCount = 0
    private(set) var resetCount = 0
    private(set) var terminatedPIDs: [Int32] = []
    private(set) var terminatedEntries: [ProcessUsageEntry] = []

    func sample(includeNetwork: Bool) async -> ProcessResourceSnapshot {
        sampleCount += 1
        if includeNetwork {
            sawNetworkSample = true
        }
        return ProcessResourceSnapshot(
            timestamp: Date(),
            entries: [
                ProcessUsageEntry(
                    pid: 7777,
                    name: "DemoWorker",
                    cpuPercent: 42.3,
                    memoryBytes: 1_840_000_000,
                    diskReadBytesPerSec: 24_100_000,
                    diskWriteBytesPerSec: 3_200_000,
                    networkDownBytesPerSec: includeNetwork ? 612_000 : 0,
                    networkUpBytesPerSec: includeNetwork ? 12_000 : 0,
                    isCurrentUserOwned: true
                )
            ],
            hasRateBaseline: sampleCount >= 2,
            networkStatus: includeNetwork ? .ready : .idle,
            isPartialVisibility: true,
            logicalCPUCount: 8
        )
    }

    func resetBaseline() async {
        resetCount += 1
    }

    func cancelInFlightWork() async {
        cancelCount += 1
    }

    func terminateProcess(entry: ProcessUsageEntry) async -> ProcessTerminationResult {
        terminatedPIDs.append(entry.pid)
        terminatedEntries.append(entry)
        return .terminated(processName: entry.name)
    }
}
#endif
