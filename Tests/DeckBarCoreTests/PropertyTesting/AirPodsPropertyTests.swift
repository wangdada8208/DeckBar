import DeckBarCore
import XCTest

final class AirPodsPropertyTests: XCTestCase {
    // v0.8.0 e78f97e: engaging HFP during playback risks a 24 kHz fallback.
    func testAirPodsWaitsForPlaybackAndDistinguishesHFPQuality() {
        assertProperty(
            generator: { rng -> (Double, Bool, Bool) in
                (
                    rng.choose([8_000, 16_050, 16_051, 24_000, 47_949, 47_950, 48_000]),
                    rng.bool(), rng.bool()
                )
            },
            shrink: { input in
                input.0 == 24_000 ? [] : [(24_000, input.1, input.2)]
            },
            check: { sampleRate, requested, micReady in
                var preferences = AirPodsHighStereoPreferences()
                preferences.isEnabled = true
                var headset = AirPodsHighStereoPolicy.Headset(
                    formatAllowed: true, isPlaying: true,
                    isInHandsFreeProfile: false, sampleRate: sampleRate)
                let playing = AirPodsHighStereoPolicy.evaluate(preferences: preferences, headset: headset)
                headset.isPlaying = false
                let stopped = AirPodsHighStereoPolicy.evaluate(preferences: preferences, headset: headset)
                headset.isInHandsFreeProfile = true
                let handsFree = AirPodsHighStereoPolicy.evaluate(
                    preferences: preferences, headset: headset,
                    requestedHighStereo: requested, micReady: micReady)
                let quality: AirPodsHighStereoState
                switch sampleRate {
                case ...16_050: quality = .mono
                case 47_950...: quality = requested ? .highStereo(micReady: micReady) : .waitingForMic
                default: quality = .lowStereo
                }
                return playing.state == .waitingForPlayback && playing.action == .wait
                    && stopped.state == .preparing && stopped.action == .engage
                    && handsFree.state == quality && handsFree.action == .wait
            }
        )
    }

    // v0.8.0 e78f97e/851af84: an unavailable headset format is a block with retry, even without identifiable HID names.
    func testAirPodsHIDBlockClearsWithoutForcedReconnect() {
        assertProperty(
            generator: { $0.array(0...14) { $0.int(0...8) } }, shrink: PropertyShrink.array,
            check: { devices in
                var preferences = AirPodsHighStereoPreferences()
                preferences.isEnabled = true
                let records = devices.map { device in
                    AirPodsHIDDevice(
                        name: " Device \(device) ", transport: device < 6 ? "Bluetooth Low Energy" : "USB",
                        usagePage: device.isMultiple(of: 2) ? 0x01 : 0x0D,
                        usage: device.isMultiple(of: 2) ? 2 : nil)
                }
                var expected: [String] = []
                for device in devices where device < 6 {
                    let name = "Device \(device)"
                    if !expected.contains(name) { expected.append(name) }
                }
                let names = AirPodsHighStereoPolicy.bluetoothHIDNames(from: records)
                var headset = AirPodsHighStereoPolicy.Headset(
                    formatAllowed: false, isPlaying: false,
                    isInHandsFreeProfile: false, sampleRate: 48_000)
                let blocked = AirPodsHighStereoPolicy.evaluate(
                    preferences: preferences, headset: headset, bluetoothHIDNames: names)
                headset.formatAllowed = true
                let recovered = AirPodsHighStereoPolicy.evaluate(preferences: preferences, headset: headset)
                return names == expected && blocked.state == .blockedByBluetoothHID(expected)
                    && blocked.action == .release
                    && recovered.state == .preparing && recovered.action == .engage
            }
        )
    }

    // v0.8.0 e78f97e/851af84: keep each channel independent and bound both snapshot values.
    func testAirPodsVolumeBoundsAndPreservesChannelOrder() {
        assertProperty(
            generator: { ($0.edgeDouble(-3...3), $0.edgeDouble(-3...3)) },
            shrink: { input in
                PropertyShrink.double(input.0).map { ($0, input.1) }
                    + PropertyShrink.double(input.1).map { (input.0, $0) }
            },
            check: { left, right in
                let stereo = AirPodsStereoVolume(left: Float(left), right: Float(right))
                let swapped = AirPodsStereoVolume(left: Float(right), right: Float(left))
                let centered = AirPodsStereoVolume(centered: Float(left))
                func expected(_ raw: Double) -> Float {
                    guard raw.isFinite, raw > 0 else { return 0 }
                    return raw >= 1 ? 1 : Float(raw)
                }
                return stereo.left == expected(left) && stereo.right == expected(right)
                    && stereo.left == swapped.right && stereo.right == swapped.left
                    && stereo.peak == max(expected(left), expected(right))
                    && centered.left == centered.right && centered.peak == expected(left)
            }
        )
    }

    // v0.8.0 e78f97e: sleep and screen lock pause activity, and active playback can defer idle pause.
    func testAirPodsPausePriorityAndPlaybackDeferral() {
        assertProperty(
            generator: { rng -> (Int, Int, Int) in
                (rng.choose([0, 5, 10, 30, 99]), rng.int(-2...2), rng.int(0...63))
            },
            shrink: { input in
                PropertyShrink.int(input.0).map { ($0, input.1, input.2) }
                    + PropertyShrink.int(input.1).map { (input.0, $0, input.2) }
                    + PropertyShrink.int(input.2).map { (input.0, input.1, $0) }
            },
            check: { rawMinutes, offset, flags in
                let minutes = [0, 5, 10, 30].contains(rawMinutes) ? rawMinutes : 10
                let sleep = flags & 1 != 0
                let locked = flags & 2 != 0
                let playing = flags & 4 != 0
                var preferences = AirPodsHighStereoPreferences()
                preferences.isEnabled = true
                preferences.idlePauseMinutes = rawMinutes
                preferences.keepActiveWhilePlaying = flags & 8 != 0
                preferences.pauseOnSleep = flags & 16 != 0
                preferences.pauseOnScreenLock = flags & 32 != 0
                let headset = AirPodsHighStereoPolicy.Headset(
                    formatAllowed: true, isPlaying: playing,
                    isInHandsFreeProfile: false, sampleRate: 48_000)
                let decision = AirPodsHighStereoPolicy.evaluate(
                    preferences: preferences, headset: headset,
                    isSleeping: sleep, isScreenLocked: locked,
                    idleSeconds: Double(minutes * 60 + offset))
                if sleep {
                    return decision.action == .release
                        && decision.state == (preferences.pauseOnSleep ? .pausedForSleep : .preparing)
                }
                if locked && preferences.pauseOnScreenLock {
                    return decision.action == .release && decision.state == .pausedForLock
                }
                if minutes > 0 && offset >= 0 && !(playing && preferences.keepActiveWhilePlaying) {
                    return decision.action == .release && decision.state == .pausedForIdle
                }
                return playing
                    ? decision.action == .wait && decision.state == .waitingForPlayback
                    : decision.action == .engage && decision.state == .preparing
            }
        )
    }
}
