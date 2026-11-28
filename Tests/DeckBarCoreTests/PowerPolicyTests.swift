import XCTest
@testable import DeckBarCore

final class PowerPolicyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000)

    func testTimedModeIsActiveOnlyBeforeDeadline() {
        XCTAssertTrue(PowerPolicy.isModeActive(.timed(until: now.addingTimeInterval(1)), now: now))
        XCTAssertFalse(PowerPolicy.isModeActive(.timed(until: now), now: now))
    }

    func testTransitionAcquiresRequestedMode() {
        XCTAssertEqual(
            PowerPolicy.transitionAction(from: .off, to: .indefinite, now: now),
            .acquireSleepPrevention(.indefinite)
        )
    }

    func testTransitionReleasesForUserOffRequest() {
        XCTAssertEqual(
            PowerPolicy.transitionAction(from: .indefinite, to: .off, now: now),
            .releaseSleepPrevention(reason: .userRequest)
        )
    }

    func testTransitionRejectsAlreadyExpiredTimedRequest() {
        XCTAssertNil(PowerPolicy.transitionAction(from: .off, to: .timed(until: now), now: now))
    }

    func testLowBatteryDisablesWhenNotCharging() {
        let state = PowerKeepState(preventIdleSleep: .indefinite)
        let sample = PowerSafetySample(
            now: now,
            batteryPercentage: BatteryPercentage(clamping: 19),
            isCharging: false,
            maxTemperatureCelsius: nil
        )
        XCTAssertEqual(PowerPolicy.autoDisableReason(state: state, sample: sample), .lowBattery)
    }

    func testLowBatteryDoesNotDisableWhileCharging() {
        let state = PowerKeepState(preventIdleSleep: .indefinite)
        let sample = PowerSafetySample(
            now: now,
            batteryPercentage: BatteryPercentage(clamping: 5),
            isCharging: true,
            maxTemperatureCelsius: nil
        )
        XCTAssertNil(PowerPolicy.autoDisableReason(state: state, sample: sample))
    }

    func testOverTemperatureHasSafetyPriority() {
        let state = PowerKeepState(preventIdleSleep: .timed(until: now))
        let sample = PowerSafetySample(
            now: now,
            batteryPercentage: BatteryPercentage(clamping: 1),
            isCharging: false,
            maxTemperatureCelsius: 90
        )
        XCTAssertEqual(PowerPolicy.autoDisableReason(state: state, sample: sample), .overTemperature)
    }

    func testExpiredTimerDisables() {
        let state = PowerKeepState(preventIdleSleep: .timed(until: now))
        let sample = PowerSafetySample(now: now, batteryPercentage: nil, isCharging: nil, maxTemperatureCelsius: nil)
        XCTAssertEqual(PowerPolicy.autoDisableReason(state: state, sample: sample), .timerExpired)
    }

    func testUntilBatteryBelowModeDisablesAtConfiguredModeThreshold() {
        let state = PowerKeepState(
            preventIdleSleep: .untilBatteryBelow(percent: BatteryPercentage(clamping: 35)),
            autoDisableBatteryThreshold: BatteryPercentage(clamping: 10)
        )
        let sample = PowerSafetySample(
            now: now,
            batteryPercentage: BatteryPercentage(clamping: 34),
            isCharging: false,
            maxTemperatureCelsius: nil
        )
        XCTAssertEqual(PowerPolicy.autoDisableReason(state: state, sample: sample), .lowBattery)
    }

    func testReleaseReasonMapping() {
        XCTAssertEqual(PowerPolicy.releaseReason(for: .timerExpired), .timerExpired)
        XCTAssertEqual(PowerPolicy.releaseReason(for: .lowBattery), .lowBattery)
        XCTAssertEqual(PowerPolicy.releaseReason(for: .overTemperature), .overTemperature)
    }
}
