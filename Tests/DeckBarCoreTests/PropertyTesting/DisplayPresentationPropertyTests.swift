import DeckBarCore
import Foundation
import XCTest

#if os(macOS)
import Observation
#endif

final class DisplayPresentationPropertyTests: XCTestCase, @unchecked Sendable {
    // v0.2.0 4c9c7c5: DDC support alone enabled volume on monitors without speakers.
    func testVolumeRequiresEligibleAudioOutputAndDDCRange() {
        assertProperty(
            generator: {
                ($0.string(), $0.bool(), $0.bool(), $0.int(-2...8), $0.int(0...4))
            },
            shrink: { input in
                PropertyShrink.string(input.0).map { ($0, input.1, input.2, input.3, input.4) }
                    + PropertyShrink.int(input.3).map { (input.0, input.1, input.2, $0, input.4) }
            },
            check: { (suffix, builtIn, hasDDC, channels, transportIndex) in
                let transports: [DisplayAudioTransport] = [.hdmi, .displayPort, .thunderbolt, .usb, .other]
                let name = "Monitor\(suffix)"
                let output = DisplayAudioOutputDevice(
                    name: name.uppercased(), transport: transports[transportIndex],
                    outputChannelCount: channels)
                let supported = DisplayAudioCapabilityMatcher.supportsVolumeControl(
                    displayName: name, isBuiltIn: builtIn, ddcSpeakerVolumeMaximum: hasDDC ? 100 : 0,
                    audioOutputDevices: [output]
                )
                return supported == (!builtIn && hasDDC && channels > 0 && transportIndex < 4)
            }
        )
    }

    // v0.2.0 4c9c7c5: invalid DDC volume readings could exceed the device's advertised range.
    func testVolumeConversionClampsAndRoundTripsWithinQuantization() {
        assertProperty(
            generator: { ($0.int(0...65535), $0.int(0...65535)) },
            shrink: { value in
                PropertyShrink.int(value.0).map { ($0, value.1) }
                    + PropertyShrink.int(value.1).map { (value.0, $0) }
            },
            check: { raw, maximum in
                let maxVCP = UInt16(maximum)
                let level = VCPValueConverter.normalizedLevel(for: UInt16(raw), maximum: maxVCP)
                return (0...1).contains(level.value)
                    && VCPValueConverter.vcpValue(for: level, maximum: maxVCP) == UInt16(min(raw, maximum))
            }
        )
    }

    // v0.2.0 4c9c7c5: software/external dimming stopped before black and panel restore could lose brightness.
    func testDimmingGoesBlackAndRestorePreservesFirstSavedLevel() {
        assertProperty(
            generator: { ($0.edgeDouble(-2...2), $0.int(0...2)) },
            shrink: { input in
                PropertyShrink.double(input.0).map { ($0, input.1) }
                    + PropertyShrink.int(input.1).map { (input.0, $0) }
            },
            check: { raw, modeIndex in
                let mode: DisplayControlMode = [.softwareDimming, .ddcHardware, .appleNative][modeIndex]
                let level = NormalizedLevel(raw)
                let plan = DisplayDimmingCurve.plan(for: level, mode: mode)
                let black = DisplayDimmingCurve.plan(for: .zero, mode: mode)
                let saved = BuiltInPanelBrightnessPolicy.brightnessToSave(current: level, alreadySaved: nil)
                return black.overlayAlpha == .one && (black.hardwareLevel == nil || black.hardwareLevel == .zero)
                    && (level != .zero || plan == black)
                    && (mode != .ddcHardware || plan.hardwareLevel == .zero || plan.overlayAlpha == .zero)
                    && BuiltInPanelBrightnessPolicy.suppressionHardwareBrightness == .zero
                    && saved.value == (level.value > 0.05 ? level.value : 0.5)
                    && BuiltInPanelBrightnessPolicy.brightnessToSave(current: .zero, alreadySaved: saved) == saved
                    && BuiltInPanelBrightnessPolicy.restoreBrightness(saved: saved).value == max(0.35, saved.value)
            }
        )
    }

    // v0.2.0 4c9c7c5: display sleep could race the popover close or lack its hardware fallback.
    func testDisplaySleepPlannerPreservesOrderUnderRepeatedRequests() {
        assertProperty(
            generator: { $0.array(1...12) { $0.bool() } }, shrink: PropertyShrink.array,
            check: { successes in
                let attempts = successes.map { primarySucceeds in
                    DisplaySleepSequencePlanner.hardwareMethodOrder.prefix(primarySucceeds ? 1 : 2)
                }
                return DisplaySleepSequencePlanner.userInterfacePreamble == [.closePopover, .waitForPointerRelease]
                    && DisplaySleepSequencePlanner.pointerReleaseSettlingNanoseconds == 350_000_000
                    && zip(successes, attempts).allSatisfy { succeeds, attempt in
                        Array(attempt)
                            == (succeeds
                                ? [.pmsetDisplaySleepNow] : [.pmsetDisplaySleepNow, .ioDisplayWranglerIdleFallback])
                    }
            }
        )
    }

