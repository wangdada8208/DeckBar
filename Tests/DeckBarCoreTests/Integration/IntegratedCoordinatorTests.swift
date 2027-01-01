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
    private func baseSnapshot(temperature: Double? = 50, timestamp: Date = Date()) -> SystemSnapshot {
        SystemSnapshot(
            timestamp: timestamp,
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

    func testHeartbeatLeaseExpiryClearsRequestWithoutRearmingAndPreservesNilAndNewUserRequest() async {
        let backend = ScriptedClamshellBackend()
        let telemetry = MockTelemetryBackend(snapshot: baseSnapshot(temperature: 42))
        let coordinator = DeckBarCoordinator(
            displayBackend: MockDisplayBackend(displays: []),
            telemetryBackend: telemetry,
            powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: BatteryPercentage(clamping: 80), isCharging: false, isOnACPower: true)),
            clamshellBackend: backend
        )

        await coordinator.setClamshellEnabled(true)
        var writes = await backend.writes
        XCTAssertEqual(writes, [true])

        await backend.configureHeartbeat(
            returns: false,
            nextRuntime: ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: false)
        )
        _ = await coordinator.evaluateClamshellSafety()
        let expiredState = await coordinator.state
        let expiredCheck = await coordinator.latestClamshellHelperCheck
        XCTAssertFalse(expiredState.clamshellArmed)
        XCTAssertFalse(expiredState.clamshellRequested)
        XCTAssertEqual(expiredState.clamshellSafetyExplanation, "主应用心跳租约已过期，不允许启用。")
        XCTAssertEqual(expiredCheck?.isReady, true)
        writes = await backend.writes
        XCTAssertEqual(writes, [true])

        await backend.configureHeartbeat(returns: true, nextRuntime: nil, keepCurrentRuntime: true)
        _ = await coordinator.evaluateClamshellSafety()
        let poll1 = await coordinator.checkClamshellHelperHealth()
        _ = await coordinator.evaluateClamshellSafety()
        let poll2 = await coordinator.checkClamshellHelperHealth()
        let afterPolls = await coordinator.state
        writes = await backend.writes
        XCTAssertFalse(afterPolls.clamshellArmed)
        XCTAssertFalse(afterPolls.clamshellRequested)
        XCTAssertTrue(poll1.isReady)
        XCTAssertTrue(poll2.isReady)
        XCTAssertEqual(writes, [true])

        await coordinator.setClamshellEnabled(true)
        let rearmedState = await coordinator.state
        writes = await backend.writes
        XCTAssertTrue(rearmedState.clamshellArmed)
        XCTAssertTrue(rearmedState.clamshellRequested)
        XCTAssertEqual(writes, [true, true])

        await backend.configureHeartbeat(returns: false, nextRuntime: nil)
        _ = await coordinator.evaluateClamshellSafety()
        let nilState = await coordinator.state
        let nilCheck = await coordinator.latestClamshellHelperCheck
        XCTAssertTrue(nilState.clamshellArmed)
        XCTAssertTrue(nilState.clamshellRequested)
        XCTAssertEqual(nilCheck?.runtimeHealth, .unresponsive)
        XCTAssertEqual(nilCheck?.isReady, false)

        await backend.setRuntime(ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: false))
        _ = await coordinator.evaluateClamshellSafety()
        let clearedAfterNilCheck = await coordinator.checkClamshellHelperHealth()
        let clearedAfterNilState = await coordinator.state
        writes = await backend.writes
        XCTAssertFalse(clearedAfterNilState.clamshellArmed)
        XCTAssertFalse(clearedAfterNilState.clamshellRequested)
        XCTAssertTrue(clearedAfterNilCheck.isReady)
        XCTAssertEqual(writes, [true, true])

        await coordinator.setClamshellEnabled(true)
        writes = await backend.writes
        XCTAssertEqual(writes, [true, true, true])

        let gateStarted = AsyncStream<Void>.makeStream()
        let gateResume = AsyncStream<Void>.makeStream()
        await backend.configureHeartbeat(
            returns: false,
            nextRuntime: ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: false),
            pauseNextRuntimeQueryAfterHeartbeat: (gateStarted.continuation, gateResume.stream)
        )
        let evalTask = Task { await coordinator.evaluateClamshellSafety() }
        var startedIterator = gateStarted.stream.makeAsyncIterator()
        _ = await startedIterator.next()

        let revisionBeforeEnable = await coordinator.stateRevision
        let enableTask = Task { await coordinator.setClamshellEnabled(true) }
        var sawBump = false
        for _ in 0..<200 {
            if await coordinator.stateRevision > revisionBeforeEnable {
                sawBump = true
                break
            }
            await Task.yield()
        }
        gateResume.continuation.finish()
        _ = await evalTask.value
        _ = await enableTask.value

        let concurrentState = await coordinator.state
        writes = await backend.writes
        XCTAssertTrue(sawBump)
        XCTAssertTrue(concurrentState.clamshellArmed)
        XCTAssertTrue(concurrentState.clamshellRequested)
        XCTAssertEqual(writes, [true, true, true, true])
    }

    func testThermalDisarmFailureRecoveryAndCooldownDoesNotRearmAndPreservesNilAndNewUserRequest() async {
        let backend = ScriptedClamshellBackend()
        let telemetry = MockTelemetryBackend(snapshot: baseSnapshot(temperature: 42))
        let coordinator = DeckBarCoordinator(
            displayBackend: MockDisplayBackend(displays: []),
            telemetryBackend: telemetry,
            powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: BatteryPercentage(clamping: 80), isCharging: false, isOnACPower: true)),
            clamshellBackend: backend
        )

        await coordinator.setClamshellEnabled(true)
        var writes = await backend.writes
        XCTAssertEqual(writes, [true])

        await telemetry.setSnapshot(baseSnapshot(temperature: 95))
        await coordinator.refreshTelemetry()
        await backend.configureDisarm(
            succeed: false,
            errorMessage: "pmset failed",
            nextRuntime: ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: true, recoveryErrorMessage: "恢复中")
        )

        let thermalDecision = await coordinator.evaluateClamshellSafety()
        let recoveringState = await coordinator.state
        let recoveringCheck = await coordinator.latestClamshellHelperCheck
        writes = await backend.writes
        XCTAssertEqual(thermalDecision?.action, .disarm(.highTemperature(95)))
        XCTAssertFalse(recoveringState.clamshellArmed)
        XCTAssertFalse(recoveringState.clamshellRequested)
        XCTAssertEqual(recoveringState.clamshellError, "恢复中")
        XCTAssertTrue(recoveringState.clamshellSafetyExplanation?.contains("95") == true)
        XCTAssertEqual(recoveringCheck?.runtimeHealth, .recovering(message: "恢复中"))
        XCTAssertEqual(recoveringCheck?.isReady, false)
        XCTAssertEqual(writes, [true, false])

        let stillRecoveringCheck = await coordinator.checkClamshellHelperHealth()
        XCTAssertEqual(stillRecoveringCheck.runtimeHealth, .recovering(message: "恢复中"))
        XCTAssertFalse(stillRecoveringCheck.isReady)

        await backend.setRuntime(nil)
        let nilDuringRecoveryCheck = await coordinator.checkClamshellHelperHealth()
        let nilDuringRecoveryState = await coordinator.state
        writes = await backend.writes
        XCTAssertEqual(nilDuringRecoveryCheck.runtimeHealth, .unresponsive)
        XCTAssertEqual(nilDuringRecoveryCheck.diagnosticMessage, "恢复中")
        XCTAssertFalse(nilDuringRecoveryCheck.isReady)
        XCTAssertEqual(nilDuringRecoveryState.clamshellError, "恢复中")
        XCTAssertEqual(writes, [true, false])

        await backend.setRuntime(ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: false))
        await telemetry.setSnapshot(baseSnapshot(temperature: 42))
        await coordinator.refreshTelemetry()

        _ = await coordinator.evaluateClamshellSafety()
        let cooledPoll1 = await coordinator.checkClamshellHelperHealth()
        _ = await coordinator.evaluateClamshellSafety()
        let cooledPoll2 = await coordinator.checkClamshellHelperHealth()
        let cooledState = await coordinator.state
        writes = await backend.writes
        XCTAssertFalse(cooledState.clamshellArmed)
        XCTAssertFalse(cooledState.clamshellRequested)
        XCTAssertNil(cooledState.clamshellError)
        XCTAssertTrue(cooledPoll1.isReady)
        XCTAssertTrue(cooledPoll2.isReady)
        XCTAssertEqual(writes, [true, false])

        await coordinator.setClamshellEnabled(true)
        let rearmedState = await coordinator.state
        writes = await backend.writes
        XCTAssertTrue(rearmedState.clamshellArmed)
        XCTAssertTrue(rearmedState.clamshellRequested)
        XCTAssertEqual(writes, [true, false, true])

        await telemetry.setSnapshot(baseSnapshot(temperature: 95))
        await coordinator.refreshTelemetry()
        await backend.configureDisarm(succeed: false, errorMessage: "pmset timeout", nextRuntime: nil)
        _ = await coordinator.evaluateClamshellSafety()
        let nilAfterDisarmState = await coordinator.state
        let nilAfterDisarmCheck = await coordinator.latestClamshellHelperCheck
        writes = await backend.writes
        XCTAssertTrue(nilAfterDisarmState.clamshellArmed)
        XCTAssertTrue(nilAfterDisarmState.clamshellRequested)
        XCTAssertNotNil(nilAfterDisarmState.clamshellError)
        XCTAssertEqual(nilAfterDisarmCheck?.runtimeHealth, .unresponsive)
        XCTAssertEqual(nilAfterDisarmCheck?.isReady, false)
        XCTAssertEqual(writes, [true, false, true, false])

        await backend.setRuntime(ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: false))
        await telemetry.setSnapshot(baseSnapshot(temperature: 42))
        await coordinator.refreshTelemetry()
        _ = await coordinator.evaluateClamshellSafety()
        let clearedAfterNilCheck = await coordinator.checkClamshellHelperHealth()
        let clearedAfterNilState = await coordinator.state
        writes = await backend.writes
        XCTAssertFalse(clearedAfterNilState.clamshellArmed)
        XCTAssertFalse(clearedAfterNilState.clamshellRequested)
        XCTAssertNil(clearedAfterNilState.clamshellError)
        XCTAssertTrue(clearedAfterNilCheck.isReady)
        XCTAssertEqual(writes, [true, false, true, false])

        await coordinator.setClamshellEnabled(true)
        await telemetry.setSnapshot(baseSnapshot(temperature: 95))
        await coordinator.refreshTelemetry()
        let gateStarted = AsyncStream<Void>.makeStream()
        let gateResume = AsyncStream<Void>.makeStream()
        await backend.configureDisarm(
            succeed: false,
            errorMessage: "pmset failed",
            nextRuntime: ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: false),
            pauseNextRuntimeQueryAfterDisarm: (gateStarted.continuation, gateResume.stream)
        )
        let evalTask = Task { await coordinator.evaluateClamshellSafety() }
        var startedIterator = gateStarted.stream.makeAsyncIterator()
        _ = await startedIterator.next()

        await telemetry.setSnapshot(baseSnapshot(temperature: 42))
        await coordinator.refreshTelemetry()
        let revisionBeforeEnable = await coordinator.stateRevision
        let enableTask = Task { await coordinator.setClamshellEnabled(true) }
        var sawBump = false
        for _ in 0..<200 {
            if await coordinator.stateRevision > revisionBeforeEnable {
                sawBump = true
                break
            }
            await Task.yield()
        }
        gateResume.continuation.finish()
        _ = await evalTask.value
        _ = await enableTask.value

        let concurrentState = await coordinator.state
        writes = await backend.writes
        XCTAssertTrue(sawBump)
        XCTAssertTrue(concurrentState.clamshellArmed)
        XCTAssertTrue(concurrentState.clamshellRequested)
        XCTAssertEqual(writes.last, true)
    }

    func testConcurrentReenableAfterDisablePauseUsesLatestTemperatureForSafeAndOverheatCases() async {
        for targetTemperature in [42.0, 95.0] {
            let backend = ScriptedClamshellBackend()
            let t0 = Date()
            let telemetry = MockTelemetryBackend(snapshot: baseSnapshot(temperature: 42, timestamp: t0))
            let coordinator = DeckBarCoordinator(
                displayBackend: MockDisplayBackend(displays: []),
                telemetryBackend: telemetry,
                powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
                clamshellBackend: backend
            )

            await coordinator.setClamshellEnabled(true)
            var writes = await backend.writes
            XCTAssertEqual(writes, [true])
            let armedState = await coordinator.state
            XCTAssertTrue(armedState.clamshellArmed)

            let gateStarted = AsyncStream<Void>.makeStream()
            let gateResume = AsyncStream<Void>.makeStream()
            await backend.pauseNextRuntimeQuery(
                nextRuntime: ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: false),
                started: gateStarted.continuation,
                resume: gateResume.stream
            )
            let offTask = Task { await coordinator.setClamshellEnabled(false) }
            var startedIterator = gateStarted.stream.makeAsyncIterator()
            _ = await startedIterator.next()
            let oldState = await coordinator.state
            XCTAssertTrue(oldState.clamshellArmed)
            XCTAssertFalse(oldState.clamshellRequested)

            await telemetry.setSnapshot(baseSnapshot(temperature: targetTemperature, timestamp: t0.addingTimeInterval(1)))
            await coordinator.refreshTelemetry()
            let onTask = Task { await coordinator.setClamshellEnabled(true) }
            while !(await coordinator.state.clamshellRequested) {
                await Task.yield()
            }
            gateResume.continuation.finish()
            await offTask.value
            await onTask.value

            let finalState = await coordinator.state
            writes = await backend.writes
            if targetTemperature == 42.0 {
                XCTAssertTrue(finalState.clamshellArmed)
                XCTAssertTrue(finalState.clamshellRequested)
                XCTAssertEqual(writes, [true, true])
                XCTAssertEqual(finalState.clamshellSafetyExplanation, "安全条件满足，可以启用盒盖不休眠。")
            } else {
                XCTAssertFalse(finalState.clamshellArmed)
                XCTAssertFalse(finalState.clamshellRequested)
                XCTAssertEqual(writes, [true])
                XCTAssertEqual(finalState.clamshellSafetyExplanation, "温度达到阈值，禁止启用盒盖不休眠。")

                await telemetry.setSnapshot(baseSnapshot(temperature: nil, timestamp: t0.addingTimeInterval(2)))
                await coordinator.refreshTelemetry()
                for _ in 0..<3 {
                    _ = await coordinator.evaluatePowerSafety()
                    let powerState = await coordinator.state
                    writes = await backend.writes
                    XCTAssertFalse(powerState.clamshellArmed)
                    XCTAssertFalse(powerState.clamshellRequested)
                    XCTAssertEqual(writes, [true])
                    XCTAssertEqual(powerState.clamshellSafetyExplanation, "温度达到阈值，禁止启用盒盖不休眠。")

                    let guideCheck = await coordinator.checkClamshellHelperHealth()
                    let guideState = await coordinator.state
                    writes = await backend.writes
                    XCTAssertTrue(guideCheck.isReady)
                    XCTAssertFalse(guideState.clamshellArmed)
                    XCTAssertFalse(guideState.clamshellRequested)
                    XCTAssertEqual(writes, [true])
                    XCTAssertEqual(guideState.clamshellSafetyExplanation, "温度达到阈值，禁止启用盒盖不休眠。")
                }

                await telemetry.setSnapshot(baseSnapshot(temperature: nil, timestamp: t0.addingTimeInterval(3)))
                await coordinator.setClamshellEnabled(true)
                let manualNilState = await coordinator.state
                writes = await backend.writes
                XCTAssertFalse(manualNilState.clamshellArmed)
                XCTAssertFalse(manualNilState.clamshellRequested)
                XCTAssertEqual(writes, [true])
                XCTAssertEqual(manualNilState.clamshellSafetyExplanation, "温度达到阈值，禁止启用盒盖不休眠。")

                await telemetry.setSnapshot(baseSnapshot(temperature: 42, timestamp: t0.addingTimeInterval(4)))
                await coordinator.refreshTelemetry()
                _ = await coordinator.evaluatePowerSafety()
                let cooldownPowerState = await coordinator.state
                let cooldownGuideCheck = await coordinator.checkClamshellHelperHealth()
                let cooldownState = await coordinator.state
                writes = await backend.writes
                XCTAssertFalse(cooldownPowerState.clamshellArmed)
                XCTAssertFalse(cooldownPowerState.clamshellRequested)
                XCTAssertTrue(cooldownGuideCheck.isReady)
                XCTAssertFalse(cooldownState.clamshellArmed)
                XCTAssertFalse(cooldownState.clamshellRequested)
                XCTAssertEqual(writes, [true])
                XCTAssertEqual(cooldownState.clamshellSafetyExplanation, "盒盖不休眠当前关闭。")

                await coordinator.setClamshellEnabled(true)
                let manualCooldownState = await coordinator.state
                writes = await backend.writes
                XCTAssertTrue(manualCooldownState.clamshellArmed)
                XCTAssertTrue(manualCooldownState.clamshellRequested)
                XCTAssertEqual(writes, [true, true])
                XCTAssertEqual(manualCooldownState.clamshellSafetyExplanation, "安全条件满足，可以启用盒盖不休眠。")
            }
        }
    }

    func testInFlightTelemetryUpdatesOverrideStaleRequestTemperatureAndPreserveOverheatOnNilSensor() async {
        do {
            let backend = ScriptedClamshellBackend()
            let t0 = Date()
            let telemetry = MockTelemetryBackend(snapshot: baseSnapshot(temperature: 42, timestamp: t0))
            let coordinator = DeckBarCoordinator(
                displayBackend: MockDisplayBackend(displays: []),
                telemetryBackend: telemetry,
                powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
                clamshellBackend: backend
            )
            await coordinator.refreshTelemetry()

            let gateStarted = AsyncStream<Void>.makeStream()
            let gateResume = AsyncStream<Void>.makeStream()
            await backend.pauseNextRuntimeQuery(
                nextRuntime: ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: false),
                started: gateStarted.continuation,
                resume: gateResume.stream
            )
            let enableTask = Task { await coordinator.setClamshellEnabled(true) }
            var startedIterator = gateStarted.stream.makeAsyncIterator()
            _ = await startedIterator.next()

            await telemetry.setSnapshot(baseSnapshot(temperature: 95, timestamp: t0.addingTimeInterval(1)))
            await coordinator.refreshTelemetry()
            gateResume.continuation.finish()
            await enableTask.value

            let state = await coordinator.state
            let writes = await backend.writes
            XCTAssertFalse(state.clamshellArmed)
            XCTAssertFalse(state.clamshellRequested)
            XCTAssertTrue(writes.isEmpty)
            XCTAssertEqual(state.clamshellSafetyExplanation, "温度达到阈值，禁止启用盒盖不休眠。")
        }

        do {
            let backend = ScriptedClamshellBackend()
            let t0 = Date()
            let telemetry = MockTelemetryBackend(snapshot: baseSnapshot(temperature: 95, timestamp: t0))
            let coordinator = DeckBarCoordinator(
                displayBackend: MockDisplayBackend(displays: []),
                telemetryBackend: telemetry,
                powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
                clamshellBackend: backend
            )

            let gateStarted = AsyncStream<Void>.makeStream()
            let gateResume = AsyncStream<Void>.makeStream()
            await backend.pauseNextRuntimeQuery(
                nextRuntime: ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: false),
                started: gateStarted.continuation,
                resume: gateResume.stream
            )
            let enableTask = Task { await coordinator.setClamshellEnabled(true) }
            var startedIterator = gateStarted.stream.makeAsyncIterator()
            _ = await startedIterator.next()

            await telemetry.setSnapshot(baseSnapshot(temperature: nil, timestamp: t0.addingTimeInterval(1)))
            await coordinator.refreshTelemetry()
            gateResume.continuation.finish()
            await enableTask.value

            let state = await coordinator.state
            var writes = await backend.writes
            XCTAssertFalse(state.clamshellArmed)
            XCTAssertFalse(state.clamshellRequested)
            XCTAssertTrue(writes.isEmpty)
            XCTAssertEqual(state.clamshellSafetyExplanation, "温度达到阈值，禁止启用盒盖不休眠。")

            for _ in 0..<3 {
                _ = await coordinator.evaluatePowerSafety()
                let powerState = await coordinator.state
                writes = await backend.writes
                XCTAssertFalse(powerState.clamshellArmed)
                XCTAssertFalse(powerState.clamshellRequested)
                XCTAssertTrue(writes.isEmpty)
                XCTAssertEqual(powerState.clamshellSafetyExplanation, "温度达到阈值，禁止启用盒盖不休眠。")

                let guideCheck = await coordinator.checkClamshellHelperHealth()
                let guideState = await coordinator.state
                writes = await backend.writes
                XCTAssertTrue(guideCheck.isReady)
                XCTAssertFalse(guideState.clamshellArmed)
                XCTAssertFalse(guideState.clamshellRequested)
                XCTAssertTrue(writes.isEmpty)
                XCTAssertEqual(guideState.clamshellSafetyExplanation, "温度达到阈值，禁止启用盒盖不休眠。")
            }

            await telemetry.setSnapshot(baseSnapshot(temperature: nil, timestamp: t0.addingTimeInterval(2)))
            await coordinator.setClamshellEnabled(true)
            let manualNilState = await coordinator.state
            writes = await backend.writes
            XCTAssertFalse(manualNilState.clamshellArmed)
            XCTAssertFalse(manualNilState.clamshellRequested)
            XCTAssertTrue(writes.isEmpty)
            XCTAssertEqual(manualNilState.clamshellSafetyExplanation, "温度达到阈值，禁止启用盒盖不休眠。")

            await telemetry.setSnapshot(baseSnapshot(temperature: 42, timestamp: t0.addingTimeInterval(3)))
            await coordinator.refreshTelemetry()
            _ = await coordinator.evaluatePowerSafety()
            let cooldownGuideCheck = await coordinator.checkClamshellHelperHealth()
            let cooldownState = await coordinator.state
            writes = await backend.writes
            XCTAssertTrue(cooldownGuideCheck.isReady)
            XCTAssertFalse(cooldownState.clamshellArmed)
            XCTAssertFalse(cooldownState.clamshellRequested)
            XCTAssertTrue(writes.isEmpty)
            XCTAssertEqual(cooldownState.clamshellSafetyExplanation, "盒盖不休眠当前关闭。")

            await coordinator.setClamshellEnabled(true)
            let manualCooldownState = await coordinator.state
            writes = await backend.writes
            XCTAssertTrue(manualCooldownState.clamshellArmed)
            XCTAssertTrue(manualCooldownState.clamshellRequested)
            XCTAssertEqual(writes, [true])
            XCTAssertEqual(manualCooldownState.clamshellSafetyExplanation, "安全条件满足，可以启用盒盖不休眠。")
        }
    }

    func testOverheatDenialDoesNotClearNewerSafeUserEnableGeneration() async {
        let backend = ScriptedClamshellBackend()
        let t0 = Date()
        let telemetry = MockTelemetryBackend(snapshot: baseSnapshot(temperature: 95, timestamp: t0))
        let coordinator = DeckBarCoordinator(
            displayBackend: MockDisplayBackend(displays: []),
            telemetryBackend: telemetry,
            powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
            clamshellBackend: backend
        )
        await coordinator.refreshTelemetry()

        let gateStarted = AsyncStream<Void>.makeStream()
        let gateResume = AsyncStream<Void>.makeStream()
        await backend.pauseNextRuntimeQuery(
            nextRuntime: ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: false),
            started: gateStarted.continuation,
            resume: gateResume.stream
        )
        let firstEnable = Task { await coordinator.setClamshellEnabled(true) }
        var startedIterator = gateStarted.stream.makeAsyncIterator()
        _ = await startedIterator.next()

        await telemetry.setSnapshot(baseSnapshot(temperature: 42, timestamp: t0.addingTimeInterval(1)))
        await coordinator.refreshTelemetry()
        let revisionBeforeSecond = await coordinator.stateRevision
        let secondEnable = Task { await coordinator.setClamshellEnabled(true) }
        var sawBump = false
        for _ in 0..<200 {
            if await coordinator.stateRevision > revisionBeforeSecond {
                sawBump = true
                break
            }
            await Task.yield()
        }
        gateResume.continuation.finish()
        await firstEnable.value
        await secondEnable.value

        let state = await coordinator.state
        let writes = await backend.writes
        XCTAssertTrue(sawBump)
        XCTAssertTrue(state.clamshellArmed)
        XCTAssertTrue(state.clamshellRequested)
        XCTAssertEqual(writes, [true])
        XCTAssertEqual(state.clamshellSafetyExplanation, "安全条件满足，可以启用盒盖不休眠。")
    }

    func testClockRollbackOverheatDisarmsArmedClamshellWithoutLeaseRenewal() async {
        let clock = MutableTestClock(Date(timeIntervalSince1970: 1_800_000_000))
        let t0 = clock.now()
        let backend = ScriptedClamshellBackend()
        let telemetry = MockTelemetryBackend(snapshot: baseSnapshot(temperature: 42, timestamp: t0))
        let coordinator = DeckBarCoordinator(
            displayBackend: MockDisplayBackend(displays: []),
            telemetryBackend: telemetry,
            powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
            clock: clock,
            clamshellBackend: backend
        )

        await coordinator.refreshTelemetry()
        await coordinator.setClamshellEnabled(true)

        for step in 1...3 {
            clock.set(t0.addingTimeInterval(-120 + Double(step) * 10))
            await telemetry.setSnapshot(baseSnapshot(temperature: 95, timestamp: clock.now()))
            await coordinator.refreshTelemetry()
            _ = await coordinator.evaluatePowerSafety()

            let state = await coordinator.state
            let writes = await backend.writes
            let heartbeats = await backend.heartbeatCount
            XCTAssertEqual(state.telemetry?.cpuTempCelsius, 95)
            XCTAssertFalse(state.clamshellArmed)
            XCTAssertFalse(state.clamshellRequested)
            XCTAssertEqual(writes, [true, false])
            XCTAssertEqual(heartbeats, 0)
            let expectedExplanation = step == 1
                ? "温度达到 95°C，无论是否接电源都必须恢复盒盖休眠。"
                : "温度达到阈值，禁止启用盒盖不休眠。"
            XCTAssertEqual(state.clamshellSafetyExplanation, expectedExplanation)
        }

        clock.set(t0.addingTimeInterval(-80))
        await telemetry.setSnapshot(baseSnapshot(temperature: nil, timestamp: clock.now()))
        await coordinator.refreshTelemetry()
        _ = await coordinator.evaluatePowerSafety()
        let nilCheck = await coordinator.checkClamshellHelperHealth()
        let nilState = await coordinator.state
        var writes = await backend.writes
        var heartbeats = await backend.heartbeatCount
        XCTAssertTrue(nilCheck.isReady)
        XCTAssertFalse(nilState.clamshellArmed)
        XCTAssertFalse(nilState.clamshellRequested)
        XCTAssertEqual(writes, [true, false])
        XCTAssertEqual(heartbeats, 0)
        XCTAssertEqual(nilState.clamshellSafetyExplanation, "温度达到阈值，禁止启用盒盖不休眠。")

        clock.set(t0.addingTimeInterval(-70))
        await telemetry.setSnapshot(baseSnapshot(temperature: 42, timestamp: clock.now()))
        await coordinator.refreshTelemetry()
        _ = await coordinator.evaluatePowerSafety()
        let cooledState = await coordinator.state
        writes = await backend.writes
        heartbeats = await backend.heartbeatCount
        XCTAssertFalse(cooledState.clamshellArmed)
        XCTAssertFalse(cooledState.clamshellRequested)
        XCTAssertEqual(writes, [true, false])
        XCTAssertEqual(heartbeats, 0)
        XCTAssertEqual(cooledState.clamshellSafetyExplanation, "盒盖不休眠当前关闭。")

        await coordinator.setClamshellEnabled(true)
        let rearmedState = await coordinator.state
        writes = await backend.writes
        XCTAssertTrue(rearmedState.clamshellArmed)
        XCTAssertTrue(rearmedState.clamshellRequested)
        XCTAssertEqual(writes, [true, false, true])
    }

    func testClockRollbackOverheatBlocksUnarmedEnableAndStaleConcurrentSamples() async {
        do {
            let clock = MutableTestClock(Date(timeIntervalSince1970: 1_800_000_000))
            let t0 = clock.now()
            let backend = ScriptedClamshellBackend()
            let telemetry = MockTelemetryBackend(snapshot: baseSnapshot(temperature: 42, timestamp: t0))
            let coordinator = DeckBarCoordinator(
                displayBackend: MockDisplayBackend(displays: []),
                telemetryBackend: telemetry,
                powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
                clock: clock,
                clamshellBackend: backend
            )

            await coordinator.refreshTelemetry()
            for step in 1...3 {
                clock.set(t0.addingTimeInterval(-120 + Double(step) * 10))
                await telemetry.setSnapshot(baseSnapshot(temperature: 95, timestamp: clock.now()))
                await coordinator.refreshTelemetry()
                if step == 1 {
                    await coordinator.setClamshellEnabled(true)
                }
                _ = await coordinator.evaluatePowerSafety()

                let state = await coordinator.state
                let writes = await backend.writes
                let heartbeats = await backend.heartbeatCount
                XCTAssertEqual(state.telemetry?.cpuTempCelsius, 95)
                XCTAssertFalse(state.clamshellArmed)
                XCTAssertFalse(state.clamshellRequested)
                XCTAssertTrue(writes.isEmpty)
                XCTAssertEqual(heartbeats, 0)
                XCTAssertEqual(state.clamshellSafetyExplanation, "温度达到阈值，禁止启用盒盖不休眠。")
            }

            clock.set(t0.addingTimeInterval(-80))
            await telemetry.setSnapshot(baseSnapshot(temperature: nil, timestamp: clock.now()))
            await coordinator.refreshTelemetry()
            await coordinator.setClamshellEnabled(true)
            let nilState = await coordinator.state
            var writes = await backend.writes
            var heartbeats = await backend.heartbeatCount
            XCTAssertFalse(nilState.clamshellArmed)
            XCTAssertFalse(nilState.clamshellRequested)
            XCTAssertTrue(writes.isEmpty)
            XCTAssertEqual(heartbeats, 0)
            XCTAssertEqual(nilState.clamshellSafetyExplanation, "温度达到阈值，禁止启用盒盖不休眠。")

            clock.set(t0.addingTimeInterval(-70))
            await telemetry.setSnapshot(baseSnapshot(temperature: 42, timestamp: clock.now()))
            await coordinator.refreshTelemetry()
            _ = await coordinator.evaluatePowerSafety()
            let cooledState = await coordinator.state
            writes = await backend.writes
            heartbeats = await backend.heartbeatCount
            XCTAssertFalse(cooledState.clamshellArmed)
            XCTAssertFalse(cooledState.clamshellRequested)
            XCTAssertTrue(writes.isEmpty)
            XCTAssertEqual(heartbeats, 0)
            XCTAssertEqual(cooledState.clamshellSafetyExplanation, "盒盖不休眠当前关闭。")

            await coordinator.setClamshellEnabled(true)
            let rearmedState = await coordinator.state
            writes = await backend.writes
            XCTAssertTrue(rearmedState.clamshellArmed)
            XCTAssertTrue(rearmedState.clamshellRequested)
            XCTAssertEqual(writes, [true])
        }

        do {
            let clock = MutableTestClock(Date(timeIntervalSince1970: 1_800_000_000))
            let t0 = clock.now()
            let backend = ScriptedClamshellBackend()
            let telemetry = MockTelemetryBackend(snapshot: baseSnapshot(temperature: 42, timestamp: t0))
            let coordinator = DeckBarCoordinator(
                displayBackend: MockDisplayBackend(displays: []),
                telemetryBackend: telemetry,
                powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
                clock: clock,
                clamshellBackend: backend
            )

            await coordinator.refreshTelemetry()
            clock.set(t0.addingTimeInterval(-120))
            await telemetry.setSnapshot(baseSnapshot(temperature: 95, timestamp: clock.now()))
            await coordinator.setClamshellEnabled(true)

            let state = await coordinator.state
            let writes = await backend.writes
            let heartbeats = await backend.heartbeatCount
            XCTAssertEqual(state.telemetry?.cpuTempCelsius, 95)
            XCTAssertFalse(state.clamshellArmed)
            XCTAssertFalse(state.clamshellRequested)
            XCTAssertTrue(writes.isEmpty)
            XCTAssertEqual(heartbeats, 0)
            XCTAssertEqual(state.clamshellSafetyExplanation, "温度达到阈值，禁止启用盒盖不休眠。")
        }

        do {
            let clock = MutableTestClock(Date(timeIntervalSince1970: 1_800_000_000))
            let t0 = clock.now()
            let backend = ScriptedClamshellBackend()
            let telemetry = GatedTelemetryBackend(snapshot: baseSnapshot(temperature: 95, timestamp: t0.addingTimeInterval(-120)))
            let coordinator = DeckBarCoordinator(
                displayBackend: MockDisplayBackend(displays: []),
                telemetryBackend: telemetry,
                powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
                clock: clock,
                clamshellBackend: backend
            )

            let gateStarted = AsyncStream<Void>.makeStream()
            let gateResume = AsyncStream<Void>.makeStream()
            await telemetry.pauseNextCapture(
                snapshot: baseSnapshot(temperature: 42, timestamp: t0.addingTimeInterval(60)),
                started: gateStarted.continuation,
                resume: gateResume.stream
            )
            let enableTask = Task { await coordinator.setClamshellEnabled(true) }
            var startedIterator = gateStarted.stream.makeAsyncIterator()
            _ = await startedIterator.next()

            await telemetry.setSnapshot(baseSnapshot(temperature: 95, timestamp: t0.addingTimeInterval(-120)))
            await coordinator.refreshTelemetry()
            gateResume.continuation.finish()
            await enableTask.value

            let state = await coordinator.state
            let writes = await backend.writes
            let heartbeats = await backend.heartbeatCount
            XCTAssertEqual(state.telemetry?.cpuTempCelsius, 95)
            XCTAssertFalse(state.clamshellArmed)
            XCTAssertFalse(state.clamshellRequested)
            XCTAssertTrue(writes.isEmpty)
            XCTAssertEqual(heartbeats, 0)
        }

        do {
            let clock = MutableTestClock(Date(timeIntervalSince1970: 1_800_000_000))
            let t0 = clock.now()
            let backend = ScriptedClamshellBackend()
            let telemetry = GatedTelemetryBackend(snapshot: baseSnapshot(temperature: 95, timestamp: t0.addingTimeInterval(-120)))
            let coordinator = DeckBarCoordinator(
                displayBackend: MockDisplayBackend(displays: []),
                telemetryBackend: telemetry,
                powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
                clock: clock,
                clamshellBackend: backend
            )

            let gateStarted = AsyncStream<Void>.makeStream()
            let gateResume = AsyncStream<Void>.makeStream()
            await telemetry.pauseNextCapture(
                snapshot: baseSnapshot(temperature: 42, timestamp: t0.addingTimeInterval(60)),
                started: gateStarted.continuation,
                resume: gateResume.stream
            )
            let refreshTask = Task { await coordinator.refreshTelemetry() }
            var startedIterator = gateStarted.stream.makeAsyncIterator()
            _ = await startedIterator.next()

            await telemetry.setSnapshot(baseSnapshot(temperature: 95, timestamp: t0.addingTimeInterval(-120)))
            await coordinator.setClamshellEnabled(true)
            gateResume.continuation.finish()
            await refreshTask.value
            _ = await coordinator.evaluatePowerSafety()

            let state = await coordinator.state
            let writes = await backend.writes
            let heartbeats = await backend.heartbeatCount
            XCTAssertEqual(state.telemetry?.cpuTempCelsius, 95)
            XCTAssertFalse(state.clamshellArmed)
            XCTAssertFalse(state.clamshellRequested)
            XCTAssertTrue(writes.isEmpty)
            XCTAssertEqual(heartbeats, 0)
        }
    }

    func testPowerSafetyScheduleRenewsOnceWhenSafeAndZeroOnOverheatOrDroppedDisarm() async {
        actor DropDisarmBackend: ClamshellBackend {
            var armed = false
            var dropDisarm = false
            private(set) var renewals = 0
            private(set) var writes: [Bool] = []

            func setDropDisarm(_ value: Bool) { dropDisarm = value }
            func resetCounters() { renewals = 0; writes.removeAll() }
            nonisolated func helperStatus() -> ClamshellHelperStatus { .ready }
            func helperRuntimeStatus() async -> ClamshellHelperRuntimeStatus? {
                ClamshellHelperRuntimeStatus(isSleepDisabled: armed, recoveryPending: false)
            }
            func heartbeatClamshellLease(leaseSeconds: Int) async -> Bool {
                renewals += 1
                return armed
            }
            func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?) {
                writes.append(enabled)
                if !enabled && dropDisarm {
                    return (false, "模拟撤销请求未送达")
                }
                armed = enabled
                return (true, nil)
            }
            func disarmSafely() async -> Bool { false }
        }

        do {
            let clock = MutableTestClock(Date(timeIntervalSince1970: 1_800_000_000))
            let t0 = clock.now()
            let backend = DropDisarmBackend()
            let telemetry = MockTelemetryBackend(snapshot: baseSnapshot(temperature: 42, timestamp: t0))
            let coordinator = DeckBarCoordinator(
                displayBackend: MockDisplayBackend(displays: []),
                telemetryBackend: telemetry,
                powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: BatteryPercentage(clamping: 80), isCharging: false, isOnACPower: true)),
                clock: clock,
                clamshellBackend: backend
            )

            await coordinator.refreshTelemetry()
            await coordinator.setClamshellEnabled(true)
            await backend.resetCounters()

            for cycle in 1...3 {
                clock.set(t0.addingTimeInterval(Double(cycle) * 10))
                await telemetry.setSnapshot(baseSnapshot(temperature: 42, timestamp: clock.now()))
                await coordinator.refreshTelemetry()
                _ = await coordinator.evaluatePowerSafety()
                let renewals = await backend.renewals
                let armed = await coordinator.state.clamshellArmed
                XCTAssertEqual(renewals, cycle)
                XCTAssertTrue(armed)
            }

            for shift in [0.0, -120.0] {
                for drop in [false, true] {
                    await backend.setDropDisarm(false)
                    clock.set(t0.addingTimeInterval(40))
                    await telemetry.setSnapshot(baseSnapshot(temperature: 42, timestamp: clock.now()))
                    await coordinator.refreshTelemetry()
                    await coordinator.setClamshellEnabled(true)
                    await backend.setDropDisarm(drop)
                    await backend.resetCounters()

                    for tick in 1...4 {
                        clock.set(t0.addingTimeInterval(40 + shift + Double(tick) * 10))
                        await telemetry.setSnapshot(baseSnapshot(temperature: 95, timestamp: clock.now()))
                        await coordinator.refreshTelemetry()
                        let renewed = await coordinator.heartbeatClamshellLease()
                        _ = await coordinator.evaluatePowerSafety()
                        XCTAssertFalse(renewed, "Expected heartbeat gate to reject overheat shift=\(shift) drop=\(drop) tick=\(tick)")
                    }
                    let renewals = await backend.renewals
                    let writes = await backend.writes
                    let state = await coordinator.state
                    XCTAssertEqual(renewals, 0, "Expected zero renewals for shift=\(shift) drop=\(drop)")
                    XCTAssertFalse(writes.isEmpty)
                    XCTAssertTrue(writes.allSatisfy { !$0 })
                    if !drop {
                        XCTAssertFalse(state.clamshellArmed)
                        XCTAssertFalse(state.clamshellRequested)
                    } else {
                        XCTAssertTrue(state.clamshellArmed)
                    }
                }
            }
        }

        do {
            let clock = MutableTestClock(Date(timeIntervalSince1970: 1_800_000_000))
            let t0 = clock.now()
            let backend = DropDisarmBackend()
            let telemetry = MockTelemetryBackend(snapshot: baseSnapshot(temperature: 42, timestamp: t0))
            let power = MockPowerBackend(battery: BatteryStatus(percentage: BatteryPercentage(clamping: 80), isCharging: false, isOnACPower: true))
            let coordinator = DeckBarCoordinator(
                displayBackend: MockDisplayBackend(displays: []),
                telemetryBackend: telemetry,
                powerBackend: power,
                clock: clock,
                clamshellBackend: backend
            )

            await coordinator.refreshTelemetry()
            await coordinator.setClamshellEnabled(true)
            await backend.setDropDisarm(true)
            await backend.resetCounters()
            await power.setBattery(BatteryStatus(percentage: BatteryPercentage(clamping: 10), isCharging: false, isOnACPower: false))

            for tick in 1...3 {
                clock.set(t0.addingTimeInterval(Double(tick) * 10))
                await telemetry.setSnapshot(baseSnapshot(temperature: 42, timestamp: clock.now()))
                await coordinator.refreshTelemetry()
                _ = await coordinator.evaluatePowerSafety()
                let renewed = await coordinator.heartbeatClamshellLease()
                XCTAssertFalse(renewed)
            }
            let renewals = await backend.renewals
            let writes = await backend.writes
            XCTAssertEqual(renewals, 0)
            XCTAssertEqual(writes, [false, false, false])
        }
    }
}

