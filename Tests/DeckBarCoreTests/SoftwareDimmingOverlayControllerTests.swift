#if os(macOS)
import AppKit
import CoreGraphics
import QuartzCore
import XCTest
@testable import DeckBarCore
@testable import DeckBarMacOS

@MainActor
private final class SpyOverlayWindow: OverlayWindowControlling {
    var alphaValue: CGFloat = 0 {
        didSet { alphaHistory.append(alphaValue) }
    }
    private(set) var alphaHistory: [CGFloat] = [0]
    private(set) var frame: CGRect
    private(set) var orderFrontCount = 0
    private(set) var orderOutCount = 0
    private(set) var animatedAlphaCalls: [CGFloat] = []

    init(frame: CGRect) {
        self.frame = frame
    }

    func setOverlayFrame(_ frame: CGRect) {
        self.frame = frame
    }

    func orderFrontRegardless() {
        orderFrontCount += 1
    }

    func orderOutOverlay() {
        orderOutCount += 1
    }

    func setAnimatedAlpha(_ alpha: CGFloat) {
        animatedAlphaCalls.append(alpha)
        alphaValue = alpha
    }
}

@MainActor
private final class RecordedAnimation {
    let duration: TimeInterval
    let timingFunctionName: CAMediaTimingFunctionName
    let completion: @MainActor @Sendable () -> Void

    init(
        duration: TimeInterval,
        timingFunctionName: CAMediaTimingFunctionName,
        completion: @escaping @MainActor @Sendable () -> Void
    ) {
        self.duration = duration
        self.timingFunctionName = timingFunctionName
        self.completion = completion
    }
}

@MainActor
final class SoftwareDimmingOverlayControllerTests: XCTestCase {
    private func makeHarness(
        reduceMotion: Bool = false,
        frames: [CGDirectDisplayID: CGRect] = [
            1: CGRect(x: 0, y: 0, width: 1440, height: 900),
            2: CGRect(x: 1440, y: 0, width: 2560, height: 1440)
        ],
        onlineIDs: [CGDirectDisplayID] = [1, 2],
        builtInIDs: Set<CGDirectDisplayID> = [1]
    ) -> (
        controller: SoftwareDimmingOverlayController,
        state: HarnessState
    ) {
        let state = HarnessState(
            reduceMotion: reduceMotion,
            frames: frames,
            onlineIDs: onlineIDs,
            builtInIDs: builtInIDs
        )
        let controller = SoftwareDimmingOverlayController(
            shouldReduceMotion: { state.reduceMotion },
            screenFrameProvider: { state.frames[$0] },
            onlineDisplayIDsProvider: { state.onlineIDs },
            isBuiltInDisplay: { state.builtInIDs.contains($0) },
            makeWindow: { frame in
                let window = SpyOverlayWindow(frame: frame)
                state.createdWindows.append(window)
                return window
            },
            runAnimation: { duration, timingFunctionName, changes, completion in
                changes()
                state.animations.append(
                    RecordedAnimation(
                        duration: duration,
                        timingFunctionName: timingFunctionName,
                        completion: completion
                    )
                )
            }
        )
        return (controller, state)
    }

    func testDimmingFadeInAndFadeOutUseExpectedDurationsAndEaseOut() throws {
        let (controller, state) = makeHarness(reduceMotion: false)

        XCTAssertTrue(controller.setDimming(alpha: NormalizedLevel(0.6), displayID: 1))
        let window = try XCTUnwrap(state.createdWindows.first)
        XCTAssertEqual(state.createdWindows.count, 1)
        XCTAssertEqual(window.orderFrontCount, 1)
        XCTAssertEqual(window.orderOutCount, 0)
        XCTAssertEqual(window.alphaValue, 0.6, accuracy: 0.0001)
        XCTAssertEqual(state.animations.count, 1)
        XCTAssertEqual(state.animations[0].duration, 0.25, accuracy: 0.0001)
        XCTAssertEqual(state.animations[0].timingFunctionName, .easeOut)

        XCTAssertTrue(controller.setDimming(alpha: .zero, displayID: 1))
        XCTAssertEqual(state.animations.count, 2)
        XCTAssertEqual(state.animations[1].duration, 0.15, accuracy: 0.0001)
        XCTAssertEqual(state.animations[1].timingFunctionName, .easeOut)
        XCTAssertEqual(window.alphaValue, 0, accuracy: 0.0001)
        XCTAssertEqual(window.orderOutCount, 0, "Window should stay ordered in until fade-out completes")

        state.animations[1].completion()
        XCTAssertEqual(window.orderOutCount, 1)
    }

