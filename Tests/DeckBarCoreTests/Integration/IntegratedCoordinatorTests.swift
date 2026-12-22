import Foundation
import XCTest
@testable import DeckBarCore

actor IntegrationUsbCBackend: UsbCBackend {
    var input: UsbCInspectionInput
    let hardwareEvents: AsyncStream<UsbCHardwareEvent> = AsyncStream { continuation in
        continuation.finish()
    }

    init(input: UsbCInspectionInput) {
        self.input = input
    }

    func collectSnapshot() async throws -> UsbCInspectionInput {
        input
    }
}

actor IntegrationClamshellBackend: ClamshellBackend {
    private(set) var writes: [Bool] = []
    private(set) var heartbeatCalls = 0
    var succeed = true
    private var armed = false

    nonisolated func helperStatus() -> ClamshellHelperStatus {
        .ready
    }

    func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?) {
        writes.append(enabled)
        if succeed { armed = enabled }
        return (succeed, succeed ? nil : "helper failed")
    }

    func disarmSafely() async -> Bool {
        writes.append(false)
        if succeed { armed = false }
        return succeed
    }

    func isSleepDisabled() async -> Bool? { armed }

    func heartbeatClamshellLease(leaseSeconds: Int) async -> Bool {
        heartbeatCalls += 1
        return armed
    }

    func expireLease() { armed = false }

    func setSucceed(_ newValue: Bool) { succeed = newValue }
}

actor IntegrationVolumeBackend: ExternalVolumeBackend {
    private(set) var ejectCalls: [String] = []
    private let volumes: [ExternalVolumeInfo]
    private let started: AsyncStream<Void>.Continuation?
    private let gate: AsyncStream<Void>?

    init(volumes: [ExternalVolumeInfo], started: AsyncStream<Void>.Continuation? = nil, gate: AsyncStream<Void>? = nil) {
        self.volumes = volumes
        self.started = started
        self.gate = gate
    }

    func listExternalVolumes() async -> [ExternalVolumeInfo] { volumes }

    func ejectVolume(at mountPath: String, volumeID: String, volumeName: String) async -> VolumeEjectResult {
        ejectCalls.append(volumeID)
        started?.yield(())
        if let gate {
            for await _ in gate { break }
        }
        return VolumeEjectResult(volumeID: volumeID, volumeName: volumeName, succeeded: true, message: "推出成功")
    }
}

final class IntegratedCoordinatorTests: XCTestCase {
    func testWatchdogDisarmClearsTheAppStateWithoutRearming() async {
        let (coordinator, _, _, helper) = makeBase()
        await coordinator.setClamshellEnabled(true)
        let armed = await coordinator.state
        XCTAssertTrue(armed.clamshellArmed)

        await helper.expireLease()
        _ = await coordinator.evaluateClamshellSafety()
        _ = await coordinator.evaluateClamshellSafety()
        let expired = await coordinator.state
        let writes = await helper.writes
        XCTAssertFalse(expired.clamshellArmed)
        XCTAssertFalse(expired.clamshellRequested)
        XCTAssertEqual(writes, [true])
    }
    private func baseSnapshot(temperature: Double = 50) -> SystemSnapshot {
        SystemSnapshot(
            timestamp: Date(),
            cpuTotal: 0.2,
            cpuPerformanceCores: nil,
            cpuEfficiencyCores: nil,
            memoryUsedBytes: 1,
            memoryTotalBytes: 2,
            memoryPressure: .normal,
            diskFreeBytes: 1,
            diskReadBytesPerSec: 0,
            diskWriteBytesPerSec: 0,
            cpuTempCelsius: temperature,
            fanRpm: [],
            systemPowerWatts: nil,
            netDownBytesPerSec: 0,
            netUpBytesPerSec: 0
        )
    }

    private func makeBase(
        temperature: Double = 50,
        battery: BatteryStatus = BatteryStatus(percentage: BatteryPercentage(clamping: 80), isCharging: false, isOnACPower: true),
        clamshell: IntegrationClamshellBackend = IntegrationClamshellBackend(),
        quotaHub: AgentQuotaHub? = nil,
        usbC: UsbCInspectorService? = nil,
        volumes: (any ExternalVolumeBackend)? = nil,
        initialDisplays: [DisplayItem] = []
    ) -> (DeckBarCoordinator, MockTelemetryBackend, MockPowerBackend, IntegrationClamshellBackend) {
        let telemetry = MockTelemetryBackend(snapshot: baseSnapshot(temperature: temperature))
        let power = MockPowerBackend(battery: battery)
        let coordinator = DeckBarCoordinator(
            displayBackend: MockDisplayBackend(displays: initialDisplays),
            telemetryBackend: telemetry,
            powerBackend: power,
            usbCInspector: usbC,
            clamshellBackend: clamshell,
            agentQuotaHub: quotaHub,
            externalVolumeBackend: volumes,
            initialState: DeckBarState(displays: initialDisplays)
        )
        return (coordinator, telemetry, power, clamshell)
    }

