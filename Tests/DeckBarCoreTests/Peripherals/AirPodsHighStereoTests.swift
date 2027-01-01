import DeckBarCore
import Foundation
import XCTest

final class AirPodsHighStereoTests: XCTestCase {
    func testPreferencesDefaultAndRoundTrip() throws {
        let domain = "DeckBarTests.AirPods.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }

        var settings = AirPodsHighStereoPreferences(defaults: defaults)
        XCTAssertFalse(settings.isEnabled)
        XCTAssertFalse(settings.instantMicEnabled)
        XCTAssertTrue(settings.autoEnableOnConnect)
        XCTAssertTrue(settings.pauseOnSleep)
        XCTAssertFalse(settings.pauseOnScreenLock)
        XCTAssertEqual(settings.idlePauseMinutes, 10)
        XCTAssertTrue(settings.keepActiveWhilePlaying)
        XCTAssertNil(settings.selectedHeadsetUID)

        settings.isEnabled = true
        settings.instantMicEnabled = true
        settings.autoEnableOnConnect = false
        settings.pauseOnSleep = false
        settings.pauseOnScreenLock = true
        settings.idlePauseMinutes = 30
        settings.keepActiveWhilePlaying = false
        settings.selectedHeadsetUID = "headset:output"
        settings.save(to: defaults)
        XCTAssertEqual(AirPodsHighStereoPreferences(defaults: defaults), settings)

        settings.idlePauseMinutes = Int.max
        settings.selectedHeadsetUID = nil
        settings.save(to: defaults)
        XCTAssertEqual(AirPodsHighStereoPreferences(defaults: defaults).idlePauseMinutes, 10)
        XCTAssertNil(AirPodsHighStereoPreferences(defaults: defaults).selectedHeadsetUID)
    }

    func testOffAndNoConnectedHeadsetRelease() {
        let settings = AirPodsHighStereoPreferences()
        XCTAssertEqual(AirPodsHighStereoPolicy.evaluate(preferences: settings, headset: headset()).state, .off)
        XCTAssertEqual(
            AirPodsHighStereoPolicy.evaluate(preferences: settings, headset: nil, hasWiredHeadset: true).state,
            .off
        )
        let missing = AirPodsHighStereoPolicy.evaluate(preferences: enabled(), headset: nil)
        XCTAssertEqual(missing.state, .noHeadset)
        XCTAssertEqual(missing.action, .release)

        let wiredOnly = AirPodsHighStereoPolicy.evaluate(preferences: enabled(), headset: nil, hasWiredHeadset: true)
        XCTAssertEqual(wiredOnly.state, .wiredHeadsetOnly)
        XCTAssertEqual(wiredOnly.action, .release)

        let sleeping = AirPodsHighStereoPolicy.evaluate(
            preferences: enabled(), headset: nil, isSleeping: true, hasWiredHeadset: true
        )
        XCTAssertEqual(sleeping.state, .pausedForSleep)
        XCTAssertEqual(sleeping.action, .release)

        var lockSettings = enabled()
        lockSettings.pauseOnScreenLock = true
        let locked = AirPodsHighStereoPolicy.evaluate(
            preferences: lockSettings, headset: nil, isScreenLocked: true, hasWiredHeadset: true
        )
        XCTAssertEqual(locked.state, .pausedForLock)
        XCTAssertEqual(locked.action, .release)

        let btOverridesWired = AirPodsHighStereoPolicy.evaluate(
            preferences: enabled(), headset: headset(), hasWiredHeadset: true
        )
        XCTAssertEqual(btOverridesWired.state, .preparing)
        XCTAssertEqual(btOverridesWired.action, .engage)
    }

    func testPlaybackMustStopBeforeRequestingHighStereo() {
        let playing = AirPodsHighStereoPolicy.evaluate(preferences: enabled(), headset: headset(playing: true))
        XCTAssertEqual(playing.state, .waitingForPlayback)
        XCTAssertEqual(playing.action, .wait)
        let stopped = AirPodsHighStereoPolicy.evaluate(preferences: enabled(), headset: headset())
        XCTAssertEqual(stopped.action, .engage)
        let entered = AirPodsHighStereoPolicy.evaluate(
            preferences: enabled(), headset: headset(playing: true, handsFree: true),
            requestedHighStereo: true, micReady: true
        )
        XCTAssertEqual(entered.state, .highStereo(micReady: true))
        XCTAssertEqual(entered.action, .wait)
    }

