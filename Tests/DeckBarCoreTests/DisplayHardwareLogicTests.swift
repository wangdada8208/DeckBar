import XCTest

@testable import DeckBarCore

final class DisplayHardwareLogicTests: XCTestCase {
    func testAudioCapabilityRejectsSpeakerlessDisplayEvenWhenDDCReportsVolume() {
        let supported = DisplayAudioCapabilityMatcher.supportsVolumeControl(
            displayName: "Speakerless Office Monitor",
            isBuiltIn: false,
            ddcSpeakerVolumeMaximum: 100,
            audioOutputDevices: []
        )
        XCTAssertFalse(supported)
    }

    func testAudioCapabilityRejectsMissingOrZeroMaximumEvenWithMatchingAudioDevice() {
        let devices = [DisplayAudioOutputDevice(name: "DELL U2723QE", transport: .displayPort, outputChannelCount: 2)]
        XCTAssertFalse(
            DisplayAudioCapabilityMatcher.supportsVolumeControl(
                displayName: "DELL U2723QE",
                isBuiltIn: false,
                ddcSpeakerVolumeMaximum: nil,
                audioOutputDevices: devices
            ))
        XCTAssertFalse(
            DisplayAudioCapabilityMatcher.supportsVolumeControl(
                displayName: "DELL U2723QE",
                isBuiltIn: false,
                ddcSpeakerVolumeMaximum: 0,
                audioOutputDevices: devices
            ))
    }

    func testAudioCapabilityAcceptsExactAndContainedHDMIOrDisplayPortNames() {
        let exact = DisplayAudioOutputDevice(name: "DELL U2723QE", transport: .displayPort, outputChannelCount: 2)
        XCTAssertEqual(
            DisplayAudioCapabilityMatcher.matchingAudioOutput(
                displayName: "DELL U2723QE",
                audioOutputDevices: [exact]
            ), exact)

        let contained = DisplayAudioOutputDevice(
            name: "LG UltraFine HDMI Audio", transport: .hdmi, outputChannelCount: 2)
        XCTAssertEqual(
            DisplayAudioCapabilityMatcher.matchingAudioOutput(
                displayName: "LG UltraFine",
                audioOutputDevices: [contained]
            ), contained)
    }

    func testAudioCapabilityCanUseSingleCorrespondingDigitalVideoAudioOutput() {
        let output = DisplayAudioOutputDevice(name: "HDMI", transport: .hdmi, outputChannelCount: 2)
        XCTAssertTrue(
            DisplayAudioCapabilityMatcher.supportsVolumeControl(
                displayName: "External Monitor",
                isBuiltIn: false,
                ddcSpeakerVolumeMaximum: 100,
                audioOutputDevices: [output]
            ))
        XCTAssertFalse(
            DisplayAudioCapabilityMatcher.supportsVolumeControl(
                displayName: "External Monitor",
                isBuiltIn: false,
                ddcSpeakerVolumeMaximum: 100,
                audioOutputDevices: [output],
                allowsUnnamedSingleDeviceFallback: false
            ))
    }

    func testUSBOutputRequiresANameMatchInsteadOfSingleDeviceFallback() {
        let headset = DisplayAudioOutputDevice(name: "USB Headset", transport: .usb, outputChannelCount: 2)
        XCTAssertFalse(
            DisplayAudioCapabilityMatcher.supportsVolumeControl(
                displayName: "External Monitor",
                isBuiltIn: false,
                ddcSpeakerVolumeMaximum: 100,
                audioOutputDevices: [headset]
            ))

        let usbDisplay = DisplayAudioOutputDevice(
            name: "External Monitor USB Audio", transport: .usb, outputChannelCount: 2)
        XCTAssertTrue(
            DisplayAudioCapabilityMatcher.supportsVolumeControl(
                displayName: "External Monitor",
                isBuiltIn: false,
                ddcSpeakerVolumeMaximum: 100,
                audioOutputDevices: [usbDisplay]
            ))
    }

    func testAudioCapabilityRequiresOutputChannelsAndNeverAppliesToBuiltInDisplay() {
        let noChannels = DisplayAudioOutputDevice(name: "DELL U2723QE", transport: .hdmi, outputChannelCount: 0)
        XCTAssertFalse(
            DisplayAudioCapabilityMatcher.supportsVolumeControl(
                displayName: "DELL U2723QE",
                isBuiltIn: false,
                ddcSpeakerVolumeMaximum: 100,
                audioOutputDevices: [noChannels]
            ))

        let builtInAudio = DisplayAudioOutputDevice(name: "Built-in Display", transport: .hdmi, outputChannelCount: 2)
        XCTAssertFalse(
            DisplayAudioCapabilityMatcher.supportsVolumeControl(
                displayName: "Built-in Display",
                isBuiltIn: true,
                ddcSpeakerVolumeMaximum: 100,
                audioOutputDevices: [builtInAudio]
            ))
    }