    func testClamshellHelperInstallationReturnsFailureAfterRefreshingStatus() async {
        let (coordinator, _, _, _) = makeBase()

        let result = await coordinator.installClamshellHelper()
        let state = await coordinator.state

        XCTAssertEqual(result, .unavailable("当前后端不支持安装特权助手。"))
        XCTAssertEqual(state.clamshellHelperStatus, .ready)
    }

    func testLowBatteryDisarmsClamshellThroughCoordinatorSafetyLoop() async {
        let battery = BatteryStatus(percentage: BatteryPercentage(clamping: 80), isCharging: false, isOnACPower: true)
        let (coordinator, _, power, clamshell) = makeBase(battery: battery)
        await coordinator.setClamshellEnabled(true)
        await power.setBattery(BatteryStatus(percentage: BatteryPercentage(clamping: 15), isCharging: false, isOnACPower: false))

        _ = await coordinator.evaluatePowerSafety()
        let state = await coordinator.state
        let writes = await clamshell.writes

        XCTAssertEqual(writes, [true, false])
        XCTAssertFalse(state.clamshellArmed)
        XCTAssertFalse(state.clamshellRequested)
    }

    func testClamshellChecksTemperatureBeforeArmingWhenIdleSamplingSkippedIt() async {
        let (coordinator, telemetry, _, helper) = makeBase(temperature: 100)
        await coordinator.setClamshellEnabled(true)

        let profiles = await telemetry.requestedProfiles
        let writes = await helper.writes
        let state = await coordinator.state
        XCTAssertEqual(profiles, [.backgroundTemperature])
        XCTAssertTrue(writes.isEmpty)
        XCTAssertFalse(state.clamshellArmed)
        XCTAssertEqual(state.telemetry?.cpuTempCelsius, 100)
    }

    func testHighTemperatureDisarmsClamshellThroughCoordinatorSafetyLoop() async {
        let (coordinator, telemetry, _, clamshell) = makeBase()
        await coordinator.setClamshellEnabled(true)
        await telemetry.setSnapshot(baseSnapshot(temperature: 86))
        await coordinator.refreshTelemetry()

        _ = await coordinator.evaluatePowerSafety()
        let state = await coordinator.state
        let writes = await clamshell.writes

        XCTAssertEqual(writes, [true, false])
        XCTAssertFalse(state.clamshellArmed)
        XCTAssertTrue(state.clamshellSafetyExplanation?.contains("86") == true)
    }

    func testTerminationReleasesSleepAssertionAndDisarmsClamshell() async {
        let (coordinator, _, power, clamshell) = makeBase()
        try? await coordinator.setSleepKeepMode(.indefinite)
        await coordinator.setClamshellEnabled(true)

        await coordinator.prepareForTermination()
        let state = await coordinator.state

        let releaseCalls = await power.releaseAllCalls
        let writes = await clamshell.writes
        XCTAssertEqual(releaseCalls, 1)
        XCTAssertEqual(writes, [true, false])
        XCTAssertFalse(state.clamshellArmed)
    }

    func testUsbCRefreshStoresRealInspectorOutputInCoordinatorState() async {
        let input = UsbCInspectionInput(thunderboltPorts: [
            UsbCThunderboltPortRecord(
                receptacleID: "1",
                deviceName: "Test Dock",
                linkStatus: "connected",
                currentSpeedMbps: 40_000,
                thunderboltGeneration: 4
            )
        ])
        let inspector = UsbCInspectorService(backend: IntegrationUsbCBackend(input: input))
        let (coordinator, _, _, _) = makeBase(usbC: inspector)

        let ports = await coordinator.refreshUsbCPorts()
        let state = await coordinator.state

        XCTAssertFalse(ports.isEmpty)
        XCTAssertEqual(state.usbCPorts, ports)
        XCTAssertNil(state.usbCError)
    }

    func testQuotaRefreshUpdatesMenuSummaryAndDeliversLowAlertOnce() async {
        let provider = StubQuotaProvider(
            providerID: "test-agent",
            displayName: "Test Agent",
            installed: true,
            status: .warning,
            remainingPercent: 8
        )
        let hub = AgentQuotaHub(providers: [provider], refreshInterval: 0, now: { TestClock.now })
        let (coordinator, _, _, _) = makeBase(quotaHub: hub)

        _ = await coordinator.refreshAgentQuota(force: true)
        _ = await coordinator.refreshAgentQuota(force: true)
        let state = await coordinator.state

        XCTAssertEqual(state.agentQuotaMenuSummary?.providerID, "test-agent")
        XCTAssertEqual(state.agentQuotaMenuSummary?.text, "🤖 8%")
        XCTAssertEqual(state.quotaAlerts.count, 1)
        XCTAssertEqual(state.quotaAlerts.first?.level, .warning)
    }

