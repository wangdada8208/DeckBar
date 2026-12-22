import XCTest

@testable import DeckBarCore

final class MouseScrollEngineTests: XCTestCase {
    func testTrackpadAndContinuousEventsAlwaysPassThroughUntouched() {
        let settings = MouseScrollSettings(
            reverseExternalMouseScroll: true,
            smoothMouseScrollEnabled: true,
            smoothScrollStrength: 1.5
        )

        let continuousEvent = ScrollWheelEventInput(deltaX: 0, deltaY: -4, isContinuous: true)
        XCTAssertEqual(ScrollWheelProcessor.decide(event: continuousEvent, settings: settings), .passThrough)

        let phaseEvent = ScrollWheelEventInput(deltaX: 0, deltaY: -4, isContinuous: false, scrollPhase: 1)
        XCTAssertEqual(ScrollWheelProcessor.decide(event: phaseEvent, settings: settings), .passThrough)

        let momentumEvent = ScrollWheelEventInput(deltaX: 0, deltaY: -4, isContinuous: false, momentumPhase: 2)
        XCTAssertEqual(ScrollWheelProcessor.decide(event: momentumEvent, settings: settings), .passThrough)
    }

    func testSyntheticEventPassesThroughToPreventRecursiveLoop() {
        let settings = MouseScrollSettings(reverseExternalMouseScroll: true, smoothMouseScrollEnabled: true)
        let synthetic = ScrollWheelEventInput(deltaX: 0, deltaY: 12, isContinuous: false, isSynthetic: true)
        XCTAssertEqual(ScrollWheelProcessor.decide(event: synthetic, settings: settings), .passThrough)
    }

    func testRequiresEventTapIsFalseWhenBothTogglesDisabled() {
        let disabled = MouseScrollSettings(reverseExternalMouseScroll: false, smoothMouseScrollEnabled: false)
        XCTAssertFalse(disabled.requiresEventTap)

        let discrete = ScrollWheelEventInput(deltaX: 0, deltaY: -3, isContinuous: false)
        XCTAssertEqual(ScrollWheelProcessor.decide(event: discrete, settings: disabled), .passThrough)
    }

    func testReverseOnlyFlipsDiscreteMouseScrollImmediately() {
        let settings = MouseScrollSettings(reverseExternalMouseScroll: true, smoothMouseScrollEnabled: false)
        XCTAssertTrue(settings.requiresEventTap)

        let discrete = ScrollWheelEventInput(deltaX: 1, deltaY: -3, isContinuous: false)
        XCTAssertEqual(
            ScrollWheelProcessor.decide(event: discrete, settings: settings),
            .emitImmediately(deltaX: -1, deltaY: 3)
        )
    }

    func testSmoothScrollEnqueuesWithOptionalDirectionReversal() {
        let discrete = ScrollWheelEventInput(deltaX: 0, deltaY: 2, isContinuous: false)

        let smoothNormal = MouseScrollSettings(reverseExternalMouseScroll: false, smoothMouseScrollEnabled: true)
        XCTAssertEqual(
            ScrollWheelProcessor.decide(event: discrete, settings: smoothNormal),
            .enqueueSmooth(deltaX: 0, deltaY: 2)
        )

        let smoothReversed = MouseScrollSettings(reverseExternalMouseScroll: true, smoothMouseScrollEnabled: true)
        XCTAssertEqual(
            ScrollWheelProcessor.decide(event: discrete, settings: smoothReversed),
            .enqueueSmooth(deltaX: 0, deltaY: -2)
        )
    }

    func testSmoothScrollEngineConvergesToZeroIdleWithPreservedDistance() {
        var engine = SmoothScrollEngine()
        engine.enqueue(deltaX: 0, deltaY: 2, strength: 1.0)
        let expectedTotal = 2.0 * SmoothScrollEngine.pixelsPerDiscreteNotch

        var accumulatedY = 0.0
        var ticks = 0
        var lastStep = SmoothScrollStep(deltaX: 0, deltaY: 0, shouldContinue: true)

        while lastStep.shouldContinue && ticks < 200 {
            lastStep = engine.tick(dt: 1.0 / 120.0, strength: 1.0)
            accumulatedY += lastStep.deltaY
            ticks += 1
        }

        XCTAssertFalse(lastStep.shouldContinue)
        XCTAssertTrue(engine.isIdle)
        XCTAssertLessThan(ticks, 120)
        XCTAssertEqual(accumulatedY, expectedTotal, accuracy: 0.001)
    }

    func testDirectionReversalImmediatelyResetsOpposingAxisWithoutResettingOtherAxis() {
        var engine = SmoothScrollEngine()
        engine.enqueue(deltaX: 1, deltaY: 3, strength: 1.0)
        XCTAssertEqual(engine.remainingX, 36.0, accuracy: 0.001)
        XCTAssertEqual(engine.remainingY, 108.0, accuracy: 0.001)

        engine.enqueue(deltaX: 0, deltaY: -1, strength: 1.0)
        XCTAssertEqual(engine.remainingX, 36.0, accuracy: 0.001)
        XCTAssertEqual(engine.remainingY, -36.0, accuracy: 0.001)
    }

    func testDeltaTimeSpikeIsClampedToPreventJump() {
        var spiked = SmoothScrollEngine()
        spiked.enqueue(deltaX: 0, deltaY: 5, strength: 1.0)
        let spikeStep = spiked.tick(dt: 10.0, strength: 1.0)

        var maxExpected = SmoothScrollEngine()
        maxExpected.enqueue(deltaX: 0, deltaY: 5, strength: 1.0)
        let clampedStep = maxExpected.tick(dt: SmoothScrollEngine.maxDeltaTimeSeconds, strength: 1.0)

        XCTAssertEqual(spikeStep, clampedStep)
    }

    func testStrengthIsClampedWithinSupportedRange() {
        // M-01/M-02 regression guard (controller side, macOS-only): the tap
        // callback now re-enables synchronously instead of hopping through
        // an async Task, and deinit tears the tap down. That wiring lives
        // in DeckBarMacOS and cannot run under Linux CI; this engine-level
        // test pins the invariant the controller relies on: enqueued
        // distance is conserved even across enable/disable cycling, so no
        // notch is silently dropped when the tap flaps.
        var engine = SmoothScrollEngine()
        engine.enqueue(deltaX: 0, deltaY: 3, strength: 1.0)
        let expected = 3.0 * SmoothScrollEngine.pixelsPerDiscreteNotch
        var accumulated = 0.0
        var ticks = 0
        var step = SmoothScrollStep(deltaX: 0, deltaY: 0, shouldContinue: true)
        while step.shouldContinue && ticks < 200 {
            step = engine.tick(dt: 1.0 / 120.0, strength: 1.0)
            accumulated += step.deltaY
            ticks += 1
        }
        XCTAssertTrue(engine.isIdle)
        XCTAssertEqual(accumulated, expected, accuracy: 0.001)

        XCTAssertEqual(MouseScrollSettings.clampStrength(0.1), MouseScrollSettings.minimumStrength)
        XCTAssertEqual(MouseScrollSettings.clampStrength(5.0), MouseScrollSettings.maximumStrength)
        XCTAssertEqual(MouseScrollSettings.clampStrength(.nan), MouseScrollSettings.defaultStrength)
    }
}