    // v0.2.0 4c9c7c5 and v0.4.0 b76ba0b/1c28959: changing values and separators widened the menu title.
    // v0.5.0 538e200: compact network formatting must keep its output at SI boundaries.
    func testMenuMetricsRemainOrderedBoundedAndFitReference() {
        assertProperty(
            generator: { rng in
                rng.array(4...4) { $0.edgeDouble(-1e100...1e100) }
                    + [
                        Double(rng.choose([0, 999, 1_000, 9_950, 999_500, 1_000_000_000_000, 9_000_000_000_000_000])),
                        Double(rng.int(0...31))
                    ]
            },
            shrink: { values in
                values.indices.flatMap { index in
                    PropertyShrink.double(values[index]).map { value in
                        var reduced = values
                        reduced[index] = index >= 4 ? value.rounded(.down) : value
                        return reduced
                    }
                }
            },
            check: { values in
                let bytes = UInt64(values[4])
                let metrics = Set(
                    MenuBarMetric.allCases.enumerated().compactMap { index, metric in
                        Int(values[5]) & (1 << index) == 0 ? nil : metric
                    })
                let input = MenuBarSummaryInput(
                    cpuFraction: values[0], networkDownBytesPerSecond: bytes,
                    memoryFraction: values[1], temperatureCelsius: values[2],
                    quotaRemainingPercent: values[3])
                let text = MenuBarSummaryFormatter.text(input: input, enabledMetrics: metrics)
                let singles = MenuBarMetric.allCases.filter(metrics.contains).map {
                    MenuBarSummaryFormatter.text(input: input, enabledMetrics: [$0])
                }.filter { !$0.isEmpty }
                func percent(_ value: Double, scale: Double) -> Int {
                    guard value.isFinite else { return 0 }
                    return Int((max(0, min(value, 100 / scale)) * scale).rounded())
                }
                let expected = [
                    "CPU \(percent(values[0], scale: 100))%",
                    "↓\(MenuBarSummaryFormatter.compactNetworkRate(bytes))",
                    "MEM \(percent(values[1], scale: 100))%",
                    values[2].isFinite ? "\(Int(max(0, min(999, values[2])).rounded()))°" : "",
                    "AI \(percent(values[3], scale: 1))%"
                ]
                return text == singles.joined(separator: " ")
                    && text.count <= MenuBarSummaryFormatter.referenceText(enabledMetrics: metrics).count
                    && zip(MenuBarMetric.allCases, expected).allSatisfy { metric, expected in
                        MenuBarSummaryFormatter.text(input: input, enabledMetrics: [metric]) == expected
                    }
                    && MenuBarSummaryFormatter.compactNetworkRate(bytes).count <= 4
                    && MenuBarSummaryFormatter.compactNetworkRate(.max) == "999T"
            }
        )
    }

    // v0.5.0 2cbd222: drag bursts queued every brightness write and delayed the trailing value.
    @MainActor
    func testBrightnessBurstWritesOnlyFirstAndFinalValues() async {
        await assertAsyncProperty(
            generator: { $0.array(2...40) { $0.int(0...100) } },
            shrink: { PropertyShrink.array($0).filter { $0.count >= 2 } },
            check: { levels in
                let writer = LatestValueWriter<DisplayID, Int>()
                let started = AsyncStream<Void>.makeStream()
                let release = AsyncStream<Void>.makeStream()
                let key = DisplayID(1)
                var written: [Int] = []
                let write: @MainActor (DisplayID, Int) async -> Bool = { _, level in
                    written.append(level)
                    if written.count == 1 {
                        started.continuation.finish()
                        var iterator = release.stream.makeAsyncIterator()
                        _ = await iterator.next()
                    }
                    return true
                }
                writer.submit(levels[0], for: key, write: write)
                var iterator = started.stream.makeAsyncIterator()
                _ = await iterator.next()
                for level in levels.dropFirst() {
                    writer.submit(level, for: key, write: write)
                }
                release.continuation.finish()
                await writer.waitUntilIdle()
                return written == (levels.first == levels.last ? [levels[0]] : [levels[0], levels[levels.count - 1]])
            }
        )
    }

    // v0.5.0 2cbd222: telemetry updates unnecessarily invalidated display cards and unchanged menu text.
    @MainActor
    func testEqualPresentationHasNoChangeSignature() async {
        assertProperty(
            generator: { $0.array(1...12) { $0.int(0...100) } },
            shrink: { PropertyShrink.array($0).filter { !$0.isEmpty } },
            check: { levels in
                let displays = DisplayPresentationList()
                let title = MenuBarTitle()
                let items = levels.enumerated().map { index, level in
                    DisplayItem(
                        id: DisplayID(UInt32(index)), name: "Screen \(index)", isBuiltIn: index == 0, isOnline: true,
                        controlMode: .appleNative, brightness: .init(Double(level) / 100), volume: nil, isMuted: false)
                }
                displays.apply(items)
                let cards = displays.cards
                let text = MenuBarSummaryFormatter.text(
                    input: .init(cpuFraction: Double(levels[0]) / 100),
                    enabledMetrics: [.cpu])
                guard title.apply(text) else { return false }
                #if os(macOS)
                let changes = PresentationChangeFlag()
                withObservationTracking {
                    _ = displays.cards.map(\.item)
                    _ = title.text
                } onChange: {
                    changes.record()
                }
                #endif
                displays.apply(items)
                let changed = title.apply(text)
                #if os(macOS)
                guard !changes.changed else { return false }
                #endif
                return !changed && zip(cards, displays.cards).allSatisfy { $0 === $1 }
                    && cards.count == displays.cards.count
            }
        )
    }
}

#if os(macOS)
private final class PresentationChangeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var changed: Bool { lock.withLock { value } }
    func record() { lock.withLock { value = true } }
}
#endif
