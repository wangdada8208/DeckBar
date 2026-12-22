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
        XCTAssertFalse(DisplayAudioCapabilityMatcher.supportsVolumeControl(
            displayName: "DELL U2723QE",
            isBuiltIn: false,
            ddcSpeakerVolumeMaximum: nil,
            audioOutputDevices: devices
        ))
        XCTAssertFalse(DisplayAudioCapabilityMatcher.supportsVolumeControl(
            displayName: "DELL U2723QE",
            isBuiltIn: false,
            ddcSpeakerVolumeMaximum: 0,
            audioOutputDevices: devices
        ))
    }

    func testAudioCapabilityAcceptsExactAndContainedHDMIOrDisplayPortNames() {
        let exact = DisplayAudioOutputDevice(name: "DELL U2723QE", transport: .displayPort, outputChannelCount: 2)
        XCTAssertEqual(DisplayAudioCapabilityMatcher.matchingAudioOutput(
            displayName: "DELL U2723QE",
            audioOutputDevices: [exact]
        ), exact)

        let contained = DisplayAudioOutputDevice(name: "LG UltraFine HDMI Audio", transport: .hdmi, outputChannelCount: 2)
        XCTAssertEqual(DisplayAudioCapabilityMatcher.matchingAudioOutput(
            displayName: "LG UltraFine",
            audioOutputDevices: [contained]
        ), contained)
    }

    func testAudioCapabilityCanUseSingleCorrespondingDigitalVideoAudioOutput() {
        let output = DisplayAudioOutputDevice(name: "HDMI", transport: .hdmi, outputChannelCount: 2)
        XCTAssertTrue(DisplayAudioCapabilityMatcher.supportsVolumeControl(
            displayName: "External Monitor",
            isBuiltIn: false,
            ddcSpeakerVolumeMaximum: 100,
            audioOutputDevices: [output]
        ))
        XCTAssertFalse(DisplayAudioCapabilityMatcher.supportsVolumeControl(
            displayName: "External Monitor",
            isBuiltIn: false,
            ddcSpeakerVolumeMaximum: 100,
            audioOutputDevices: [output],
            allowsUnnamedSingleDeviceFallback: false
        ))
    }

    func testUSBOutputRequiresANameMatchInsteadOfSingleDeviceFallback() {
        let headset = DisplayAudioOutputDevice(name: "USB Headset", transport: .usb, outputChannelCount: 2)
        XCTAssertFalse(DisplayAudioCapabilityMatcher.supportsVolumeControl(
            displayName: "External Monitor",
            isBuiltIn: false,
            ddcSpeakerVolumeMaximum: 100,
            audioOutputDevices: [headset]
        ))

        let usbDisplay = DisplayAudioOutputDevice(name: "External Monitor USB Audio", transport: .usb, outputChannelCount: 2)
        XCTAssertTrue(DisplayAudioCapabilityMatcher.supportsVolumeControl(
            displayName: "External Monitor",
            isBuiltIn: false,
            ddcSpeakerVolumeMaximum: 100,
            audioOutputDevices: [usbDisplay]
        ))
    }

    func testAudioCapabilityRequiresOutputChannelsAndNeverAppliesToBuiltInDisplay() {
        let noChannels = DisplayAudioOutputDevice(name: "DELL U2723QE", transport: .hdmi, outputChannelCount: 0)
        XCTAssertFalse(DisplayAudioCapabilityMatcher.supportsVolumeControl(
            displayName: "DELL U2723QE",
            isBuiltIn: false,
            ddcSpeakerVolumeMaximum: 100,
            audioOutputDevices: [noChannels]
        ))

        let builtInAudio = DisplayAudioOutputDevice(name: "Built-in Display", transport: .hdmi, outputChannelCount: 2)
        XCTAssertFalse(DisplayAudioCapabilityMatcher.supportsVolumeControl(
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

        let floor = DisplayDimmingCurve.plan(for: NormalizedLevel(DisplayDimmingCurve.ddcHardwareFloor), mode: .ddcHardware)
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
        XCTAssertEqual(BuiltInPanelBrightnessPolicy.brightnessToSave(
            current: NormalizedLevel(0.2),
            alreadySaved: first
        ), first)
    }

    func testBuiltInPanelUsesFallbackWhenCurrentBrightnessIsAlreadyTooLow() {
        XCTAssertEqual(BuiltInPanelBrightnessPolicy.brightnessToSave(
            current: NormalizedLevel(0.02),
            alreadySaved: nil
        ), NormalizedLevel(0.5))
        XCTAssertEqual(BuiltInPanelBrightnessPolicy.suppressionHardwareBrightness, .zero)
    }

    func testBuiltInPanelRestoreNeverReturnsUnsafeNearZeroBrightness() {
        XCTAssertEqual(BuiltInPanelBrightnessPolicy.restoreBrightness(saved: NormalizedLevel(0.8)), NormalizedLevel(0.8))
        XCTAssertEqual(BuiltInPanelBrightnessPolicy.restoreBrightness(saved: NormalizedLevel(0.1)), NormalizedLevel(0.35))
        XCTAssertEqual(BuiltInPanelBrightnessPolicy.restoreBrightness(saved: nil), NormalizedLevel(0.5))
    }

    func testUnsupportedVCPCacheMarksUnsupportedReplyAndErrorAfterBrightnessSuccess() {
        let unsupportedReply = DDCVCPFeatureReply(
            result: .unsupportedVCPCode,
            vcpCode: VCPCode.speakerVolume.rawValue,
            featureType: .setParameter,
            maximumValue: 0,
            currentValue: 0
        )
        let validReply = DDCVCPFeatureReply(
            result: .noError,
            vcpCode: VCPCode.speakerVolume.rawValue,
            featureType: .setParameter,
            maximumValue: 100,
            currentValue: 50
        )

        XCTAssertTrue(DDCUnsupportedVCPCache.shouldMarkUnsupported(
            reply: unsupportedReply,
            errorOccurred: false,
            brightnessReadSucceeded: false
        ))
        XCTAssertTrue(DDCUnsupportedVCPCache.shouldMarkUnsupported(
            reply: nil,
            errorOccurred: true,
            brightnessReadSucceeded: true
        ))
        XCTAssertFalse(DDCUnsupportedVCPCache.shouldMarkUnsupported(
            reply: nil,
            errorOccurred: true,
            brightnessReadSucceeded: false
        ))
        XCTAssertFalse(DDCUnsupportedVCPCache.shouldMarkUnsupported(
            reply: validReply,
            errorOccurred: false,
            brightnessReadSucceeded: true
        ))
    }

    func testUnsupportedVCPCacheScopesPerDisplayAndClearsOnTopologyChange() {
        var cache = DDCUnsupportedVCPCache()
        let displayA = DisplayID(10)
        let displayB = DisplayID(20)

        cache.markUnsupported(.speakerVolume, for: displayA)
        XCTAssertTrue(cache.isUnsupported(.speakerVolume, for: displayA))
        XCTAssertFalse(cache.isUnsupported(.audioMute, for: displayA))
        XCTAssertFalse(cache.isUnsupported(.speakerVolume, for: displayB))

        // Unchanged topology preserves cached entries.
        cache.reconcileTopology(
            previousDisplayIDs: [displayA, displayB],
            currentDisplayIDs: [displayA, displayB]
        )
        XCTAssertTrue(cache.isUnsupported(.speakerVolume, for: displayA))

        // Pruning drops disconnected displays without clearing remaining ones.
        cache.prune(retaining: [displayA])
        XCTAssertTrue(cache.isUnsupported(.speakerVolume, for: displayA))
        cache.prune(retaining: [displayB])
        XCTAssertFalse(cache.isUnsupported(.speakerVolume, for: displayA))

        // Topology change clears all cached entries.
        cache.markUnsupported(.speakerVolume, for: displayA)
        cache.reconcileTopology(
            previousDisplayIDs: [displayA],
            currentDisplayIDs: [displayA, displayB]
        )
        XCTAssertFalse(cache.isUnsupported(.speakerVolume, for: displayA))
    }

    func testDDCServiceCacheScopedDropRetainsHealthyDisplaysWithoutGlobalReenumeration() {
        var cache = DDCServiceCache<Int>()
        var enumerateCount = 0
        var releasedHandles: [Int] = []
        var nextHandle = 100

        let enumerate: () -> [UInt32: Int] = {
            enumerateCount += 1
            let handleA = nextHandle
            let handleB = nextHandle + 1
            nextHandle += 10
            return [10: handleA, 20: handleB]
        }
        let release: (Int) -> Void = { releasedHandles.append($0) }

        // Cold start enumerates once for all displays.
        let handleA1 = cache.service(for: 10, enumerate: enumerate, release: release)
        let handleB1 = cache.service(for: 20, enumerate: enumerate, release: release)
        let handleMissing = cache.service(for: 30, enumerate: enumerate, release: release)
        XCTAssertEqual(handleA1, 100)
        XCTAssertEqual(handleB1, 101)
        XCTAssertNil(handleMissing)
        XCTAssertEqual(enumerateCount, 1)
        XCTAssertEqual(releasedHandles, [])

        // Dropping display 10 releases only handle 100 and keeps display 20 intact.
        cache.dropService(for: 10, release: release)
        XCTAssertEqual(releasedHandles, [100])
        XCTAssertTrue(cache.hasEnumerated)
        XCTAssertTrue(cache.needsRecovery(for: 10))
        XCTAssertFalse(cache.needsRecovery(for: 20))

        // Reading display 20 or non-DDC display 30 triggers zero re-enumerations.
        XCTAssertEqual(cache.service(for: 20, enumerate: enumerate, release: release), 101)
        XCTAssertNil(cache.service(for: 30, enumerate: enumerate, release: release))
        XCTAssertEqual(enumerateCount, 1)

        // Requesting recovery for dropped display 10 re-enumerates once, restores
        // display 10 with the fresh handle, preserves display 20's original handle,
        // and releases the newly enumerated duplicate for display 20.
        let handleA2 = cache.service(for: 10, enumerate: enumerate, release: release)
        XCTAssertEqual(handleA2, 110)
        XCTAssertEqual(enumerateCount, 2)
        XCTAssertFalse(cache.needsRecovery(for: 10))
        XCTAssertEqual(releasedHandles, [100, 111])
        XCTAssertEqual(cache.service(for: 20, enumerate: enumerate, release: release), 101)
        XCTAssertEqual(enumerateCount, 2)

        // Explicit topology invalidation releases all cached handles and forces a
        // full re-enumeration on next access.
        cache.invalidate(release: release)
        XCTAssertFalse(cache.hasEnumerated)
        XCTAssertEqual(Set(releasedHandles), [100, 111, 110, 101])

        let handleB3 = cache.service(for: 20, enumerate: enumerate, release: release)
        XCTAssertEqual(handleB3, 121)
        XCTAssertEqual(enumerateCount, 3)

        cache.releaseAll(release: release)
        XCTAssertTrue(cache.cachedDisplayIDs.isEmpty)
        XCTAssertEqual(Set(releasedHandles), [100, 111, 110, 101, 120, 121])
    }
}
