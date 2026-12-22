import Foundation
import XCTest

@testable import DeckBarCore

actor MockDisplayBackend: DisplayBackend {
    var displays: [DisplayItem]
    private(set) var brightnessWrites: [(DisplayID, NormalizedLevel)] = []
    private(set) var volumeWrites: [(DisplayID, NormalizedLevel)] = []
    private(set) var muteWrites: [(DisplayID, Bool)] = []
    private(set) var suppressionWrites: [Bool] = []
    private(set) var restoreSafetyStateCalls = 0
    private var suppressionGates: (started: AsyncStream<Void>.Continuation, resume: AsyncStream<Void>)?

    init(displays: [DisplayItem]) {
        self.displays = displays
    }

    func setDisplays(_ newDisplays: [DisplayItem]) {
        displays = newDisplays
    }

    func listDisplays() async throws -> [DisplayItem] {
        displays
    }

    func setBrightness(_ level: NormalizedLevel, for displayID: DisplayID) async throws {
        brightnessWrites.append((displayID, level))
    }

    func setVolume(_ level: NormalizedLevel, for displayID: DisplayID) async throws {
        volumeWrites.append((displayID, level))
    }

    func setMuted(_ muted: Bool, for displayID: DisplayID) async throws {
        muteWrites.append((displayID, muted))
    }

    func setBuiltInPanelSuppressed(_ suppressed: Bool) async throws {
        if suppressed, let gates = suppressionGates {
            suppressionGates = nil
            gates.started.yield(())
            for await _ in gates.resume { break }
        }
        suppressionWrites.append(suppressed)
    }

    func pauseNextSuppression(started: AsyncStream<Void>.Continuation, resume: AsyncStream<Void>) {
        suppressionGates = (started, resume)
    }

    func restoreSafetyState() async {
        restoreSafetyStateCalls += 1
    }
}

actor MockTelemetryBackend: TelemetryBackend {
    var snapshot: SystemSnapshot
    private(set) var requestedProfiles: [TelemetryRateProfile] = []

    init(snapshot: SystemSnapshot) {
        self.snapshot = snapshot
    }

    func captureSnapshot(using profile: TelemetryRateProfile) async throws -> SystemSnapshot {
        requestedProfiles.append(profile)
        return snapshot
    }

    func setSnapshot(_ newValue: SystemSnapshot) {
        snapshot = newValue
    }
}

actor MockPowerBackend: PowerBackend {
    var battery: BatteryStatus
    private(set) var sleepPreventionModes: [SleepKeepMode] = []
    private(set) var sleepDisplayCalls = 0
    private(set) var releaseAllCalls = 0

    init(battery: BatteryStatus) {
        self.battery = battery
    }

    func setSleepPrevention(_ mode: SleepKeepMode) async throws {
        sleepPreventionModes.append(mode)
    }

    func sleepDisplaysKeepingSystemAwake() async throws {
        sleepDisplayCalls += 1
    }

    func batteryStatus() async throws -> BatteryStatus {
        battery
    }

    func setBattery(_ newValue: BatteryStatus) {
        battery = newValue
    }

    func releaseAllAssertions() async throws {
        releaseAllCalls += 1
    }
}

final class MutableClock: Clock, @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ current: Date) {
        self.current = current
    }

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func set(_ newValue: Date) {
        lock.lock()
        current = newValue
        lock.unlock()
    }
}

final class CoordinatorTests: XCTestCase {
    private func display(
        id: UInt32,
        builtIn: Bool = false,
        online: Bool = true,
        brightness: Double = 0.5,
        volume: Double? = 0.4
    ) -> DisplayItem {
        DisplayItem(
            id: DisplayID(id),
            name: builtIn ? "Built-in" : "External \(id)",
            isBuiltIn: builtIn,
            isOnline: online,
            controlMode: builtIn ? .appleNative : .ddcHardware,
            brightness: NormalizedLevel(brightness),
            volume: volume.map(NormalizedLevel.init)
        )
    }