    func testReducedMotionAppliesDimmingAndBlackoutImmediatelyWithoutAnimation() throws {
        let (controller, state) = makeHarness(reduceMotion: true)

        XCTAssertTrue(controller.setDimming(alpha: NormalizedLevel(0.45), displayID: 2))
        let dimmingWindow = try XCTUnwrap(state.createdWindows.first)
        XCTAssertTrue(state.animations.isEmpty)
        XCTAssertEqual(dimmingWindow.alphaValue, 0.45, accuracy: 0.0001)
        XCTAssertEqual(dimmingWindow.orderFrontCount, 1)

        controller.clearDimming(displayID: 2)
        XCTAssertTrue(state.animations.isEmpty)
        XCTAssertEqual(dimmingWindow.alphaValue, 0, accuracy: 0.0001)
        XCTAssertEqual(dimmingWindow.orderOutCount, 1)

        XCTAssertTrue(controller.setBuiltInBlackout(enabled: true))
        XCTAssertEqual(state.createdWindows.count, 2)
        let blackoutWindow = state.createdWindows[1]
        XCTAssertTrue(state.animations.isEmpty)
        XCTAssertEqual(blackoutWindow.alphaValue, 1, accuracy: 0.0001)
        XCTAssertEqual(blackoutWindow.orderFrontCount, 1)

        XCTAssertTrue(controller.setBuiltInBlackout(enabled: false))
        XCTAssertTrue(state.animations.isEmpty)
        XCTAssertEqual(blackoutWindow.alphaValue, 0, accuracy: 0.0001)
        XCTAssertEqual(blackoutWindow.orderOutCount, 1)
    }

    func testRapidShowAfterHideCancelsStaleFadeOutCompletion() throws {
        let (controller, state) = makeHarness(reduceMotion: false)

        XCTAssertTrue(controller.setDimming(alpha: NormalizedLevel(0.7), displayID: 1))
        let window = try XCTUnwrap(state.createdWindows.first)

        // Start hiding, holding the fade-out completion before it runs.
        XCTAssertTrue(controller.setDimming(alpha: .zero, displayID: 1))
        XCTAssertEqual(state.animations.count, 2)
        let staleFadeOutCompletion = state.animations[1].completion

        // Rapidly re-show before the fade-out finishes.
        XCTAssertTrue(controller.setDimming(alpha: NormalizedLevel(0.4), displayID: 1))
        XCTAssertEqual(state.createdWindows.count, 1, "Existing overlay window should be reused")
        XCTAssertEqual(window.alphaValue, 0.4, accuracy: 0.0001)

        // Running the stale fade-out completion must not order out the active window.
        staleFadeOutCompletion()
        XCTAssertEqual(window.orderOutCount, 0)
        XCTAssertEqual(window.alphaValue, 0.4, accuracy: 0.0001)
    }

    func testBuiltInBlackoutRapidToggleAndDisconnectRecovery() throws {
        let (controller, state) = makeHarness(reduceMotion: false)

        XCTAssertTrue(controller.setBuiltInBlackout(enabled: true))
        let window = try XCTUnwrap(state.createdWindows.first)
        XCTAssertEqual(state.animations.count, 1)
        XCTAssertEqual(state.animations[0].duration, 0.25, accuracy: 0.0001)
        XCTAssertEqual(state.animations[0].timingFunctionName, .easeOut)
        XCTAssertEqual(window.alphaValue, 1, accuracy: 0.0001)

        // Toggle off, then immediately back on before fade-out finishes.
        XCTAssertTrue(controller.setBuiltInBlackout(enabled: false))
        XCTAssertEqual(state.animations.count, 2)
        XCTAssertEqual(state.animations[1].duration, 0.15, accuracy: 0.0001)
        let staleDisableCompletion = state.animations[1].completion

        XCTAssertTrue(controller.setBuiltInBlackout(enabled: true))
        XCTAssertEqual(state.createdWindows.count, 1)
        XCTAssertEqual(window.alphaValue, 1, accuracy: 0.0001)

        staleDisableCompletion()
        XCTAssertEqual(window.orderOutCount, 0, "Stale disable completion must not dismiss active blackout")

        // Simulate external display disconnect recovery disabling blackout.
        state.onlineIDs = [1]
        XCTAssertTrue(controller.setBuiltInBlackout(enabled: false))
        let recoveryCompletion = try XCTUnwrap(state.animations.last?.completion)
        recoveryCompletion()
        XCTAssertEqual(window.orderOutCount, 1)

        // Enabling blackout without an external display must fail without creating a new overlay.
        XCTAssertFalse(controller.setBuiltInBlackout(enabled: true))
        XCTAssertEqual(state.createdWindows.count, 1)
    }

