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
            steadyInterval: .milliseconds(50)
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
        try await Task.sleep(for: .milliseconds(90))
        let samplesWhileActive = await mock.sampleCount
        XCTAssertGreaterThanOrEqual(samplesWhileActive, 2)
        XCTAssertTrue(controller.isSamplingActive)
        XCTAssertFalse(controller.rankedEntries(for: .cpu).isEmpty)

        // Switching to .network immediately passes includeNetwork == true.
        controller.setActiveCategory(.network)
        try await Task.sleep(for: .milliseconds(80))
        let sawNetworkSample = await mock.sawNetworkSample
        XCTAssertTrue(sawNetworkSample)

        // Returning to System overview (activeCategory = nil) stops sampling immediately.
        controller.setActiveCategory(nil)
        XCTAssertFalse(controller.isSamplingActive)
        try await Task.sleep(for: .milliseconds(80))
        let countAtReturn = await mock.sampleCount
        let cancelCountAfterReturn = await mock.cancelCount
        let resetCountAfterReturn = await mock.resetCount
        XCTAssertGreaterThanOrEqual(cancelCountAfterReturn, 1)
        XCTAssertGreaterThanOrEqual(resetCountAfterReturn, 1)

        try await Task.sleep(for: .milliseconds(80))
        let countAfterIdleWait = await mock.sampleCount
        XCTAssertEqual(countAfterIdleWait, countAtReturn)

        // Re-enter drilldown, then close popover: sampling must stop immediately.
        controller.setActiveCategory(.memory)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertTrue(controller.isSamplingActive)

        controller.setPopoverVisible(false)
        XCTAssertFalse(controller.isSamplingActive)
        try await Task.sleep(for: .milliseconds(80))
        let countAtPopoverClose = await mock.sampleCount
        try await Task.sleep(for: .milliseconds(80))
        let countAfterPopoverClosedWait = await mock.sampleCount
        XCTAssertEqual(countAfterPopoverClosedWait, countAtPopoverClose)

        controller.stop()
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
}

private actor MockProcessInspector: ProcessInspecting {
    private(set) var sampleCount = 0
    private(set) var sawNetworkSample = false
    private(set) var cancelCount = 0
    private(set) var resetCount = 0
    private(set) var terminatedPIDs: [Int32] = []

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

    func terminateProcess(pid: Int32, name: String) async -> ProcessTerminationResult {
        terminatedPIDs.append(pid)
        return .terminated(processName: name)
    }
}
#endif
