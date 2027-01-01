import XCTest
@testable import DeckBarCore

final class PmsetCommandPolicyTests: XCTestCase {
    func testArmCommandIsExactlyWhitelisted() {
        XCTAssertEqual(PmsetCommandPolicy.command(enabled: true), PmsetCommand(executablePath: "/usr/bin/pmset", arguments: ["-a", "disablesleep", "1"]))
    }

    func testDisarmCommandIsExactlyWhitelisted() {
        XCTAssertEqual(PmsetCommandPolicy.command(enabled: false), PmsetCommand(executablePath: "/usr/bin/pmset", arguments: ["-a", "disablesleep", "0"]))
    }

    func testArmAndDisarmCoverAllPowerProfilesNotOnlyBattery() {
        // `-a` covers battery, AC and UPS profiles; `-b` alone left the
        // plugged-in closed-lid scenario (the primary use case) inert.
        XCTAssertEqual(PmsetCommandPolicy.armArguments.first, "-a")
        XCTAssertEqual(PmsetCommandPolicy.disarmArguments.first, "-a")
    }

    func testReadCommandIsExactlyWhitelisted() {
        XCTAssertEqual(PmsetCommandPolicy.readCommand(), PmsetCommand(executablePath: "/usr/bin/pmset", arguments: ["-g"]))
        XCTAssertTrue(PmsetCommandPolicy.isAllowed(executablePath: "/usr/bin/pmset", arguments: ["-g"]))
        XCTAssertNoThrow(try PmsetCommandPolicy.validatedCommand(executablePath: "/usr/bin/pmset", arguments: ["-g"]))
    }

    func testWhitelistedCommandsPassValidation() throws {
        XCTAssertTrue(PmsetCommandPolicy.isAllowed(executablePath: "/usr/bin/pmset", arguments: ["-a", "disablesleep", "1"]))
        XCTAssertTrue(PmsetCommandPolicy.isAllowed(executablePath: "/usr/bin/pmset", arguments: ["-a", "disablesleep", "0"]))
        XCTAssertNoThrow(try PmsetCommandPolicy.validatedCommand(executablePath: "/usr/bin/pmset", arguments: ["-a", "disablesleep", "0"]))
    }

    func testBatteryOnlyProfileIsNoLongerWhitelisted() {
        XCTAssertFalse(PmsetCommandPolicy.isAllowed(executablePath: "/usr/bin/pmset", arguments: ["-b", "disablesleep", "1"]))
        XCTAssertFalse(PmsetCommandPolicy.isAllowed(executablePath: "/usr/bin/pmset", arguments: ["-c", "disablesleep", "1"]))
    }

    func testRejectsNonAbsolutePmsetPath() {
        XCTAssertFalse(PmsetCommandPolicy.isAllowed(executablePath: "pmset", arguments: ["-a", "disablesleep", "1"]))
        XCTAssertThrowsError(try PmsetCommandPolicy.validatedCommand(executablePath: "pmset", arguments: ["-a", "disablesleep", "1"])) { error in
            XCTAssertEqual(error as? PmsetCommandPolicyError, .disallowedExecutable("pmset"))
        }
    }

    func testRejectsDifferentPmsetLikeExecutable() {
        XCTAssertFalse(PmsetCommandPolicy.isAllowed(executablePath: "/tmp/pmset", arguments: ["-a", "disablesleep", "1"]))
    }

    func testRejectsShellInjectionInArguments() {
        let arguments = ["-a", "disablesleep", "1; rm -rf /"]
        XCTAssertFalse(PmsetCommandPolicy.isAllowed(executablePath: "/usr/bin/pmset", arguments: arguments))
        XCTAssertThrowsError(try PmsetCommandPolicy.validatedCommand(executablePath: "/usr/bin/pmset", arguments: arguments)) { error in
            XCTAssertEqual(error as? PmsetCommandPolicyError, .disallowedArguments(arguments))
        }
    }

    func testRejectsAdditionalArguments() {
        XCTAssertFalse(PmsetCommandPolicy.isAllowed(executablePath: "/usr/bin/pmset", arguments: ["-a", "disablesleep", "1", "-b"]))
    }

    func testRejectsReorderedArguments() {
        XCTAssertFalse(PmsetCommandPolicy.isAllowed(executablePath: "/usr/bin/pmset", arguments: ["disablesleep", "-a", "1"]))
    }

    func testRejectsShellInterpreterEvenWithPmsetText() {
        XCTAssertFalse(PmsetCommandPolicy.isAllowed(executablePath: "/bin/sh", arguments: ["-c", "/usr/bin/pmset -a disablesleep 1"]))
    }

    func testDisableSleepValueParsesPmsetOutput() {
        XCTAssertEqual(PmsetCommandPolicy.disableSleepValue(fromPmsetOutput: "System-wide power settings:\n standby              1\ndisablesleep             1\n"), true)
        XCTAssertEqual(PmsetCommandPolicy.disableSleepValue(fromPmsetOutput: "disablesleep\t0\n"), false)
        XCTAssertEqual(PmsetCommandPolicy.disableSleepValue(fromPmsetOutput: "System-wide power settings:\n SleepDisabled\t\t0\nCurrently in use:\n standby              1\n"), false)
        XCTAssertEqual(PmsetCommandPolicy.disableSleepValue(fromPmsetOutput: "System-wide power settings:\n SleepDisabled\t\t1\n"), true)
    }

    func testDisableSleepValueIsNilWhenMissingOrMalformed() {
        XCTAssertNil(PmsetCommandPolicy.disableSleepValue(fromPmsetOutput: "standby 1\n"))
        XCTAssertNil(PmsetCommandPolicy.disableSleepValue(fromPmsetOutput: ""))
        XCTAssertNil(PmsetCommandPolicy.disableSleepValue(fromPmsetOutput: "disablesleep maybe\n"))
        XCTAssertNil(PmsetCommandPolicy.disableSleepValue(fromPmsetOutput: "xdisablesleep 1\n"))
    }

    func testLeaseBoundsRejectNonPositiveAndOverCapValues() {
        XCTAssertFalse(ClamshellLeasePolicy.isValidLeaseSeconds(0))
        XCTAssertFalse(ClamshellLeasePolicy.isValidLeaseSeconds(-1))
        XCTAssertFalse(ClamshellLeasePolicy.isValidLeaseSeconds(Int.min))
        XCTAssertFalse(ClamshellLeasePolicy.isValidLeaseSeconds(121))
        XCTAssertFalse(ClamshellLeasePolicy.isValidLeaseSeconds(Int.max))
    }

    func testLeaseBoundsAcceptTheFullSupportedRange() {
        XCTAssertTrue(ClamshellLeasePolicy.isValidLeaseSeconds(ClamshellLeasePolicy.minimumLeaseSeconds))
        XCTAssertTrue(ClamshellLeasePolicy.isValidLeaseSeconds(30))
        XCTAssertTrue(ClamshellLeasePolicy.isValidLeaseSeconds(ClamshellLeasePolicy.maximumLeaseSeconds))
        XCTAssertEqual(ClamshellLeasePolicy.maximumLeaseSeconds, 120)
    }
}
