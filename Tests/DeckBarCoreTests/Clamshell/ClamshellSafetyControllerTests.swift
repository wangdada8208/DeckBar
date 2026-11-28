import XCTest
@testable import DeckBarCore

final class ClamshellSafetyControllerTests: XCTestCase {
    func testSafetyConfigDefaultsMatchProductContract() {
        let config = ClamshellSafetyConfig()
        XCTAssertEqual(config.batteryThresholdPercent, 20)
        XCTAssertEqual(config.temperatureThresholdCelsius, 85.0)
        XCTAssertTrue(config.autoRestoreOnExit)
    }

    func testSafeBatteryPoweredRequestCanArm() {
        let decision = ClamshellSafetyController.decision(
            for: input(requestedEnabled: true, currentlyArmed: false, isOnACPower: false, batteryPercent: 80, temperatureCelsius: 45)
        )

        XCTAssertEqual(decision.action, .arm)
        XCTAssertTrue(decision.armingAllowed)
    }

    func testLowBatteryOnBatteryDisarms() {
        let decision = ClamshellSafetyController.decision(
            for: input(requestedEnabled: true, currentlyArmed: true, isOnACPower: false, batteryPercent: 20, temperatureCelsius: 45)
        )

        XCTAssertEqual(decision.action, .disarm(.lowBattery(20)))
        XCTAssertFalse(decision.armingAllowed)
    }

    func testLowBatteryOnACPowerDoesNotTriggerBatteryDisarm() {
        let decision = ClamshellSafetyController.decision(
            for: input(requestedEnabled: true, currentlyArmed: true, isOnACPower: true, batteryPercent: 10, temperatureCelsius: 45)
        )

        XCTAssertEqual(decision.action, .none)
        XCTAssertTrue(decision.armingAllowed)
    }

    func testLowBatteryBlocksNewArmingOnBattery() {
        let decision = ClamshellSafetyController.decision(
            for: input(requestedEnabled: true, currentlyArmed: false, isOnACPower: false, batteryPercent: 19, temperatureCelsius: 45)
        )

        XCTAssertEqual(decision.action, .none)
        XCTAssertFalse(decision.armingAllowed)
    }

    func testHighTemperatureDisarmsEvenOnACPower() {
        let decision = ClamshellSafetyController.decision(
            for: input(requestedEnabled: true, currentlyArmed: true, isOnACPower: true, batteryPercent: 100, temperatureCelsius: 85)
        )

        XCTAssertEqual(decision.action, .disarm(.highTemperature(85)))
        XCTAssertFalse(decision.armingAllowed)
    }

    func testHighTemperatureDisarmsOnBattery() {
        let decision = ClamshellSafetyController.decision(
            for: input(requestedEnabled: true, currentlyArmed: true, isOnACPower: false, batteryPercent: 90, temperatureCelsius: 91.5)
        )

        XCTAssertEqual(decision.action, .disarm(.highTemperature(91.5)))
    }

    func testHighTemperatureBlocksNewArming() {
        let decision = ClamshellSafetyController.decision(
            for: input(requestedEnabled: true, currentlyArmed: false, isOnACPower: true, batteryPercent: 100, temperatureCelsius: 86)
        )

        XCTAssertEqual(decision.action, .none)
        XCTAssertFalse(decision.armingAllowed)
    }

    func testTemperatureJustBelowThresholdDoesNotDisarm() {
        let decision = ClamshellSafetyController.decision(
            for: input(requestedEnabled: true, currentlyArmed: true, isOnACPower: true, batteryPercent: 100, temperatureCelsius: 84.9)
        )

        XCTAssertEqual(decision.action, .none)
        XCTAssertTrue(decision.armingAllowed)
    }

    func testManualDisableDisarmsWithManualReason() {
        let decision = ClamshellSafetyController.decision(
            for: input(requestedEnabled: false, currentlyArmed: true, isOnACPower: true, batteryPercent: 100, temperatureCelsius: 40)
        )

        XCTAssertEqual(decision.action, .disarm(.manual))
    }