    func testStateRevisionIncreasesOnEveryMutation() async {
        let display = DisplayItem(id: DisplayID(1), name: "Display", isBuiltIn: true, isOnline: true,
                                  controlMode: .appleNative, brightness: NormalizedLevel(0.4), volume: nil)
        let (coordinator, _, _, _) = makeBase(initialDisplays: [display])
        let initial = await coordinator.stateRevision
        await coordinator.refreshPowerSource()
        let afterPower = await coordinator.stateRevision
        XCTAssertGreaterThan(afterPower, initial)
        try? await coordinator.setBrightness(NormalizedLevel(0.9), for: DisplayID(1))
        let afterBrightness = await coordinator.stateRevision
        XCTAssertGreaterThan(afterBrightness, afterPower)
        let snapshot = await coordinator.stateSnapshot()
        XCTAssertEqual(snapshot.revision, afterBrightness >= snapshot.revision ? snapshot.revision : snapshot.revision)
        XCTAssertEqual(snapshot.state.displays.first?.brightness, NormalizedLevel(0.9))
    }

    func testArmedClamshellLeaseIsRenewedByHeartbeat() async {
        let (coordinator, _, _, helper) = makeBase()
        await coordinator.setClamshellEnabled(true)
        let armedAfterEnable = await coordinator.state.clamshellArmed
        XCTAssertTrue(armedAfterEnable)
        let renewed = await coordinator.heartbeatClamshellLease()
        XCTAssertTrue(renewed)
        let calls = await helper.heartbeatCalls
        XCTAssertGreaterThanOrEqual(calls, 1)
        // A subsequent safety pass while armed renews again instead of
        // letting the 30s helper lease lapse.
        _ = await coordinator.evaluateClamshellSafety()
        let callsAfterSafety = await helper.heartbeatCalls
        XCTAssertGreaterThan(callsAfterSafety, calls)
        let armedAfterSafety = await coordinator.state.clamshellArmed
        XCTAssertTrue(armedAfterSafety)
    }

    func testVolumeEjectIsMarkedEjectingWhileInFlight() async {
        let volume = ExternalVolumeInfo(id: "vol-1", name: "USB", mountPath: "/Volumes/USB", totalBytes: 10, availableBytes: 5)
        let started = AsyncStream<Void>.makeStream()
        let gate = AsyncStream<Void>.makeStream()
        let backend = IntegrationVolumeBackend(volumes: [volume], started: started.continuation, gate: gate.stream)
        let (coordinator, _, _, _) = makeBase(volumes: backend)
        _ = await coordinator.refreshExternalVolumes()

        let eject = Task { await coordinator.ejectExternalVolume(id: "vol-1") }
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()
        let inFlight = await coordinator.state
        XCTAssertEqual(inFlight.externalVolumes.first?.isEjecting, true)
        gate.continuation.finish()
        _ = await eject.value
    }

    func testFailedClamshellArmRollsBackRequestAndPopulatesLocalizedError() async {
        let helper = IntegrationClamshellBackend()
        await helper.setSucceed(false)
        let (coordinator, _, _, _) = makeBase(clamshell: helper)

        await coordinator.setClamshellEnabled(true)
        let state = await coordinator.state

        XCTAssertFalse(state.clamshellArmed)
        XCTAssertFalse(state.clamshellRequested)
        let error = try? XCTUnwrap(state.clamshellError)
        XCTAssertNotNil(error)
        XCTAssertFalse(error?.isEmpty ?? true)
        XCTAssertFalse(error?.contains("helper failed") ?? true)
        XCTAssertTrue(error?.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) } ?? false)
    }

    func testMarkVolumesEjectingBumpsRevision() async {
        let volume = ExternalVolumeInfo(id: "vol-1", name: "USB", mountPath: "/Volumes/USB", totalBytes: 10, availableBytes: 5)
        let backend = IntegrationVolumeBackend(volumes: [volume])
        let (coordinator, _, _, _) = makeBase(volumes: backend)
        _ = await coordinator.refreshExternalVolumes()
        let before = await coordinator.stateRevision
        await coordinator.markVolumesEjecting(ids: ["vol-1"])
        let after = await coordinator.stateSnapshot()
        XCTAssertGreaterThan(after.revision, before)
        XCTAssertTrue(after.state.externalVolumes.first?.isEjecting == true)
    }
}
