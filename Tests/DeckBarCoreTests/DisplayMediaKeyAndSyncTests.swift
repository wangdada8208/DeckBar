import Foundation
import XCTest
@testable import DeckBarCore

final class DisplayMediaKeyAndSyncTests: XCTestCase {
    private func display(
        id: UInt32,
        builtIn: Bool = false,
        online: Bool = true,
        mode: DisplayControlMode = .ddcHardware,
        brightness: Double = 0.5,
        volume: Double? = 0.5,
        isMuted: Bool = false
    ) -> DisplayItem {
        DisplayItem(
            id: DisplayID(id),
            name: builtIn ? "Built-in" : "External \(id)",
            isBuiltIn: builtIn,
            isOnline: online,
            controlMode: mode,
            brightness: NormalizedLevel(brightness),
            volume: volume.map(NormalizedLevel.init),
            isMuted: isMuted
        )
    }

    private func makeData1(keyCode: Int, isKeyDown: Bool, isRepeat: Bool = false) -> Int {
        let state = isKeyDown ? SystemDefinedMediaKeyEvent.keyDownState : SystemDefinedMediaKeyEvent.keyUpState
        let flags = (state << 8) | (isRepeat ? 1 : 0)
        return (keyCode << 16) | flags
    }

    func testSystemDefinedEventParsesAllSupportedMediaKeysAndStates() {
        let cases: [(Int, MediaKeyType)] = [
            (0, .volumeUp),
            (1, .volumeDown),
            (2, .brightnessUp),
            (3, .brightnessDown),
            (7, .mute)
        ]

        for (code, expected) in cases {
            let down = SystemDefinedMediaKeyEvent(
                subtype: SystemDefinedMediaKeyEvent.auxControlButtonsSubtype,
                data1: makeData1(keyCode: code, isKeyDown: true, isRepeat: false)
            )
            XCTAssertEqual(down, SystemDefinedMediaKeyEvent(keyType: expected, isKeyDown: true, isRepeat: false))

            let up = SystemDefinedMediaKeyEvent(
                subtype: SystemDefinedMediaKeyEvent.auxControlButtonsSubtype,
                data1: makeData1(keyCode: code, isKeyDown: false, isRepeat: true)
            )
            XCTAssertEqual(up, SystemDefinedMediaKeyEvent(keyType: expected, isKeyDown: false, isRepeat: true))
        }

        // Wrong subtype or unsupported key code returns nil.
        XCTAssertNil(SystemDefinedMediaKeyEvent(subtype: 7, data1: makeData1(keyCode: 2, isKeyDown: true)))
        XCTAssertNil(SystemDefinedMediaKeyEvent(subtype: 8, data1: makeData1(keyCode: 16, isKeyDown: true)))
    }

    func testRouterPassesThroughWhenMediaKeysDisabled() {
        let settings = DisplayControlSettings(mediaKeysEnabled: false)
        let displays = [display(id: 1, builtIn: true), display(id: 2)]
        let event = SystemDefinedMediaKeyEvent(keyType: .brightnessUp, isKeyDown: true)

        let decision = DisplayMediaKeyRouter.route(
            event: event,
            settings: settings,
            displays: displays,
            pointerDisplayID: DisplayID(2)
        )
        XCTAssertEqual(decision, .passThrough)
    }

    func testRouterPassesThroughWhenPointerTargetsBuiltInDisplay() {
        let settings = DisplayControlSettings(
            mediaKeysEnabled: true,
            mediaKeyTargetMode: .displayUnderPointer
        )
        let displays = [display(id: 1, builtIn: true, mode: .appleNative), display(id: 2)]

        for keyType in [MediaKeyType.brightnessUp, .brightnessDown, .volumeUp, .volumeDown, .mute] {
            let decision = DisplayMediaKeyRouter.route(
                event: SystemDefinedMediaKeyEvent(keyType: keyType, isKeyDown: true),
                settings: settings,
                displays: displays,
                pointerDisplayID: DisplayID(1)
            )
            XCTAssertEqual(decision, .passThrough, "Built-in display must pass through for \(keyType)")
        }
    }

    func testRouterTargetsExternalDisplayUnderPointerForDDCAndSoftwareDimming() {
        let settings = DisplayControlSettings(
            mediaKeysEnabled: true,
            mediaKeyTargetMode: .displayUnderPointer
        )
        let displays = [
            display(id: 1, builtIn: true, mode: .appleNative),
            display(id: 2, mode: .ddcHardware),
            display(id: 3, mode: .softwareDimming, volume: nil)
        ]

        let ddcDecision = DisplayMediaKeyRouter.route(
            event: SystemDefinedMediaKeyEvent(keyType: .brightnessUp, isKeyDown: true),
            settings: settings,
            displays: displays,
            pointerDisplayID: DisplayID(2)
        )
        XCTAssertEqual(ddcDecision, .handle(.adjustBrightness(displayIDs: [DisplayID(2)], deltaSteps: 1)))

        let softwareDecision = DisplayMediaKeyRouter.route(
            event: SystemDefinedMediaKeyEvent(keyType: .brightnessDown, isKeyDown: true),
            settings: settings,
            displays: displays,
            pointerDisplayID: DisplayID(3)
        )
        XCTAssertEqual(softwareDecision, .handle(.adjustBrightness(displayIDs: [DisplayID(3)], deltaSteps: -1)))
    }

