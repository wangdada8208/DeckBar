import Dispatch
import Foundation
import XCTest
@testable import DeckBarCore

final class BoundedTerminationTests: XCTestCase {
    func testOneShotGateAllowsOnlyFirstClaim() async {
        let gate = OneShotGate()
        let results = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<32 {
                group.addTask { gate.claim() }
            }
            var collected: [Bool] = []
            for await result in group {
                collected.append(result)
            }
            return collected
        }
        XCTAssertEqual(results.filter { $0 }.count, 1)
    }

    func testBoundedAsyncRunnerReturnsTrueWhenOperationCompletesInTime() async {
        let flag = EventRecorder()
        let completed = await BoundedAsyncRunner.run(timeout: .milliseconds(500)) {
            try? await Task.sleep(for: .milliseconds(10))
            await flag.append("done")
        }
        XCTAssertTrue(completed)
        let events = await flag.events
        XCTAssertEqual(events, ["done"])
    }

    func testBoundedAsyncRunnerReturnsFalseWhenOperationExceedsTimeout() async {
        let start = ContinuousClock.now
        let completed = await BoundedAsyncRunner.run(timeout: .milliseconds(80)) {
            try? await Task.sleep(for: .seconds(5))
        }
        let elapsed = start.duration(to: ContinuousClock.now)
        XCTAssertFalse(completed)
        XCTAssertLessThan(elapsed, .seconds(1))
    }

    func testUpdateExitSequencerIsImmuneToCallerCancellation() async {
        let sequencer = UpdateExitSequencer()
        let recorder = EventRecorder()
        let callerTask = Task {
            let started = await sequencer.begin(
                cleanupTimeout: .milliseconds(500),
                hardExitDelay: .seconds(5),
                dismissUI: {
                    XCTAssertFalse(Task.isCancelled)
                    await recorder.append("dismiss")
                },
                cleanup: {
                    XCTAssertFalse(Task.isCancelled)
                    try? await Task.sleep(for: .milliseconds(40))
                    XCTAssertFalse(Task.isCancelled)
                    await recorder.append("cleanup")
                },
                terminate: {
                    XCTAssertFalse(Task.isCancelled)
                    await recorder.append("terminate")
                },
                forceExit: {
                    Task { await recorder.append("forceExit") }
                }
            )
            XCTAssertTrue(started)
        }
        await callerTask.value
        callerTask.cancel()
        await sequencer.waitForExitTaskForTesting()
        await sequencer.cancelHardExitForTesting()

        let events = await recorder.events
        XCTAssertEqual(events, ["dismiss", "cleanup", "terminate"])
    }

    func testUpdateExitSequencerCancellingTrackedCallerMidRunDoesNotInterruptExit() async {
        let sequencer = UpdateExitSequencer()
        let recorder = EventRecorder()
        let startedExpectation = expectation(description: "begin returned")

        let trackedCaller = Task {
            _ = await sequencer.begin(
                cleanupTimeout: .milliseconds(500),
                hardExitDelay: .seconds(5),
                dismissUI: {
                    await recorder.append("dismiss")
                },
                cleanup: {
                    // Simulate `stop()` cancelling the tracked caller while
                    // cleanup is running.
                    try? await Task.sleep(for: .milliseconds(60))
                    await recorder.append("cleanup")
                },
                terminate: {
                    await recorder.append("terminate")
                },
                forceExit: {}
            )
            startedExpectation.fulfill()
            // Wait long enough to be cancelled like `spawn { installAvailableUpdate() }`.
            try? await Task.sleep(for: .seconds(5))
        }

        await fulfillment(of: [startedExpectation], timeout: 2)
        trackedCaller.cancel()
        await sequencer.waitForExitTaskForTesting()
        await sequencer.cancelHardExitForTesting()

        let events = await recorder.events
        XCTAssertEqual(events, ["dismiss", "cleanup", "terminate"])
    }

    func testUpdateExitSequencerRunsOnlyOnce() async {
        let sequencer = UpdateExitSequencer()
        let recorder = EventRecorder()
        let first = await sequencer.begin(
            cleanupTimeout: .milliseconds(300),
            hardExitDelay: .seconds(5),
            dismissUI: { await recorder.append("dismiss") },
            cleanup: { await recorder.append("cleanup") },
            terminate: { await recorder.append("terminate") },
            forceExit: {}
        )
        let second = await sequencer.begin(
            cleanupTimeout: .milliseconds(300),
            hardExitDelay: .seconds(5),
            dismissUI: { await recorder.append("dismiss-2") },
            cleanup: { await recorder.append("cleanup-2") },
            terminate: { await recorder.append("terminate-2") },
            forceExit: {}
        )
        await sequencer.waitForExitTaskForTesting()
        await sequencer.cancelHardExitForTesting()

        XCTAssertTrue(first)
        XCTAssertFalse(second)
        let events = await recorder.events
        XCTAssertEqual(events, ["dismiss", "cleanup", "terminate"])
    }

    func testUpdateExitSequencerTerminatesEvenWhenCleanupHangs() async {
        let sequencer = UpdateExitSequencer()
        let recorder = EventRecorder()
        let start = ContinuousClock.now
        await sequencer.begin(
            cleanupTimeout: .milliseconds(80),
            hardExitDelay: .seconds(5),
            dismissUI: { await recorder.append("dismiss") },
            cleanup: {
                try? await Task.sleep(for: .seconds(5))
                await recorder.append("hung-cleanup-finished")
            },
            terminate: { await recorder.append("terminate") },
            forceExit: {}
        )
        await sequencer.waitForExitTaskForTesting()
        await sequencer.cancelHardExitForTesting()

        let elapsed = start.duration(to: ContinuousClock.now)
        let events = await recorder.events
        XCTAssertEqual(events, ["dismiss", "terminate"])
        XCTAssertLessThan(elapsed, .seconds(1))
    }

    func testUpdateExitSequencerFiresHardExitFallbackIfProcessStillAlive() async {
        let sequencer = UpdateExitSequencer()
        let fired = expectation(description: "hard exit fallback fired")
        let gate = OneShotGate()

        await sequencer.begin(
            cleanupTimeout: .seconds(5),
            hardExitDelay: .milliseconds(120),
            dismissUI: {},
            cleanup: {
                // Simulate completely wedged cleanup / AppKit termination.
                try? await Task.sleep(for: .seconds(5))
            },
            terminate: {},
            forceExit: {
                if gate.claim() {
                    fired.fulfill()
                }
            }
        )

        await fulfillment(of: [fired], timeout: 2)
    }

    func testNanosecondsClampsOverflowAndNegative() {
        XCTAssertEqual(BoundedAsyncRunner.nanoseconds(from: .seconds(-5)), 0)
        XCTAssertEqual(BoundedAsyncRunner.nanoseconds(from: .milliseconds(2500)), 2_500_000_000)
        XCTAssertEqual(BoundedAsyncRunner.nanoseconds(from: .seconds(Int64.max)), Int.max)
    }
}

private actor EventRecorder {
    private(set) var events: [String] = []

    func append(_ event: String) {
        events.append(event)
    }
}
