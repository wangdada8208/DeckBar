import XCTest

@testable import DeckBarCore

final class MicrophoneInputRoutingTests: XCTestCase {
    private let mac = AudioInputDeviceDescriptor(id: 1, name: "MacBook Air", isBuiltIn: true, isBluetoothHeadset: false)
    private let sony = AudioInputDeviceDescriptor(id: 2, name: "Sony", isBuiltIn: false, isBluetoothHeadset: true)
    private let bose = AudioInputDeviceDescriptor(id: 3, name: "Bose", isBuiltIn: false, isBluetoothHeadset: true)

    func testFollowSystemNeverWrites() {
        for current in [nil, mac.id, sony.id] {
            XCTAssertNil(
                MicrophoneInputRoutingMode.followSystem.target(
                    currentDefaultInputID: current,
                    availableInputs: [mac, sony]))
        }
    }

    func testBuiltInRestoresAfterConnectAndIgnoresSelfNotification() {
        let mode = MicrophoneInputRoutingMode.preferBuiltIn
        XCTAssertEqual(mode.target(currentDefaultInputID: sony.id, availableInputs: [sony, mac]), mac.id)
        XCTAssertNil(mode.target(currentDefaultInputID: mac.id, availableInputs: [sony, mac]))
        XCTAssertNil(mode.target(currentDefaultInputID: sony.id, availableInputs: [sony]))
    }

    func testHeadsetFollowsActiveOutputThenKeepsCurrentHeadset() {
        let mode = MicrophoneInputRoutingMode.preferHeadset
        XCTAssertEqual(
            mode.target(
                currentDefaultInputID: sony.id, availableInputs: [mac, sony, bose],
                activeBluetoothOutput: "BOSE"), bose.id)
        XCTAssertNil(mode.target(currentDefaultInputID: bose.id, availableInputs: [mac, sony, bose]))
        XCTAssertEqual(mode.target(currentDefaultInputID: mac.id, availableInputs: [mac, sony]), sony.id)
    }

    func testHeadsetDisconnectFallsBackSafely() {
        let mode = MicrophoneInputRoutingMode.preferHeadset
        XCTAssertEqual(mode.target(currentDefaultInputID: sony.id, availableInputs: [mac]), mac.id)
        XCTAssertNil(mode.target(currentDefaultInputID: nil, availableInputs: []))
        XCTAssertNil(mode.target(currentDefaultInputID: mac.id, availableInputs: [mac]))
    }

    func testHeadsetDetectionUsesTransportAndStreams() {
        for name in ["AirPods", "Sony", "Bose", "Sennheiser", "Beats", "通用蓝牙耳机", "X12"] {
            for input in [true, false] {
                XCTAssertTrue(
                    AirPodsHighStereoPolicy.isHeadset(name: name, isBluetooth: true, hasInput: input, hasOutput: !input)
                )
            }
        }
        XCTAssertFalse(
            AirPodsHighStereoPolicy.isHeadset(name: "Speaker", isBluetooth: true, hasInput: false, hasOutput: true))
        XCTAssertFalse(
            AirPodsHighStereoPolicy.isHeadset(name: "USB", isBluetooth: false, hasInput: true, hasOutput: true))
        XCTAssertFalse(
            AirPodsHighStereoPolicy.isHeadset(name: "X12", isBluetooth: true, hasInput: false, hasOutput: false))
    }

    func testStandardHeadsetReleasesNativeFormatWithoutOverridingInput() {
        var preferences = AirPodsHighStereoPreferences()
        preferences.isEnabled = true
        let decision = AirPodsHighStereoPolicy.evaluate(
            preferences: preferences,
            headset: .init(
                formatAllowed: false, isPlaying: true, isInHandsFreeProfile: true, sampleRate: 16000,
                supportsHighStereo: false
            ))
        XCTAssertEqual(decision.state, .standardAudio)
        XCTAssertEqual(decision.action, .release)
        XCTAssertNil(
            MicrophoneInputRoutingMode.preferHeadset.target(
                currentDefaultInputID: sony.id, availableInputs: [mac, sony]))
    }
}