    func testFallbackStatesRequireTheExistingMicProfileToEnd() {
        for (rate, state) in [(24_000.0, AirPodsHighStereoState.lowStereo), (16_000, .mono)] {
            let decision = AirPodsHighStereoPolicy.evaluate(
                preferences: enabled(), headset: headset(handsFree: true, rate: rate)
            )
            XCTAssertEqual(decision.state, state)
            XCTAssertEqual(decision.action, .wait)
        }
        let audioAlreadyUsingMic = AirPodsHighStereoPolicy.evaluate(
            preferences: enabled(), headset: headset(handsFree: true)
        )
        XCTAssertEqual(audioAlreadyUsingMic.state, .waitingForMic)
        XCTAssertEqual(audioAlreadyUsingMic.action, .wait)
    }

    func testHIDNamesAndAutomaticRecovery() throws {
        let devices: [AirPodsHIDDevice] = [
            .init(name: " 妙控键盘 ", transport: "Bluetooth", usagePage: 1, usage: 6),
            .init(name: "妙控键盘", transport: "Bluetooth", usagePage: 1, usage: 7),
            .init(name: "妙控板", transport: "Bluetooth Low Energy", usagePage: 13, usage: 5),
            .init(name: "手柄", transport: "Bluetooth", usagePage: 1, usage: 5),
            .init(name: "有线鼠标", transport: "USB", usagePage: 1, usage: 2),
            .init(name: "耳机媒体键", transport: "Bluetooth", usagePage: 12, usage: 1),
            .init(name: nil, transport: "Bluetooth", usagePage: 1, usage: 2)
        ]
        let names = AirPodsHighStereoPolicy.bluetoothHIDNames(from: devices)
        XCTAssertEqual(names, ["妙控键盘", "妙控板", "手柄"])
        let blocked = AirPodsHighStereoPolicy.evaluate(preferences: enabled(), headset: headset(allowed: false),
                                                       bluetoothHIDNames: names, requestedHighStereo: true)
        XCTAssertEqual(blocked.state, .blockedByBluetoothHID(names))
        XCTAssertEqual(blocked.action, .release)
        XCTAssertTrue(try XCTUnwrap(blocked.state.detail).contains("妙控键盘、妙控板、手柄"))

        let unblocked = AirPodsHighStereoPolicy.evaluate(preferences: enabled(), headset: headset(),
                                                         bluetoothHIDNames: names)
        XCTAssertEqual(unblocked.action, .engage)
    }

    func testIdlePauseAndPlaybackDeferral() {
        var settings = enabled()
        let active = AirPodsHighStereoPolicy.evaluate(
            preferences: settings, headset: headset(playing: true, handsFree: true),
            idleSeconds: 600, requestedHighStereo: true
        )
        XCTAssertEqual(active.state, .highStereo(micReady: false))
        let stopped = AirPodsHighStereoPolicy.evaluate(
            preferences: settings, headset: headset(handsFree: true),
            idleSeconds: 600, requestedHighStereo: true
        )
        XCTAssertEqual(stopped.state, .pausedForIdle)
        XCTAssertEqual(stopped.action, .release)

        settings.keepActiveWhilePlaying = false
        XCTAssertEqual(AirPodsHighStereoPolicy.evaluate(
            preferences: settings, headset: headset(playing: true), idleSeconds: 600
        ).state, .pausedForIdle)
        settings.idlePauseMinutes = 0
        XCTAssertEqual(AirPodsHighStereoPolicy.evaluate(
            preferences: settings, headset: headset(), idleSeconds: 3_600
        ).action, .engage)
        settings.idlePauseMinutes = 5
        XCTAssertEqual(AirPodsHighStereoPolicy.evaluate(
            preferences: settings, headset: headset(), idleSeconds: 1
        ).action, .engage)
    }

    func testSleepScreenLockAndReconnect() {
        var settings = enabled()
        XCTAssertEqual(AirPodsHighStereoPolicy.evaluate(preferences: settings, headset: headset(), isSleeping: true).state,
                       .pausedForSleep)
        settings.pauseOnSleep = false
        XCTAssertEqual(AirPodsHighStereoPolicy.evaluate(preferences: settings, headset: headset(), isSleeping: true).action,
                       .release)
        XCTAssertEqual(AirPodsHighStereoPolicy.evaluate(preferences: settings, headset: headset(), isScreenLocked: true).action,
                       .engage)
        settings.pauseOnScreenLock = true
        XCTAssertEqual(AirPodsHighStereoPolicy.evaluate(preferences: settings, headset: headset(), isScreenLocked: true).state,
                       .pausedForLock)
        XCTAssertEqual(AirPodsHighStereoPolicy.evaluate(preferences: settings, headset: headset(),
                                                        reconnectRequiresManualStart: true).action, .engage)
        settings.autoEnableOnConnect = false
        XCTAssertEqual(AirPodsHighStereoPolicy.evaluate(preferences: settings, headset: headset(),
                                                        reconnectRequiresManualStart: true).state, .awaitingReconnect)
    }