    private func snapshot() -> SystemSnapshot {
        SystemSnapshot(
            timestamp: Date(timeIntervalSince1970: 10),
            cpuTotal: 0.2,
            cpuPerformanceCores: 0.3,
            cpuEfficiencyCores: 0.1,
            memoryUsedBytes: 8,
            memoryTotalBytes: 16,
            memoryPressure: .normal,
            diskFreeBytes: 32,
            diskReadBytesPerSec: 1,
            diskWriteBytesPerSec: 2,
            cpuTempCelsius: 50,
            fanRpm: [1200],
            systemPowerWatts: 12,
            netDownBytesPerSec: 100,
            netUpBytesPerSec: 50
        )
    }

    private func makeCoordinator(
        displays: [DisplayItem],
        clock: MutableClock = MutableClock(Date(timeIntervalSince1970: 0)),
        battery: BatteryStatus = BatteryStatus(
            percentage: BatteryPercentage(clamping: 80), isCharging: false, isOnACPower: false)
    ) -> (DeckBarCoordinator, MockDisplayBackend, MockTelemetryBackend, MockPowerBackend) {
        let displayBackend = MockDisplayBackend(displays: displays)
        let telemetryBackend = MockTelemetryBackend(snapshot: snapshot())
        let powerBackend = MockPowerBackend(battery: battery)
        let coordinator = DeckBarCoordinator(
            displayBackend: displayBackend,
            telemetryBackend: telemetryBackend,
            powerBackend: powerBackend,
            clock: clock
        )
        return (coordinator, displayBackend, telemetryBackend, powerBackend)
    }

    func testRefreshDisplaysPopulatesState() async {
        let (coordinator, _, _, _) = makeCoordinator(displays: [display(id: 1)])
        let displays = await coordinator.refreshDisplays()
        let state = await coordinator.state
        XCTAssertEqual(displays.map(\.id), [DisplayID(1)])
        XCTAssertNil(state.displayError)
    }

    func testSetBrightnessReachesBackendAndUpdatesVisibleState() async throws {
        let (coordinator, displayBackend, _, _) = makeCoordinator(displays: [display(id: 1)])
        _ = await coordinator.refreshDisplays()
        try await coordinator.setBrightness(NormalizedLevel(0.8), for: DisplayID(1))
        let state = await coordinator.state
        let writes = await displayBackend.brightnessWrites
        XCTAssertEqual(state.displays.first?.brightness, NormalizedLevel(0.8))
        XCTAssertEqual(writes.count, 1)
        XCTAssertEqual(writes.first?.0, DisplayID(1))
        XCTAssertEqual(writes.first?.1, NormalizedLevel(0.8))
    }

    func testSetBrightnessRejectsUnknownDisplay() async {
        let (coordinator, _, _, _) = makeCoordinator(displays: [display(id: 1)])
        _ = await coordinator.refreshDisplays()
        do {
            try await coordinator.setBrightness(.one, for: DisplayID(99))
            XCTFail("Expected unknown display to throw")
        } catch {
            XCTAssertEqual(error as? DeckBarError, .displayNotFound(DisplayID(99)))
        }
    }

    func testSynchronizeBrightnessUsesExternalTargetAcrossVisibleDisplays() async throws {
        let displays = [display(id: 1, builtIn: true, brightness: 0.2), display(id: 2, brightness: 0.7)]
        let (coordinator, displayBackend, _, _) = makeCoordinator(displays: displays)
        _ = await coordinator.refreshDisplays()
        let count = try await coordinator.synchronizeBrightness()
        let state = await coordinator.state
        let writes = await displayBackend.brightnessWrites
        XCTAssertEqual(count, 2)
        XCTAssertEqual(Set(writes.map(\.0)), [DisplayID(1), DisplayID(2)])
        XCTAssertEqual(state.displays.map(\.brightness), [NormalizedLevel(0.7), NormalizedLevel(0.7)])
    }