    func testRouterTargetsAllOnlineExternalDisplaysWhenConfigured() {
        let settings = DisplayControlSettings(
            mediaKeysEnabled: true,
            mediaKeyTargetMode: .allExternalDisplays
        )
        let displays = [
            display(id: 1, builtIn: true, mode: .appleNative),
            display(id: 2, mode: .ddcHardware),
            display(id: 3, mode: .softwareDimming, volume: nil),
            display(id: 4, online: false)
        ]

        let decision = DisplayMediaKeyRouter.route(
            event: SystemDefinedMediaKeyEvent(keyType: .brightnessUp, isKeyDown: true),
            settings: settings,
            displays: displays,
            pointerDisplayID: DisplayID(1)
        )
        XCTAssertEqual(decision, .handle(.adjustBrightness(displayIDs: [DisplayID(2), DisplayID(3)], deltaSteps: 1)))
    }

    func testRouterRoutesVolumeAndMuteOnlyToVolumeCapableExternalDisplays() {
        let settings = DisplayControlSettings(
            mediaKeysEnabled: true,
            mediaKeyTargetMode: .allExternalDisplays
        )
        let displays = [
            display(id: 1, builtIn: true, mode: .appleNative, volume: nil),
            display(id: 2, mode: .ddcHardware, volume: 0.4),
            display(id: 3, mode: .softwareDimming, volume: nil)
        ]

        XCTAssertEqual(
            DisplayMediaKeyRouter.route(
                event: SystemDefinedMediaKeyEvent(keyType: .volumeUp, isKeyDown: true),
                settings: settings,
                displays: displays,
                pointerDisplayID: DisplayID(2)
            ),
            .handle(.adjustVolume(displayIDs: [DisplayID(2)], deltaSteps: 1))
        )

        XCTAssertEqual(
            DisplayMediaKeyRouter.route(
                event: SystemDefinedMediaKeyEvent(keyType: .mute, isKeyDown: true),
                settings: settings,
                displays: displays,
                pointerDisplayID: DisplayID(2)
            ),
            .handle(.toggleMute(displayIDs: [DisplayID(2)]))
        )
    }

    func testRouterPassesThroughVolumeAndMuteWhenNoTargetedDisplaySupportsVolume() {
        let settings = DisplayControlSettings(
            mediaKeysEnabled: true,
            mediaKeyTargetMode: .displayUnderPointer
        )
        let displays = [
            display(id: 1, builtIn: true, mode: .appleNative, volume: nil),
            display(id: 2, mode: .softwareDimming, volume: nil)
        ]

        for keyType in [MediaKeyType.volumeUp, .volumeDown, .mute] {
            let decision = DisplayMediaKeyRouter.route(
                event: SystemDefinedMediaKeyEvent(keyType: keyType, isKeyDown: true),
                settings: settings,
                displays: displays,
                pointerDisplayID: DisplayID(2)
            )
            XCTAssertEqual(decision, .passThrough)
        }
    }

    func testRouterConsumesKeyUpWithoutTriggeringAndSuppressesMuteRepeat() {
        let settings = DisplayControlSettings(
            mediaKeysEnabled: true,
            mediaKeyTargetMode: .displayUnderPointer
        )
        let displays = [display(id: 2, mode: .ddcHardware, volume: 0.5)]

        XCTAssertEqual(
            DisplayMediaKeyRouter.route(
                event: SystemDefinedMediaKeyEvent(keyType: .brightnessUp, isKeyDown: false),
                settings: settings,
                displays: displays,
                pointerDisplayID: DisplayID(2)
            ),
            .consumeOnly
        )

        XCTAssertEqual(
            DisplayMediaKeyRouter.route(
                event: SystemDefinedMediaKeyEvent(keyType: .mute, isKeyDown: true, isRepeat: true),
                settings: settings,
                displays: displays,
                pointerDisplayID: DisplayID(2)
            ),
            .consumeOnly
        )

        // Brightness repeat should still be handled for smooth hold-to-adjust.
        XCTAssertEqual(
            DisplayMediaKeyRouter.route(
                event: SystemDefinedMediaKeyEvent(keyType: .brightnessUp, isKeyDown: true, isRepeat: true),
                settings: settings,
                displays: displays,
                pointerDisplayID: DisplayID(2)
            ),
            .handle(.adjustBrightness(displayIDs: [DisplayID(2)], deltaSteps: 1))
        )
    }