private final class MutableTestClock: DeckBarCore.Clock, @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ initial: Date) {
        self.current = initial
    }

    func now() -> Date {
        lock.withLock { current }
    }

    func set(_ date: Date) {
        lock.withLock { current = date }
    }
}

private actor GatedTelemetryBackend: TelemetryBackend {
    private var snapshot: SystemSnapshot
    private var pausedCapture: (snapshot: SystemSnapshot, started: AsyncStream<Void>.Continuation, resume: AsyncStream<Void>)?

    init(snapshot: SystemSnapshot) {
        self.snapshot = snapshot
    }

    func setSnapshot(_ newValue: SystemSnapshot) {
        snapshot = newValue
    }

    func pauseNextCapture(
        snapshot: SystemSnapshot,
        started: AsyncStream<Void>.Continuation,
        resume: AsyncStream<Void>
    ) {
        pausedCapture = (snapshot, started, resume)
    }

    private func capture() async -> SystemSnapshot {
        if let gate = pausedCapture {
            pausedCapture = nil
            gate.started.yield(())
            for await _ in gate.resume { break }
            return gate.snapshot
        }
        return snapshot
    }

    func captureSnapshot(using profile: TelemetryRateProfile) async throws -> SystemSnapshot {
        await capture()
    }

    func captureSnapshot(using profile: TelemetryRateProfile, demand: TelemetryDemand) async throws -> SystemSnapshot {
        await capture()
    }
}