    func testSetVolumeRejectsDisplayWithoutVolumeSupport() async {
        let (coordinator, _, _, _) = makeCoordinator(displays: [display(id: 1, volume: nil)])
        _ = await coordinator.refreshDisplays()
        do {
            try await coordinator.setVolume(NormalizedLevel(0.5), for: DisplayID(1))
            XCTFail("Expected unsupported volume control to throw")
        } catch {
            guard case DeckBarError.unsupported = error else {
                XCTFail("Unexpected error \(error)")
                return
            }
        }
    }

    func testExternalOnlyModeSuppressesBuiltInPanelWhenExternalIsOnline() async throws {
        let (coordinator, displayBackend, _, _) = makeCoordinator(displays: [
            display(id: 1, builtIn: true), display(id: 2)
        ])
        _ = await coordinator.refreshDisplays()
        try await coordinator.setExternalOnlyMode(enabled: true)
        let state = await coordinator.state
        let suppressionWrites = await displayBackend.suppressionWrites
        XCTAssertEqual(state.builtInPanelSuppression, .softwareBlackout)
        XCTAssertEqual(suppressionWrites, [true])
    }

    func testExternalOnlyModeDoesNotSuppressWithoutExternalDisplay() async throws {
        let (coordinator, displayBackend, _, _) = makeCoordinator(displays: [display(id: 1, builtIn: true)])
        _ = await coordinator.refreshDisplays()
        try await coordinator.setExternalOnlyMode(enabled: true)
        let state = await coordinator.state
        let suppressionWrites = await displayBackend.suppressionWrites
        XCTAssertEqual(state.builtInPanelSuppression, .none)
        XCTAssertEqual(suppressionWrites, [])
    }

    func testUnpluggingExternalDisplayAutomaticallyRestoresBuiltInPanel() async throws {
        let builtIn = display(id: 1, builtIn: true)
        let external = display(id: 2)
        let (coordinator, displayBackend, _, _) = makeCoordinator(displays: [builtIn, external])
        _ = await coordinator.refreshDisplays()
        try await coordinator.setExternalOnlyMode(enabled: true)
        await displayBackend.setDisplays([builtIn])
        await coordinator.handleDisplayConfigurationChanged()
        let state = await coordinator.state
        let suppressionWrites = await displayBackend.suppressionWrites
        XCTAssertEqual(state.builtInPanelSuppression, .none)
        XCTAssertEqual(suppressionWrites, [true, false])
    }

    func testObsoleteBlackoutIsRestoredAfterBackendReturns() async throws {
        for unplug in [true, false] {
            let builtIn = display(id: 1, builtIn: true)
            let (coordinator, backend, _, _) = makeCoordinator(displays: [builtIn, display(id: 2)])
            _ = await coordinator.refreshDisplays()
            let started = AsyncStream<Void>.makeStream()
            let resume = AsyncStream<Void>.makeStream()
            await backend.pauseNextSuppression(started: started.continuation, resume: resume.stream)
            let suppress = Task { try await coordinator.setExternalOnlyMode(enabled: true) }
            for await _ in started.stream { break }
            if unplug {
                await backend.setDisplays([builtIn])
                await coordinator.handleDisplayConfigurationChanged()
            } else {
                try await coordinator.setExternalOnlyMode(enabled: false)
            }
            resume.continuation.finish()
            try await suppress.value
            let state = await coordinator.state
            let writes = await backend.suppressionWrites
            XCTAssertEqual(state.builtInPanelSuppression, .none)
            XCTAssertEqual(writes, [true, false])
        }
    }

    func testTelemetryRefreshUsesCurrentAdaptiveProfileAndStoresSnapshot() async {
        let (coordinator, _, telemetryBackend, _) = makeCoordinator(displays: [])
        await coordinator.updateTelemetryPresentation(
            TelemetryPresentationContext(isPopoverOpen: true, showsMenuBarSummary: true))
        await coordinator.refreshTelemetry()
        let state = await coordinator.state
        let profiles = await telemetryBackend.requestedProfiles
        XCTAssertEqual(state.telemetry, snapshot())
        XCTAssertEqual(profiles, [.popoverOpen])
    }