    func testSoftwareDimmingReachesPureBlackAtZero() {
        let plan = DisplayDimmingCurve.plan(for: .zero, mode: .softwareDimming)
        XCTAssertNil(plan.hardwareLevel)
        XCTAssertEqual(plan.overlayAlpha, .one)

        let half = DisplayDimmingCurve.plan(for: NormalizedLevel(0.5), mode: .softwareDimming)
        XCTAssertEqual(half.overlayAlpha.value, 0.5, accuracy: 0.0001)
    }

    func testDDCHardwareUsesHardwareOnlyAboveFloor() {
        let full = DisplayDimmingCurve.plan(for: .one, mode: .ddcHardware)
        XCTAssertEqual(full.hardwareLevel, .one)
        XCTAssertEqual(full.overlayAlpha, .zero)

        let floor = DisplayDimmingCurve.plan(
            for: NormalizedLevel(DisplayDimmingCurve.ddcHardwareFloor), mode: .ddcHardware)
        XCTAssertEqual(floor.hardwareLevel, .zero)
        XCTAssertEqual(floor.overlayAlpha, .zero)
    }

    func testDDCHardwareAddsOverlayBelowFloorAndReachesPureBlackAtZero() {
        let midpoint = DisplayDimmingCurve.plan(for: NormalizedLevel(0.075), mode: .ddcHardware)
        XCTAssertEqual(midpoint.hardwareLevel, .zero)
        XCTAssertEqual(midpoint.overlayAlpha.value, 0.5, accuracy: 0.0001)

        let zero = DisplayDimmingCurve.plan(for: .zero, mode: .ddcHardware)
        XCTAssertEqual(zero.hardwareLevel, .zero)
        XCTAssertEqual(zero.overlayAlpha, .one)
    }

    func testDDCHardwareLevelInvertsBackToLogicalBrightnessAboveFloor() {
        XCTAssertEqual(DisplayDimmingCurve.logicalLevel(forHardwareLevel: .one, mode: .ddcHardware), .one)
        XCTAssertEqual(
            DisplayDimmingCurve.logicalLevel(forHardwareLevel: .zero, mode: .ddcHardware),
            NormalizedLevel(DisplayDimmingCurve.ddcHardwareFloor)
        )
        let midpoint = DisplayDimmingCurve.logicalLevel(forHardwareLevel: NormalizedLevel(0.5), mode: .ddcHardware)
        XCTAssertEqual(midpoint.value, 0.575, accuracy: 0.0001)
    }

    func testAppleNativeUsesHardwareLevelAndOnlyAddsBlackoutAtZero() {
        let normal = DisplayDimmingCurve.plan(for: NormalizedLevel(0.4), mode: .appleNative)
        XCTAssertEqual(normal.hardwareLevel, NormalizedLevel(0.4))
        XCTAssertEqual(normal.overlayAlpha, .zero)

        let zero = DisplayDimmingCurve.plan(for: .zero, mode: .appleNative)
        XCTAssertEqual(zero.hardwareLevel, .zero)
        XCTAssertEqual(zero.overlayAlpha, .one)
    }

    func testBuiltInPanelSavesOriginalBrightnessOnlyOnce() {
        let first = BuiltInPanelBrightnessPolicy.brightnessToSave(
            current: NormalizedLevel(0.8),
            alreadySaved: nil
        )
        XCTAssertEqual(first, NormalizedLevel(0.8))
        XCTAssertEqual(
            BuiltInPanelBrightnessPolicy.brightnessToSave(
                current: NormalizedLevel(0.2),
                alreadySaved: first
            ), first)
    }

    func testBuiltInPanelUsesFallbackWhenCurrentBrightnessIsAlreadyTooLow() {
        XCTAssertEqual(
            BuiltInPanelBrightnessPolicy.brightnessToSave(
                current: NormalizedLevel(0.02),
                alreadySaved: nil
            ), NormalizedLevel(0.5))
        XCTAssertEqual(BuiltInPanelBrightnessPolicy.suppressionHardwareBrightness, .zero)
    }

    func testBuiltInPanelRestoreNeverReturnsUnsafeNearZeroBrightness() {
        XCTAssertEqual(
            BuiltInPanelBrightnessPolicy.restoreBrightness(saved: NormalizedLevel(0.8)), NormalizedLevel(0.8))
        XCTAssertEqual(
            BuiltInPanelBrightnessPolicy.restoreBrightness(saved: NormalizedLevel(0.1)), NormalizedLevel(0.35))
        XCTAssertEqual(BuiltInPanelBrightnessPolicy.restoreBrightness(saved: nil), NormalizedLevel(0.5))
    }
}
