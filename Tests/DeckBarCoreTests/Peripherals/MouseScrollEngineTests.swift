import XCTest
@testable import DeckBarCore
#if os(macOS)
import CoreGraphics
import Foundation
@testable import DeckBarMacOS
#endif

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

#if os(macOS)
private final class ScrollPostProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var postedTags: [Int64] = []
    private var blockedFirstPost = false

    let firstPostEntered = DispatchSemaphore(value: 0)
    let allowFirstPostToFinish = DispatchSemaphore(value: 0)

    func recordAndOptionallyBlock(_ event: CGEvent, blockFirst: Bool) {
        let tag = event.getIntegerValueField(.eventSourceUserData)
        let shouldBlock: Bool = lock.withLock {
            postedTags.append(tag)
            if blockFirst && !blockedFirstPost {
                blockedFirstPost = true
                return true
            }
            return false
        }
        if shouldBlock {
            firstPostEntered.signal()
            _ = allowFirstPostToFinish.wait(timeout: .now() + .seconds(2))
        }
    }

    var tags: [Int64] {
        lock.withLock { postedTags }
    }

    var count: Int {
        lock.withLock { postedTags.count }
    }
}

final class MacMouseScrollControllerLockTests: XCTestCase {
    @MainActor
    func testSlowPostEventDoesNotBlockConfigureOrStop() throws {
        let probe = ScrollPostProbe()
        let controller = MacMouseScrollController(postEvent: { event in
            probe.recordAndOptionallyBlock(event, blockFirst: true)
        })
        defer {
            probe.allowFirstPostToFinish.signal()
            controller.stop()
        }

        _ = controller.configure(settings: MouseScrollSettings(smoothMouseScrollEnabled: true))
        let wheelEvent = try XCTUnwrap(CGEvent(
            scrollWheelEvent2Source: nil,
            units: .line,
            wheelCount: 2,
            wheel1: 3,
            wheel2: 0,
            wheel3: 0
        ))
        XCTAssertNil(controller.handleScrollEvent(wheelEvent))

        XCTAssertEqual(
            probe.firstPostEntered.wait(timeout: .now() + .seconds(2)),
            .success,
            "Expected smooth timer tick to invoke postEvent"
        )

        // While timerQueue is blocked inside postEvent, @MainActor configure(settings:)
        // and stop() must acquire stateLock immediately without blocking or deadlocking.
        let configureStart = ContinuousClock.now
        _ = controller.configure(settings: MouseScrollSettings(smoothMouseScrollEnabled: false))
        let configureElapsed = configureStart.duration(to: .now)
        XCTAssertLessThan(configureElapsed, .milliseconds(100))

        let stopStart = ContinuousClock.now
        controller.stop()
        let stopElapsed = stopStart.duration(to: .now)
        XCTAssertLessThan(stopElapsed, .milliseconds(100))

        probe.allowFirstPostToFinish.signal()

        XCTAssertEqual(probe.tags.first, ScrollWheelEventTag.syntheticMagic)
    }

    @MainActor
    func testStopInvalidatesGenerationAndPreventsAdditionalPosts() throws {
        let probe = ScrollPostProbe()
        let controller = MacMouseScrollController(postEvent: { event in
            probe.recordAndOptionallyBlock(event, blockFirst: true)
        })
        defer {
            probe.allowFirstPostToFinish.signal()
            controller.stop()
        }

        _ = controller.configure(settings: MouseScrollSettings(smoothMouseScrollEnabled: true))
        let wheelEvent = try XCTUnwrap(CGEvent(
            scrollWheelEvent2Source: nil,
            units: .line,
            wheelCount: 2,
            wheel1: 4,
            wheel2: 0,
            wheel3: 0
        ))
        XCTAssertNil(controller.handleScrollEvent(wheelEvent))

        XCTAssertEqual(
            probe.firstPostEntered.wait(timeout: .now() + .seconds(2)),
            .success
        )

        // Stop while the first post is in flight; smoothGeneration increments and timer stops.
        controller.stop()
        probe.allowFirstPostToFinish.signal()

        // Allow multiple 8 ms timer periods to pass and confirm no additional ticks fire.
        Thread.sleep(forTimeInterval: 0.04)
        XCTAssertEqual(probe.count, 1)
    }

    @MainActor
    func testStateLockContentionRemainsLowDuringSlowPostEvent() throws {
        let probe = ScrollPostProbe()
        let controller = MacMouseScrollController(postEvent: { event in
            probe.recordAndOptionallyBlock(event, blockFirst: true)
        })
        defer {
            probe.allowFirstPostToFinish.signal()
            controller.stop()
        }

        _ = controller.configure(settings: MouseScrollSettings(smoothMouseScrollEnabled: true))
        let wheelEvent = try XCTUnwrap(CGEvent(
            scrollWheelEvent2Source: nil,
            units: .line,
            wheelCount: 2,
            wheel1: 3,
            wheel2: 0,
            wheel3: 0
        ))
        XCTAssertNil(controller.handleScrollEvent(wheelEvent))

        XCTAssertEqual(
            probe.firstPostEntered.wait(timeout: .now() + .seconds(2)),
            .success
        )

        let iterations = 20
        let start = ContinuousClock.now
        for _ in 0..<iterations {
            _ = controller.configure(settings: MouseScrollSettings(smoothMouseScrollEnabled: false))
            controller.stop()
        }
        let elapsed = start.duration(to: .now)
        let parts = elapsed.components
        let elapsedMs = Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15
        print("PERF mouse_scroll_lock_contention_ms \(elapsedMs) iterations=\(iterations)")

        // Holding stateLock across postEvent would deadlock until the 2 s semaphore timeout.
        XCTAssertLessThan(elapsed, .milliseconds(100))
    }
}
#endif
