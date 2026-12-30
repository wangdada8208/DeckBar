import XCTest
@testable import DeckBarCore

final class MicrophoneInputRoutingTests: XCTestCase {
    private let mac = AudioInputDeviceDescriptor(id: 1, name: "MacBook Air", isBuiltIn: true, isHeadset: false)
    private let sony = AudioInputDeviceDescriptor(id: 2, name: "Sony", isBuiltIn: false, isHeadset: true)
    private let bose = AudioInputDeviceDescriptor(id: 3, name: "Bose", isBuiltIn: false, isHeadset: true)
    private let usbHeadset = AudioInputDeviceDescriptor(id: 4, name: "USB-C Headset", isBuiltIn: false, isHeadset: true)
    private let externalMic = AudioInputDeviceDescriptor(id: 5, name: "External Microphone", isBuiltIn: true, isHeadset: true)

    func testFollowSystemNeverWrites() {
        for current in [nil, mac.id, sony.id, usbHeadset.id, externalMic.id] {
            XCTAssertNil(MicrophoneInputRoutingMode.followSystem.target(
                currentDefaultInputID: current,
                availableInputs: [mac, sony, usbHeadset, externalMic],
                activeHeadsetOutput: "USB-C Headset"
            ))
        }
    }

    func testBuiltInRestoresAfterConnectAndIgnoresSelfNotification() {
        let mode = MicrophoneInputRoutingMode.preferBuiltIn
        XCTAssertEqual(mode.target(currentDefaultInputID: sony.id, availableInputs: [sony, mac]), mac.id)
        XCTAssertEqual(mode.target(currentDefaultInputID: externalMic.id, availableInputs: [externalMic, mac]), mac.id)
        XCTAssertNil(mode.target(currentDefaultInputID: mac.id, availableInputs: [sony, mac]))
        XCTAssertNil(mode.target(currentDefaultInputID: sony.id, availableInputs: [sony]))
    }