    func testSetSleepKeepModeAcquiresBackendAssertion() async throws {
        let (coordinator, _, _, powerBackend) = makeCoordinator(displays: [])
        try await coordinator.setSleepKeepMode(.indefinite)
        let state = await coordinator.state
        let modes = await powerBackend.sleepPreventionModes
        XCTAssertEqual(state.powerKeep.preventIdleSleep, .indefinite)
        XCTAssertEqual(modes, [.indefinite])
    }

    func testExpiredTimedModeAutomaticallyReleasesAssertion() async throws {
        let clock = MutableClock(Date(timeIntervalSince1970: 0))
        let (coordinator, _, _, powerBackend) = makeCoordinator(displays: [], clock: clock)
        try await coordinator.setSleepKeepMode(.timed(until: Date(timeIntervalSince1970: 60)))
        clock.set(Date(timeIntervalSince1970: 61))
        let reason = await coordinator.evaluatePowerSafety()
        let state = await coordinator.state
        let modes = await powerBackend.sleepPreventionModes
        XCTAssertEqual(reason, .timerExpired)
        XCTAssertEqual(state.powerKeep.preventIdleSleep, .off)
        XCTAssertEqual(modes.last, .off)
    }

    func testLowBatteryAutomaticallyReleasesAssertion() async throws {
        let battery = BatteryStatus(percentage: BatteryPercentage(clamping: 10), isCharging: false, isOnACPower: false)
        let (coordinator, _, _, powerBackend) = makeCoordinator(displays: [], battery: battery)
        try await coordinator.setSleepKeepMode(.indefinite)
        let reason = await coordinator.evaluatePowerSafety()
        let state = await coordinator.state
        XCTAssertEqual(reason, .lowBattery)
        XCTAssertEqual(state.powerKeep.preventIdleSleep, .off)
        let modes = await powerBackend.sleepPreventionModes
        XCTAssertEqual(modes.last, .off)
    }

    func testSleepDisplaysKeepingSystemAwakeTurnsOnKeepAwakeFirst() async throws {
        let (coordinator, _, _, powerBackend) = makeCoordinator(displays: [])
        try await coordinator.sleepDisplaysKeepingSystemAwake()
        let state = await coordinator.state
        let sleepDisplayCalls = await powerBackend.sleepDisplayCalls
        XCTAssertEqual(state.powerKeep.preventIdleSleep, .indefinite)
        XCTAssertEqual(sleepDisplayCalls, 1)
    }

    func testRefreshPowerSourceStoresBatteryStatus() async {
        let battery = BatteryStatus(percentage: BatteryPercentage(clamping: 55), isCharging: true, isOnACPower: true)
        let (coordinator, _, _, _) = makeCoordinator(displays: [], battery: battery)
        await coordinator.refreshPowerSource()
        let state = await coordinator.state
        XCTAssertEqual(state.batteryStatus, battery)
    }

    func testPrepareForTerminationReleasesPowerAndRestoresBuiltInPanel() async throws {
        let builtIn = display(id: 1, builtIn: true)
        let external = display(id: 2)
        let (coordinator, displayBackend, _, powerBackend) = makeCoordinator(displays: [builtIn, external])
        _ = await coordinator.refreshDisplays()
        try await coordinator.setExternalOnlyMode(enabled: true)
        await coordinator.prepareForTermination()
        let releaseAllCalls = await powerBackend.releaseAllCalls
        let suppressionWrites = await displayBackend.suppressionWrites
        let restoreSafetyStateCalls = await displayBackend.restoreSafetyStateCalls
        let state = await coordinator.state
        XCTAssertEqual(releaseAllCalls, 1)
        XCTAssertEqual(suppressionWrites, [true, false])
        XCTAssertEqual(restoreSafetyStateCalls, 1)
        XCTAssertEqual(state.builtInPanelSuppression, .none)
    }
}