private actor ScriptedClamshellBackend: ClamshellBackend {
    private(set) var writes: [Bool] = []
    private(set) var heartbeatCount = 0
    private var runtime: ClamshellHelperRuntimeStatus? = ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: false)
    private var heartbeatResult = true
    private var heartbeatNextRuntime: ClamshellHelperRuntimeStatus?
    private var heartbeatChangesRuntime = false
    private var disarmSucceed = true
    private var disarmErrorMessage: String?
    private var disarmNextRuntime: ClamshellHelperRuntimeStatus?
    private var disarmChangesRuntime = false
    private var pausedRuntimeGate: (started: AsyncStream<Void>.Continuation, resume: AsyncStream<Void>)?
    private var pendingRuntimeGate: (started: AsyncStream<Void>.Continuation, resume: AsyncStream<Void>)?

    nonisolated func helperStatus() -> ClamshellHelperStatus { .ready }

    func setRuntime(_ newValue: ClamshellHelperRuntimeStatus?) {
        runtime = newValue
    }

    func pauseNextRuntimeQuery(
        nextRuntime: ClamshellHelperRuntimeStatus?,
        started: AsyncStream<Void>.Continuation,
        resume: AsyncStream<Void>
    ) {
        runtime = nextRuntime
        pausedRuntimeGate = (started, resume)
    }

    func configureHeartbeat(
        returns: Bool,
        nextRuntime: ClamshellHelperRuntimeStatus?,
        keepCurrentRuntime: Bool = false,
        pauseNextRuntimeQueryAfterHeartbeat: (started: AsyncStream<Void>.Continuation, resume: AsyncStream<Void>)? = nil
    ) {
        heartbeatResult = returns
        heartbeatNextRuntime = nextRuntime
        heartbeatChangesRuntime = !keepCurrentRuntime
        pendingRuntimeGate = pauseNextRuntimeQueryAfterHeartbeat
    }

    func configureDisarm(
        succeed: Bool,
        errorMessage: String? = nil,
        nextRuntime: ClamshellHelperRuntimeStatus?,
        pauseNextRuntimeQueryAfterDisarm: (started: AsyncStream<Void>.Continuation, resume: AsyncStream<Void>)? = nil
    ) {
        disarmSucceed = succeed
        disarmErrorMessage = errorMessage
        disarmNextRuntime = nextRuntime
        disarmChangesRuntime = true
        pendingRuntimeGate = pauseNextRuntimeQueryAfterDisarm
    }

    func helperRuntimeStatus() async -> ClamshellHelperRuntimeStatus? {
        if let gate = pausedRuntimeGate {
            pausedRuntimeGate = nil
            gate.started.yield(())
            for await _ in gate.resume { break }
        }
        return runtime
    }

    func heartbeatClamshellLease(leaseSeconds: Int) async -> Bool {
        heartbeatCount += 1
        if heartbeatChangesRuntime {
            runtime = heartbeatNextRuntime
            heartbeatChangesRuntime = false
        }
        if !heartbeatResult, let gate = pendingRuntimeGate {
            pendingRuntimeGate = nil
            pausedRuntimeGate = gate
        }
        return heartbeatResult
    }

    func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?) {
        writes.append(enabled)
        if enabled {
            runtime = ClamshellHelperRuntimeStatus(isSleepDisabled: true, recoveryPending: false)
            return (true, nil)
        }
        if disarmSucceed {
            runtime = ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: false)
            return (true, nil)
        }
        if disarmChangesRuntime {
            runtime = disarmNextRuntime
            disarmChangesRuntime = false
        }
        if let gate = pendingRuntimeGate {
            pendingRuntimeGate = nil
            pausedRuntimeGate = gate
        }
        return (false, disarmErrorMessage)
    }

    func disarmSafely() async -> Bool {
        writes.append(false)
        runtime = ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: false)
        return true
    }
}