    func testUnnormalizedIdleMinutesCannotTrapOrSkewPolicy() {
        var settings = enabled()
        settings.idlePauseMinutes = Int.max
        // Normalized to the 10-minute default: 0s idle still engages...
        XCTAssertEqual(
            AirPodsHighStereoPolicy.evaluate(preferences: settings, headset: headset(), idleSeconds: 0).action,
            .engage
        )
        // ...and 600s idle pauses (no Int.max * 60 trap).
        settings.keepActiveWhilePlaying = false
        XCTAssertEqual(
            AirPodsHighStereoPolicy.evaluate(preferences: settings, headset: headset(), idleSeconds: 600).state,
            .pausedForIdle
        )
    }

    func testHighStereoThresholdBoundaryAndZeroRate() {
        let atThreshold = AirPodsHighStereoPolicy.evaluate(
            preferences: enabled(),
            headset: headset(handsFree: true, rate: AirPodsHighStereoPolicy.highStereoMinSampleRate),
            requestedHighStereo: true, micReady: true
        )
        XCTAssertEqual(atThreshold.state, .highStereo(micReady: true))
        let zeroRate = AirPodsHighStereoPolicy.evaluate(
            preferences: enabled(), headset: headset(handsFree: true, rate: 0),
            requestedHighStereo: true
        )
        XCTAssertEqual(zeroRate.state, .preparing)
        XCTAssertEqual(zeroRate.action, .wait)
    }

    func testVolumeSnapshotsPreserveStereoBalanceAndClampInvalidLevels() {
        let original = AirPodsStereoVolume(left: 0.42, right: 0.35)
        XCTAssertEqual(original.left, 0.42)
        XCTAssertEqual(original.right, 0.35)
        XCTAssertEqual(original.peak, 0.42)
        XCTAssertEqual(AirPodsStereoVolume(left: -0.5, right: 1.5), .init(left: 0, right: 1))
        XCTAssertEqual(AirPodsStereoVolume(left: .nan, right: .infinity), .init(centered: 0))
        XCTAssertEqual(AirPodsStereoVolume(centered: 0.25), .init(left: 0.25, right: 0.25))
    }

    func testLocalizedBadgesAndSampleRates() {
        XCTAssertEqual(AirPodsHighStereoState.off.badge, "已关闭")
        XCTAssertEqual(AirPodsHighStereoState.unavailable.badge, "仅输入调度")
        XCTAssertEqual(AirPodsHighStereoState.noHeadset.badge, "未连接蓝牙耳机")
        XCTAssertFalse(AirPodsHighStereoState.noHeadset.badge.contains("未连接支持的耳机"))
        XCTAssertNotNil(AirPodsHighStereoState.noHeadset.detail)
        XCTAssertEqual(AirPodsHighStereoState.wiredHeadsetOnly.badge, "有线/USB 耳机")
        XCTAssertTrue(AirPodsHighStereoState.wiredHeadsetOnly.detail?.contains("无需蓝牙高清保护，仅支持麦克风切换") == true)
        XCTAssertEqual(AirPodsHighStereoState.highStereo(micReady: false).badge, "48 kHz 高清立体声")
        XCTAssertEqual(AirPodsHighStereoState.highStereo(micReady: true).badge, "麦克风就绪")
        XCTAssertEqual(AirPodsHighStereoState.blockedByBluetoothHID([]).badge, "受蓝牙键鼠限制")
        XCTAssertEqual(AirPodsHighStereoState.sampleRateLabel(48_000), "48 kHz")
        XCTAssertEqual(AirPodsHighStereoState.sampleRateLabel(44_100), "44.1 kHz")
        XCTAssertNil(AirPodsHighStereoState.sampleRateLabel(0))
        XCTAssertNil(AirPodsHighStereoState.sampleRateLabel(.nan))
    }

    private func enabled() -> AirPodsHighStereoPreferences {
        var settings = AirPodsHighStereoPreferences()
        settings.isEnabled = true
        return settings
    }

    private func headset(allowed: Bool = true, playing: Bool = false, handsFree: Bool = false, rate: Double = 48_000)
        -> AirPodsHighStereoPolicy.Headset {
        .init(formatAllowed: allowed, isPlaying: playing, isInHandsFreeProfile: handsFree, sampleRate: rate)
    }
}