    func testReconcileUpdatesFramesWithoutResettingVisibleWindowAlpha() throws {
        let (controller, state) = makeHarness(reduceMotion: true)

        XCTAssertTrue(controller.setDimming(alpha: NormalizedLevel(0.55), displayID: 1))
        XCTAssertTrue(controller.setBuiltInBlackout(enabled: true))
        XCTAssertEqual(state.createdWindows.count, 2)
        let dimmingWindow = state.createdWindows[0]
        let blackoutWindow = state.createdWindows[1]

        let updatedFrame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        state.frames[1] = updatedFrame
        let alphaCountBeforeReconcile = dimmingWindow.alphaHistory.count

        controller.reconcileDimmingWindows(activeDisplayIDs: [1, 2])

        XCTAssertEqual(state.createdWindows.count, 2)
        XCTAssertEqual(dimmingWindow.frame, updatedFrame)
        XCTAssertEqual(blackoutWindow.frame, updatedFrame)
        XCTAssertEqual(dimmingWindow.alphaValue, 0.55, accuracy: 0.0001)
        let alphasDuringReconcile = dimmingWindow.alphaHistory.dropFirst(alphaCountBeforeReconcile)
        XCTAssertFalse(alphasDuringReconcile.contains(0), "Reconciling a visible window must not reset alpha to 0")
    }

    func testRemoveAllClearsDesiredStateInvalidatesPendingTokensAndFadesOutOverlays() throws {
        let (controller, state) = makeHarness(reduceMotion: false)

        XCTAssertTrue(controller.setDimming(alpha: NormalizedLevel(0.5), displayID: 1))
        XCTAssertTrue(controller.setBuiltInBlackout(enabled: true))
        XCTAssertEqual(state.createdWindows.count, 2)
        let dimmingWindow = state.createdWindows[0]
        let blackoutWindow = state.createdWindows[1]

        controller.removeAll()
        XCTAssertEqual(state.animations.count, 4)
        let dimmingFadeOut = state.animations[2]
        let blackoutFadeOut = state.animations[3]
        XCTAssertEqual(dimmingFadeOut.duration, 0.15, accuracy: 0.0001)
        XCTAssertEqual(blackoutFadeOut.duration, 0.15, accuracy: 0.0001)

        // Reconciling during teardown must not re-apply cleared dimming or re-front blackout.
        let blackoutFrontsBeforeReconcile = blackoutWindow.orderFrontCount
        controller.reconcileDimmingWindows(activeDisplayIDs: [1, 2])
        XCTAssertEqual(state.animations.count, 4)
        XCTAssertEqual(blackoutWindow.orderFrontCount, blackoutFrontsBeforeReconcile)

        dimmingFadeOut.completion()
        blackoutFadeOut.completion()
        XCTAssertEqual(dimmingWindow.orderOutCount, 1)
        XCTAssertEqual(blackoutWindow.orderOutCount, 1)
    }

    func testMakeOverlayWindowConfiguresSolidBlackLayerAndZeroInitialAlpha() {
        _ = NSApplication.shared
        let frame = CGRect(x: 0, y: 0, width: 320, height: 200)
        let window = SoftwareDimmingOverlayController.makeOverlayWindow(frame: frame)
        defer { window.orderOut(nil) }

        XCTAssertEqual(window.alphaValue, 0, accuracy: 0.0001)
        XCTAssertEqual(window.level, .screenSaver)
        XCTAssertFalse(window.isOpaque)
        XCTAssertTrue(window.ignoresMouseEvents)
        XCTAssertEqual(window.contentView?.wantsLayer, true)
        XCTAssertEqual(window.contentView?.layer?.backgroundColor, NSColor.black.cgColor)
    }
}

@MainActor
private final class HarnessState {
    var reduceMotion: Bool
    var frames: [CGDirectDisplayID: CGRect]
    var onlineIDs: [CGDirectDisplayID]
    var builtInIDs: Set<CGDirectDisplayID>
    var createdWindows: [SpyOverlayWindow] = []
    var animations: [RecordedAnimation] = []

    init(
        reduceMotion: Bool,
        frames: [CGDirectDisplayID: CGRect],
        onlineIDs: [CGDirectDisplayID],
        builtInIDs: Set<CGDirectDisplayID>
    ) {
        self.reduceMotion = reduceMotion
        self.frames = frames
        self.onlineIDs = onlineIDs
        self.builtInIDs = builtInIDs
    }
}
#endif