    func testHeadsetFollowsActiveOutputAcrossBluetoothUSBAndBuiltIn() {
        let mode = MicrophoneInputRoutingMode.preferHeadset
        // Bluetooth match by name
        XCTAssertEqual(mode.target(
            currentDefaultInputID: sony.id,
            availableInputs: [mac, sony, bose, usbHeadset, externalMic],
            activeHeadsetOutput: "BOSE"
        ), bose.id)
        // USB match by name
        XCTAssertEqual(mode.target(
            currentDefaultInputID: sony.id,
            availableInputs: [mac, sony, usbHeadset],
            activeHeadsetOutput: "usb-c headset"
        ), usbHeadset.id)
        // Built-in 3.5mm TRRS match by resolved output/input ID (even when names differ)
        XCTAssertEqual(mode.target(
            currentDefaultInputID: sony.id,
            availableInputs: [mac, sony, externalMic],
            activeHeadsetOutput: "External Headphones",
            activeHeadsetOutputID: externalMic.id
        ), externalMic.id)
        // Built-in 3.5mm TRS fallback marked as headset when jack is active and no distinct input exists
        let macAsActiveFallback = AudioInputDeviceDescriptor(id: 1, name: "MacBook Air", isBuiltIn: true, isHeadset: true)
        XCTAssertEqual(mode.target(
            currentDefaultInputID: sony.id,
            availableInputs: [sony, macAsActiveFallback],
            activeHeadsetOutput: "External Headphones",
            activeHeadsetOutputID: macAsActiveFallback.id
        ), macAsActiveFallback.id)
        // Keeps current headset when no active output matches
        XCTAssertNil(mode.target(currentDefaultInputID: bose.id, availableInputs: [mac, sony, bose]))
        // Picks first headset when current is built-in
        XCTAssertEqual(mode.target(currentDefaultInputID: mac.id, availableInputs: [mac, sony]), sony.id)
        XCTAssertEqual(mode.target(currentDefaultInputID: mac.id, availableInputs: [mac, usbHeadset]), usbHeadset.id)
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
                XCTAssertTrue(AirPodsHighStereoPolicy.isHeadset(name: name, isBluetooth: true, hasInput: input, hasOutput: !input))
                XCTAssertEqual(
                    AirPodsHighStereoPolicy.classifyHeadset(.init(
                        name: name, transport: .bluetooth, hasInput: input, hasOutput: !input
                    )),
                    .bluetooth
                )
            }
        }
        XCTAssertFalse(AirPodsHighStereoPolicy.isHeadset(name: "Speaker", isBluetooth: true, hasInput: false, hasOutput: true))
        XCTAssertFalse(AirPodsHighStereoPolicy.isHeadset(name: "USB", isBluetooth: false, hasInput: true, hasOutput: true))
        XCTAssertFalse(AirPodsHighStereoPolicy.isHeadset(name: "X12", isBluetooth: true, hasInput: false, hasOutput: false))
    }

    func testWiredAndUSBHeadsetsAreClassified() {
        // Built-in 3.5mm headphone data source ('hdpn')
        XCTAssertEqual(AirPodsHighStereoPolicy.classifyHeadset(.init(
            name: "Built-in Output",
            transport: .builtIn,
            hasInput: false,
            hasOutput: true,
            outputDataSourceID: AirPodsHighStereoPolicy.headphonesDataSourceID,
            jackIsConnected: true
        )), .wired)
        // Built-in 3.5mm with localized headphone data source name
        XCTAssertEqual(AirPodsHighStereoPolicy.classifyHeadset(.init(
            name: "Built-in Output",
            transport: .builtIn,
            hasInput: false,
            hasOutput: true,
            outputDataSourceName: "外置耳机"
        )), .wired)
        // Built-in 3.5mm External Headphones with jack connected
        XCTAssertEqual(AirPodsHighStereoPolicy.classifyHeadset(.init(
            name: "External Headphones",
            transport: .builtIn,
            hasInput: false,
            hasOutput: true,
            jackIsConnected: true
        )), .wired)
        // Built-in 3.5mm External Microphone ('emic')
        XCTAssertEqual(AirPodsHighStereoPolicy.classifyHeadset(.init(
            name: "External Microphone",
            transport: .builtIn,
            hasInput: true,
            hasOutput: false,
            inputDataSourceID: AirPodsHighStereoPolicy.externalMicDataSourceID,
            jackIsConnected: true
        )), .wired)
        // USB-C / USB duplex headsets
        for name in ["Apple EarPods USB-C", "USB-C Headset", "HyperX Cloud II", "Logitech G Pro X", "有线耳机"] {
            XCTAssertEqual(AirPodsHighStereoPolicy.classifyHeadset(.init(
                name: name,
                transport: .usb,
                hasInput: true,
                hasOutput: true
            )), .wired, "Expected USB headset for \(name)")
        }
        // USB-C output-only headphones
        for name in ["EarPods", "USB-C Headphones", "Sony MDR-ZX110"] {
            XCTAssertEqual(AirPodsHighStereoPolicy.classifyHeadset(.init(
                name: name,
                transport: .usb,
                hasInput: false,
                hasOutput: true
            )), .wired, "Expected USB output-only headphone for \(name)")
        }
    }

    func testNonHeadsetDevicesAreExcluded() {
        let excludedCandidates: [AudioDeviceCandidate] = [
            // Speakers & HomePod
            .init(name: "Bluetooth Speaker", transport: .bluetooth, hasInput: false, hasOutput: true),
            .init(name: "HomePod mini", transport: .airPlay, hasInput: false, hasOutput: true),
            .init(name: "客厅音箱", transport: .bluetooth, hasInput: false, hasOutput: true),
            .init(name: "桌面扬声器", transport: .usb, hasInput: false, hasOutput: true),
            // Built-in speakers ('ispk') and internal mic ('imic')
            .init(
                name: "MacBook Pro Speakers",
                transport: .builtIn,
                hasInput: false,
                hasOutput: true,
                outputDataSourceID: AirPodsHighStereoPolicy.internalSpeakersDataSourceID
            ),
            .init(
                name: "Built-in Output",
                transport: .builtIn,
                hasInput: false,
                hasOutput: true,
                outputDataSourceID: AirPodsHighStereoPolicy.internalSpeakersDataSourceID,
                jackIsConnected: true
            ),
            .init(
                name: "External Headphones",
                transport: .builtIn,
                hasInput: false,
                hasOutput: true,
                outputDataSourceID: AirPodsHighStereoPolicy.headphonesDataSourceID,
                jackIsConnected: false
            ),
            .init(
                name: "MacBook Pro Microphone",
                transport: .builtIn,
                hasInput: true,
                hasOutput: false,
                inputDataSourceID: AirPodsHighStereoPolicy.internalMicDataSourceID
            ),
            // Display / HDMI / DisplayPort / AirPlay
            .init(name: "Studio Display", transport: .usb, hasInput: true, hasOutput: true),
            .init(name: "LG HDR 4K", transport: .display, hasInput: false, hasOutput: true),
            .init(name: "HDMI Audio", transport: .display, hasInput: false, hasOutput: true),
            .init(name: "DisplayPort Output", transport: .usb, hasInput: false, hasOutput: true),
            .init(name: "External Monitor", transport: .usb, hasInput: false, hasOutput: true),
            .init(name: "Apple TV", transport: .airPlay, hasInput: false, hasOutput: true),
            // Aggregate / Virtual / Multi-Output
            .init(name: "Aggregate Device", transport: .aggregate, hasInput: true, hasOutput: true),
            .init(name: "Multi-Output Device", transport: .aggregate, hasInput: false, hasOutput: true),
            .init(name: "BlackHole 2ch", transport: .virtual, hasInput: true, hasOutput: true),
            .init(name: "Virtual Audio Cable", transport: .other, hasInput: true, hasOutput: true),
            // USB sound cards / audio interfaces
            .init(name: "USB Sound Card", transport: .usb, hasInput: true, hasOutput: true),
            .init(name: "Focusrite Scarlett 2i2", transport: .usb, hasInput: true, hasOutput: true),
            .init(name: "Universal Audio Interface", transport: .usb, hasInput: true, hasOutput: true),
            .init(name: "FiiO USB DAC", transport: .usb, hasInput: false, hasOutput: true),
            .init(name: "外置声卡", transport: .usb, hasInput: true, hasOutput: true),
            .init(name: "USB 音频接口", transport: .usb, hasInput: true, hasOutput: true),
            // Mic-only / no-output USB & other devices
            .init(name: "Blue Yeti", transport: .usb, hasInput: true, hasOutput: false),
            .init(name: "USB Microphone", transport: .usb, hasInput: true, hasOutput: false),
            .init(name: "Generic Output", transport: .usb, hasInput: false, hasOutput: true),
            .init(name: "No Streams", transport: .usb, hasInput: false, hasOutput: false)
        ]

        for candidate in excludedCandidates {
            XCTAssertNil(
                AirPodsHighStereoPolicy.classifyHeadset(candidate),
                "Expected exclusion for \(candidate.name) (\(candidate.transport.rawValue))"
            )
            XCTAssertFalse(AirPodsHighStereoPolicy.isHeadset(candidate))
        }
    }

    func testStandardHeadsetReleasesNativeFormatWithoutOverridingInput() {
        var preferences = AirPodsHighStereoPreferences()
        preferences.isEnabled = true
        let decision = AirPodsHighStereoPolicy.evaluate(preferences: preferences, headset: .init(
            formatAllowed: false, isPlaying: true, isInHandsFreeProfile: true, sampleRate: 16000, supportsHighStereo: false
        ))
        XCTAssertEqual(decision.state, .standardAudio)
        XCTAssertEqual(decision.action, .release)
        XCTAssertNil(MicrophoneInputRoutingMode.preferHeadset.target(currentDefaultInputID: sony.id, availableInputs: [mac, sony]))
    }
}
