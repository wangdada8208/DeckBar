import Foundation
import XCTest
@testable import DeckBarCore

final class ClamshellHelperRegistrationTests: XCTestCase {
    private func assertLocalizedChinese(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(
            text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) },
            "Expected localized Chinese message, got: \(text)",
            file: file,
            line: line
        )
        let lower = text.lowercased()
        XCTAssertFalse(lower.contains("operation not permitted"), file: file, line: line)
        XCTAssertFalse(lower.contains("the operation couldn't be completed"), file: file, line: line)
        XCTAssertFalse(lower.contains("the operation couldn’t be completed"), file: file, line: line)
        XCTAssertFalse(lower.contains("error domain="), file: file, line: line)
    }

    func testRegisterThrowingEPERMWhileEnteringNeedsApprovalReturnsNeedsApproval() {
        var currentStatus: ClamshellHelperStatus = .notInstalled
        var registerCalls = 0
        var unregisterCalls = 0

        let result = ClamshellHelperRegistration.install(
            status: { currentStatus },
            register: {
                registerCalls += 1
                currentStatus = .needsApproval
                throw NSError(
                    domain: "SMAppServiceErrorDomain",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "The operation couldn't be completed. Operation not permitted"]
                )
            },
            unregister: { unregisterCalls += 1 }
        )

        XCTAssertEqual(result, .needsApproval)
        XCTAssertEqual(registerCalls, 1)
        XCTAssertEqual(unregisterCalls, 0)
    }

    func testRegisterWhileNeedsApprovalUnregistersThenReregistersWithoutSurfacingEPERM() {
        var currentStatus: ClamshellHelperStatus = .needsApproval
        var events: [String] = []

        let result = ClamshellHelperRegistration.install(
            status: { currentStatus },
            register: {
                events.append("register")
                currentStatus = .needsApproval
                throw NSError(domain: NSPOSIXErrorDomain, code: 1, userInfo: nil)
            },
            unregister: {
                events.append("unregister")
                currentStatus = .notInstalled
            }
        )

        XCTAssertEqual(result, .needsApproval)
        XCTAssertEqual(events, ["unregister", "register"])
    }

    func testReregisterFromNeedsApprovalCanTransitionToReady() {
        var currentStatus: ClamshellHelperStatus = .needsApproval
        var events: [String] = []

        let result = ClamshellHelperRegistration.install(
            status: { currentStatus },
            register: {
                events.append("register")
                currentStatus = .ready
            },
            unregister: {
                events.append("unregister")
                currentStatus = .notInstalled
            }
        )

        XCTAssertEqual(result, .ready)
        XCTAssertEqual(events, ["unregister", "register"])
    }

    func testAlreadyReadyReturnsReadyWithoutCallingRegisterOrUnregister() {
        var registerCalls = 0
        var unregisterCalls = 0

        let result = ClamshellHelperRegistration.install(
            status: { .ready },
            register: { registerCalls += 1 },
            unregister: { unregisterCalls += 1 }
        )

        XCTAssertEqual(result, .ready)
        XCTAssertEqual(registerCalls, 0)
        XCTAssertEqual(unregisterCalls, 0)
    }

    func testUnavailableStatusShortCircuitsWithoutRegistering() {
        var registerCalls = 0

        let result = ClamshellHelperRegistration.install(
            status: { .unavailable("特权助手描述文件未打包进应用。") },
            register: { registerCalls += 1 },
            unregister: {}
        )

        XCTAssertEqual(result, .unavailable("特权助手描述文件未打包进应用。"))
        XCTAssertEqual(registerCalls, 0)
    }

    func testGenuineEPERMWhenStillNotInstalledReturnsLocalizedChineseGuidance() {
        let error = NSError(
            domain: "SMAppServiceErrorDomain",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "The operation couldn't be completed. Operation not permitted"]
        )

        let result = ClamshellHelperRegistration.install(
            status: { .notInstalled },
            register: { throw error },
            unregister: {}
        )

        guard case .unavailable(let message) = result else {
            return XCTFail("Expected .unavailable, got \(result)")
        }
        assertLocalizedChinese(message)
        XCTAssertTrue(message.contains("登录项与扩展"))
    }

    func testUnexpectedErrorWhenStillNotInstalledFormatsCleanly() {
        let error = NSError(domain: "TestDomain", code: 42, userInfo: nil)

        let result = ClamshellHelperRegistration.install(
            status: { .notInstalled },
            register: { throw error },
            unregister: {}
        )

        guard case .unavailable(let message) = result else {
            return XCTFail("Expected .unavailable, got \(result)")
        }
        assertLocalizedChinese(message)
    }
}
