import DeckBarCore
import Foundation
#if os(macOS)
import Observation
#endif
import XCTest

final class PerformanceRatchetTests: XCTestCase, @unchecked Sendable {
    func testHotPaths() throws {
        let metrics = Set(MenuBarMetric.allCases)
        let previous = (0..<16).map { CPUCoreTicks(coreID: $0, cluster: .performance, user: 100, system: 100, idle: 200, nice: 0) }
        let current = (0..<16).map { CPUCoreTicks(coreID: $0, cluster: .performance, user: 110, system: 100, idle: 210, nice: 0) }
        let usb = Data(#"{"SPUSBDataType":[{"_items":[{"_name":"Disk","location_id":"0x00100000","device_speed":"Up to 10 Gb/s"}]}]}"#.utf8)
        #if DEBUG
        let loopLimit: Duration = .milliseconds(250)
        let usbLimit: Duration = .milliseconds(400)
        #else
        let loopLimit: Duration = .milliseconds(100)
        let usbLimit: Duration = .milliseconds(200)
        #endif
        try measurePath("menu", count: 3000, limit: loopLimit, expected: "CPU 50% ↓1.5K MEM 40% 52° AI 80%".utf8.count * 3000) { _ in
            MenuBarSummaryFormatter.text(input: .init(cpuFraction: 0.5, networkDownBytesPerSecond: 1500, memoryFraction: 0.4, temperatureCelsius: 52, quotaRemainingPercent: 80), enabledMetrics: metrics).utf8.count
        }
        try measurePath("cpu", count: 3000, limit: loopLimit, expected: 16 * 3000) { _ in
            CPUUsageCalculator.calculate(previous: previous, current: current)?.perCore.count ?? 0
        }
        try measurePath("format", count: 3000, limit: loopLimit, expected: 8 * 3000) { _ in
            TelemetryFormatting.bytesPerSecond(1500).utf8.count
        }
        try measurePath("usb", count: 400, limit: usbLimit, expected: 400) { _ in
            try UsbCSystemProfilerParser.parse(data: usb).usbDevices.count
        }
    }

    @MainActor
    func testBrightnessRespondsWhileUSBAndQuotaAreCollecting() async throws {
        let display = sampleDisplay()
        let backend = MockDisplayBackend(displays: [display])
        let usbStarted = AsyncStream<Void>.makeStream()
        let quotaStarted = AsyncStream<Void>.makeStream()
        let usbRelease = AsyncStream<Void>.makeStream()
        let quotaRelease = AsyncStream<Void>.makeStream()
        let usb = SlowUSB(started: usbStarted.continuation, release: usbRelease.stream)
        let quota = SlowQuota(started: quotaStarted.continuation, release: quotaRelease.stream)
        let coordinator = DeckBarCoordinator(
            displayBackend: backend,
            telemetryBackend: MockTelemetryBackend(snapshot: telemetrySample()),
            powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
            usbCInspector: UsbCInspectorService(backend: usb),
            agentQuotaHub: AgentQuotaHub(providers: [quota]),
            initialState: DeckBarState(displays: [display])
        )
        async let ports = coordinator.refreshUsbCPorts()
        async let quotas = coordinator.refreshAgentQuota()
        var usbIterator = usbStarted.stream.makeAsyncIterator()
        var quotaIterator = quotaStarted.stream.makeAsyncIterator()
        _ = await usbIterator.next()
        _ = await quotaIterator.next()

        let start = ContinuousClock.now
        try await coordinator.setBrightness(.one, for: display.id)
        let elapsed = start.duration(to: .now)
        let writes = await backend.brightnessWrites
        XCTAssertEqual(writes.map { $0.1 }, [.one])
        let parts = elapsed.components
        print("PERF interaction \(Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15) \(writes.count)")
        usbRelease.continuation.finish()
        quotaRelease.continuation.finish()
        let (_, results) = await (ports, quotas)
        XCTAssertEqual(results.map(\.id), ["fixture"])
    }

    #if !DECKBAR_BASELINE
    @MainActor
    func testRapidBrightnessDragCoalescesAndWritesFinalValue() async {
        let writer = LatestValueWriter<DisplayID, NormalizedLevel>()
        let display = sampleDisplay()
        var writes: [NormalizedLevel] = []

        let writeStarted = AsyncStream<Void>.makeStream()
        let dragCompleted = AsyncStream<Void>.makeStream()
        let write: @MainActor (DisplayID, NormalizedLevel) async -> Bool = { _, value in
            if writes.isEmpty {
                writeStarted.continuation.yield(())
                writeStarted.continuation.finish()
                var completion = dragCompleted.stream.makeAsyncIterator()
                _ = await completion.next()
            }
            try? await Task.sleep(for: .milliseconds(20))
            writes.append(value)
            return true
        }
        writer.submit(NormalizedLevel(0.02), for: display.id, write: write)
        var started = writeStarted.stream.makeAsyncIterator()
        _ = await started.next()
        for index in 2...50 {
            writer.submit(NormalizedLevel(Double(index) / 50), for: display.id, write: write)
        }
        dragCompleted.continuation.yield(())
        dragCompleted.continuation.finish()

        await writer.waitUntilIdle()
        XCTAssertLessThanOrEqual(writes.count, 5)
        XCTAssertEqual(writes.last, .one)
        XCTAssertTrue(zip(writes, writes.dropFirst()).allSatisfy { $0.0.value < $0.1.value })
        print("RATCHET brightness writes \(writes.count)/50")
    }

    @MainActor
    func testTelemetryLeavesDisplayAlone() async {
        let displays = DisplayPresentationList()
        let display = sampleDisplay()
        displays.apply([display])
        let originalCard = displays.cards[0]
        var displayChanges = 0
        #if os(macOS)
        let observedDisplayChanges = ObservationCount()
        withObservationTracking {
            _ = displays.cards[0].item
        } onChange: { observedDisplayChanges.record() }
        #endif

        for _ in 0..<20 {
            displays.apply([display])
            if originalCard !== displays.cards[0] || originalCard.item != display { displayChanges += 1 }
        }
        XCTAssertEqual(displayChanges, 0)
        #if os(macOS)
        XCTAssertEqual(observedDisplayChanges.value, 0)
        #endif
        print("RATCHET stable display \(displayChanges)/20")
    }

    #endif

    private func sampleDisplay() -> DisplayItem {
        DisplayItem(id: DisplayID(1), name: "Display", isBuiltIn: true, isOnline: true,
                    controlMode: .appleNative, brightness: .zero, volume: nil, isMuted: false)
    }

    private func telemetrySample(offset: Int = 0) -> SystemSnapshot {
        SystemSnapshot(timestamp: Date(timeIntervalSince1970: Double(offset)), cpuTotal: 0.42,
                       cpuPerformanceCores: nil, cpuEfficiencyCores: nil, memoryUsedBytes: 4,
                       memoryTotalBytes: 8, memoryPressure: .normal, diskFreeBytes: 0,
                       diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0, cpuTempCelsius: nil,
                       fanRpm: [], systemPowerWatts: nil, netDownBytesPerSec: 0, netUpBytesPerSec: 0)
    }

    private func measurePath(_ name: String, count: Int, limit: Duration, expected: Int, work: (Int) throws -> Int) throws {
        _ = try work(0)
        let start = ContinuousClock.now
        var checksum = 0
        for index in 0..<count { checksum += try work(index) }
        let elapsed = start.duration(to: .now)
        XCTAssertEqual(checksum, expected, name)
        XCTAssertLessThan(elapsed, limit, name)
        let parts = elapsed.components
        print("PERF \(name) \(Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15) \(checksum)")
    }
}


private struct SlowUSB: UsbCBackend {
    let started: AsyncStream<Void>.Continuation
    let release: AsyncStream<Void>
    let hardwareEvents = AsyncStream<UsbCHardwareEvent> { $0.finish() }

    func collectSnapshot() async throws -> UsbCInspectionInput {
        started.yield(())
        started.finish()
        var iterator = release.makeAsyncIterator()
        _ = await iterator.next()
        return UsbCInspectionInput()
    }
}

private struct SlowQuota: AgentQuotaProvider {
    let started: AsyncStream<Void>.Continuation
    let release: AsyncStream<Void>
    let providerID = "fixture"
    let displayName = "Fixture"
    func isInstalledLocally() -> Bool { true }

    func fetchQuota() async -> AgentQuotaSnapshot {
        started.yield(())
        started.finish()
        var iterator = release.makeAsyncIterator()
        _ = await iterator.next()
        return AgentQuotaSnapshot(id: providerID, displayName: displayName, status: .ok,
                                  remainingPercent: 80, usageSummary: "80%", resetsAt: nil, updatedAt: Date())
    }
}

#if os(macOS)
private final class ObservationCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func record() { lock.withLock { count += 1 } }
}
#endif
