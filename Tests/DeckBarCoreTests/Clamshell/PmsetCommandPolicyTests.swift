import XCTest
@testable import DeckBarCore

final class PmsetCommandPolicyTests: XCTestCase {
    func testArmCommandIsExactlyWhitelisted() {
        XCTAssertEqual(PmsetCommandPolicy.command(enabled: true), PmsetCommand(executablePath: "/usr/bin/pmset", arguments: ["-b", "disablesleep", "1"]))
    }

    func testDisarmCommandIsExactlyWhitelisted() {
        XCTAssertEqual(PmsetCommandPolicy.command(enabled: false), PmsetCommand(executablePath: "/usr/bin/pmset", arguments: ["-b", "disablesleep", "0"]))
    }

    func testWhitelistedCommandsPassValidation() throws {
        XCTAssertTrue(PmsetCommandPolicy.isAllowed(executablePath: "/usr/bin/pmset", arguments: ["-b", "disablesleep", "1"]))
        XCTAssertTrue(PmsetCommandPolicy.isAllowed(executablePath: "/usr/bin/pmset", arguments: ["-b", "disablesleep", "0"]))
        XCTAssertNoThrow(try PmsetCommandPolicy.validatedCommand(executablePath: "/usr/bin/pmset", arguments: ["-b", "disablesleep", "0"]))
    }

    func testRejectsNonAbsolutePmsetPath() {
        XCTAssertFalse(PmsetCommandPolicy.isAllowed(executablePath: "pmset", arguments: ["-b", "disablesleep", "1"]))
        XCTAssertThrowsError(try PmsetCommandPolicy.validatedCommand(executablePath: "pmset", arguments: ["-b", "disablesleep", "1"])) { error in
            XCTAssertEqual(error as? PmsetCommandPolicyError, .disallowedExecutable("pmset"))
        }
    }

    func testRejectsDifferentPmsetLikeExecutable() {
        XCTAssertFalse(PmsetCommandPolicy.isAllowed(executablePath: "/tmp/pmset", arguments: ["-b", "disablesleep", "1"]))
    }

    func testRejectsShellInjectionInArguments() {
        let arguments = ["-b", "disablesleep", "1; rm -rf /"]
        XCTAssertFalse(PmsetCommandPolicy.isAllowed(executablePath: "/usr/bin/pmset", arguments: arguments))
        XCTAssertThrowsError(try PmsetCommandPolicy.validatedCommand(executablePath: "/usr/bin/pmset", arguments: arguments)) { error in
            XCTAssertEqual(error as? PmsetCommandPolicyError, .disallowedArguments(arguments))
        }
    }

    func testRejectsAdditionalArguments() {
        XCTAssertFalse(PmsetCommandPolicy.isAllowed(executablePath: "/usr/bin/pmset", arguments: ["-b", "disablesleep", "1", "-a"]))
    }

    func testRejectsReorderedArguments() {
        XCTAssertFalse(PmsetCommandPolicy.isAllowed(executablePath: "/usr/bin/pmset", arguments: ["disablesleep", "-b", "1"]))
    }

    func testRejectsShellInterpreterEvenWithPmsetText() {
        XCTAssertFalse(PmsetCommandPolicy.isAllowed(executablePath: "/bin/sh", arguments: ["-c", "/usr/bin/pmset -b disablesleep 1"]))
    }
}