    func testContinuousBrightnessSyncIgnoresSubThresholdChanges() {
        var engine = ContinuousBrightnessSyncEngine(deltaThreshold: 0.01)

        // First evaluation establishes baseline and triggers sync.
        XCTAssertEqual(
            engine.evaluate(
                builtInBrightness: NormalizedLevel(0.60),
                isEnabled: true,
                isBlackoutActive: false,
                isSuspended: false,
                hasOnlineExternalDisplay: true
            ),
            NormalizedLevel(0.60)
        )

        // Small jitter below threshold (< 0.01) is ignored.
        XCTAssertNil(
            engine.evaluate(
                builtInBrightness: NormalizedLevel(0.605),
                isEnabled: true,
                isBlackoutActive: false,
                isSuspended: false,
                hasOnlineExternalDisplay: true
            )
        )

        // Delta >= 0.01 triggers sync.
        XCTAssertEqual(
            engine.evaluate(
                builtInBrightness: NormalizedLevel(0.62),
                isEnabled: true,
                isBlackoutActive: false,
                isSuspended: false,
                hasOnlineExternalDisplay: true
            ),
            NormalizedLevel(0.62)
        )
    }

    func testContinuousBrightnessSyncPausesDuringBlackoutSleepAndNoExternalDisplay() {
        var engine = ContinuousBrightnessSyncEngine(deltaThreshold: 0.01)

        XCTAssertEqual(
            engine.evaluate(
                builtInBrightness: NormalizedLevel(0.50),
                isEnabled: true,
                isBlackoutActive: false,
                isSuspended: false,
                hasOnlineExternalDisplay: true
            ),
            NormalizedLevel(0.50)
        )

        // Paused during blackout even when built-in brightness drops to 0.
        XCTAssertNil(
            engine.evaluate(
                builtInBrightness: .zero,
                isEnabled: true,
                isBlackoutActive: true,
                isSuspended: false,
                hasOnlineExternalDisplay: true
            )
        )

        // Paused during system/screen sleep.
        XCTAssertNil(
            engine.evaluate(
                builtInBrightness: NormalizedLevel(0.80),
                isEnabled: true,
                isBlackoutActive: false,
                isSuspended: true,
                hasOnlineExternalDisplay: true
            )
        )

        // Paused when no external display is online.
        XCTAssertNil(
            engine.evaluate(
                builtInBrightness: NormalizedLevel(0.80),
                isEnabled: true,
                isBlackoutActive: false,
                isSuspended: false,
                hasOnlineExternalDisplay: false
            )
        )

        // Resumes once awake, not blacked out, and external display is online.
        XCTAssertEqual(
            engine.evaluate(
                builtInBrightness: NormalizedLevel(0.80),
                isEnabled: true,
                isBlackoutActive: false,
                isSuspended: false,
                hasOnlineExternalDisplay: true
            ),
            NormalizedLevel(0.80)
        )

        // Disabling resets baseline so re-enabling syncs fresh.
        XCTAssertNil(
            engine.evaluate(
                builtInBrightness: NormalizedLevel(0.80),
                isEnabled: false,
                isBlackoutActive: false,
                isSuspended: false,
                hasOnlineExternalDisplay: true
            )
        )
        XCTAssertNil(engine.lastSyncedBrightness)
    }

    func testCoordinatorSynchronizeBrightnessExternalOnlySkipsBuiltInBackendWrite() async throws {
        let displays = [
            display(id: 1, builtIn: true, mode: .appleNative, brightness: 0.3, volume: nil),
            display(id: 2, mode: .ddcHardware, brightness: 0.4),
            display(id: 3, online: false, mode: .ddcHardware, brightness: 0.4)
        ]
        let backend = MockDisplayBackend(displays: displays)
        let coordinator = DeckBarCoordinator(
            displayBackend: backend,
            telemetryBackend: MockTelemetryBackend(
                snapshot: SystemSnapshot(
                    timestamp: Date(timeIntervalSince1970: 0),
                    cpuTotal: 0,
                    cpuPerformanceCores: nil,
                    cpuEfficiencyCores: nil,
                    memoryUsedBytes: 0,
                    memoryTotalBytes: 1,
                    memoryPressure: .normal,
                    diskFreeBytes: 0,
                    diskReadBytesPerSec: 0,
                    diskWriteBytesPerSec: 0,
                    cpuTempCelsius: nil,
                    fanRpm: [],
                    systemPowerWatts: nil,
                    netDownBytesPerSec: 0,
                    netUpBytesPerSec: 0
                )
            ),
            powerBackend: MockPowerBackend(
                battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)
            )
        )
        _ = await coordinator.refreshDisplays()

        let updatedCount = try await coordinator.synchronizeBrightness(
            target: NormalizedLevel(0.75),
            includeBuiltIn: false
        )
        XCTAssertEqual(updatedCount, 1)

        let writes = await backend.brightnessWrites
        XCTAssertEqual(writes.count, 1)
        XCTAssertEqual(writes.first?.0, DisplayID(2))
        XCTAssertEqual(writes.first?.1, NormalizedLevel(0.75))

        let state = await coordinator.state
        XCTAssertEqual(state.displays.first(where: { $0.id == DisplayID(1) })?.brightness, NormalizedLevel(0.75))
        XCTAssertEqual(state.displays.first(where: { $0.id == DisplayID(2) })?.brightness, NormalizedLevel(0.75))
    }
}