    func testApplicationTerminationDisarms() {
        let decision = ClamshellSafetyController.decision(
            for: input(requestedEnabled: true, currentlyArmed: true, isOnACPower: true, batteryPercent: 100, temperatureCelsius: 40, isAppTerminating: true)
        )

        XCTAssertEqual(decision.action, .disarm(.appTerminating))
    }

    func testApplicationTerminationDoesNotDisarmWhenAutoRestoreDisabled() {
        let decision = ClamshellSafetyController.decision(
            for: input(requestedEnabled: true, currentlyArmed: true, isOnACPower: true, batteryPercent: 100, temperatureCelsius: 40, isAppTerminating: true),
            config: ClamshellSafetyConfig(autoRestoreOnExit: false)
        )

        XCTAssertEqual(decision.action, .none)
    }

    func testExpiredWatchdogDisarms() {
        let decision = ClamshellSafetyController.decision(
            for: input(requestedEnabled: true, currentlyArmed: true, isOnACPower: true, batteryPercent: 100, temperatureCelsius: 40, watchdogDidExpire: true)
        )

        XCTAssertEqual(decision.action, .disarm(.watchdogExpired))
    }

    func testAlreadyArmedSafeStateNeedsNoRepeatedAction() {
        let decision = ClamshellSafetyController.decision(
            for: input(requestedEnabled: true, currentlyArmed: true, isOnACPower: true, batteryPercent: 100, temperatureCelsius: 40)
        )

        XCTAssertEqual(decision.action, .none)
        XCTAssertTrue(decision.armingAllowed)
    }

    func testLeaseWatchdogExpiresAfterThirtySecondsWithoutHeartbeat() {
        let start = Date(timeIntervalSince1970: 1_000)
        var watchdog = ClamshellLeaseWatchdogState()
        watchdog.renew(leaseSeconds: 30, now: start)

        XCTAssertFalse(watchdog.isExpired(at: start.addingTimeInterval(29.9)))
        XCTAssertTrue(watchdog.isExpired(at: start.addingTimeInterval(30)))
    }

    func testLeaseWatchdogHeartbeatRenewsExpiry() {
        let start = Date(timeIntervalSince1970: 1_000)
        var watchdog = ClamshellLeaseWatchdogState()
        watchdog.renew(leaseSeconds: 30, now: start)
        watchdog.renew(leaseSeconds: 30, now: start.addingTimeInterval(20))

        XCTAssertFalse(watchdog.isExpired(at: start.addingTimeInterval(49)))
        XCTAssertTrue(watchdog.isExpired(at: start.addingTimeInterval(50)))
    }

    func testStaticWatchdogExpirationCalculation() {
        let start = Date(timeIntervalSince1970: 1_000)
        XCTAssertFalse(ClamshellSafetyController.watchdogDidExpire(lastHeartbeatAt: start, now: start.addingTimeInterval(29), leaseSeconds: 30))
        XCTAssertTrue(ClamshellSafetyController.watchdogDidExpire(lastHeartbeatAt: start, now: start.addingTimeInterval(30), leaseSeconds: 30))
    }

    func testHelperStatusCasesRemainAligned() {
        XCTAssertEqual(ClamshellHelperStatus.notInstalled, .notInstalled)
        XCTAssertEqual(ClamshellHelperStatus.needsApproval, .needsApproval)
        XCTAssertEqual(ClamshellHelperStatus.ready, .ready)
        XCTAssertEqual(ClamshellHelperStatus.unavailable("x"), .unavailable("x"))
    }

    private func input(
        requestedEnabled: Bool,
        currentlyArmed: Bool,
        isOnACPower: Bool,
        batteryPercent: Int?,
        temperatureCelsius: Double?,
        isAppTerminating: Bool = false,
        watchdogDidExpire: Bool = false
    ) -> ClamshellSafetyInput {
        ClamshellSafetyInput(
            requestedEnabled: requestedEnabled,
            currentlyArmed: currentlyArmed,
            isOnACPower: isOnACPower,
            batteryPercent: batteryPercent,
            temperatureCelsius: temperatureCelsius,
            isAppTerminating: isAppTerminating,
            watchdogDidExpire: watchdogDidExpire
        )
    }
}
