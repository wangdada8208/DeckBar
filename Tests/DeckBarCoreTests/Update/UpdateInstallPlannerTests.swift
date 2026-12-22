import XCTest
@testable import DeckBarCore

final class UpdateInstallPlannerTests: XCTestCase {
    func testRejectsAppRunningFromReadOnlyDMGVolume() {
        XCTAssertThrowsError(try UpdateInstallPlanner.makeReplacementPlan(
            currentAppPath: "/Volumes/DeckBar/DeckBar.app",
            processID: 123
        )) { error in
            XCTAssertEqual(error as? UpdateFailure, .runningFromReadOnlyVolume)
            XCTAssertTrue(String(describing: error).contains("拖入“应用程序”文件夹"))
        }
    }

    func testReplacementPlanUsesSiblingIncomingAndBackupPaths() throws {
        let plan = try UpdateInstallPlanner.makeReplacementPlan(
            currentAppPath: "/Applications/DeckBar.app",
            processID: 456
        )

        XCTAssertEqual(plan.targetAppPath, "/Applications/DeckBar.app")
        XCTAssertEqual(plan.incomingAppPath, "/Applications/.DeckBar.app.incoming.456")
        XCTAssertEqual(plan.backupAppPath, "/Applications/.DeckBar.app.backup.456")
        XCTAssertEqual(plan.processID, 456)
        XCTAssertEqual(plan.steps, [
            .copyNewVersionBesideCurrentApp,
            .exchangeCurrentAndIncomingApps,
            .removeTemporaryFiles,
            .relaunchApp
        ])
    }

    func testIncomingAndBackupNamePatterns() {
        XCTAssertTrue(UpdateInstallPlanner.isDeckBarAppBundleName("DeckBar.app"))
        XCTAssertFalse(UpdateInstallPlanner.isDeckBarAppBundleName("Evil.app"))
        XCTAssertTrue(UpdateInstallPlanner.isIncomingAppName(".DeckBar.app.incoming.456"))
        XCTAssertTrue(UpdateInstallPlanner.isIncomingAppName(".DeckBar.app.incoming.0"))
        XCTAssertFalse(UpdateInstallPlanner.isIncomingAppName(".DeckBar.app.incoming."))
        XCTAssertFalse(UpdateInstallPlanner.isIncomingAppName(".DeckBar.app.incoming.0456"))
        XCTAssertFalse(UpdateInstallPlanner.isIncomingAppName(".DeckBar.app.incoming.abc"))
        XCTAssertFalse(UpdateInstallPlanner.isIncomingAppName("DeckBar.app"))
        XCTAssertFalse(UpdateInstallPlanner.isIncomingAppName(".evil.app.incoming.1"))
        XCTAssertTrue(UpdateInstallPlanner.isBackupAppName(".DeckBar.app.backup.999999"))
        XCTAssertFalse(UpdateInstallPlanner.isBackupAppName(".DeckBar.app.backup."))
    }

    func testTrimsTrailingSlashBeforePlanning() throws {
        let plan = try UpdateInstallPlanner.makeReplacementPlan(
            currentAppPath: "/Applications/DeckBar.app/",
            processID: 7
        )
        XCTAssertEqual(plan.targetAppPath, "/Applications/DeckBar.app")
    }

    func testRejectsNonAppInstallPath() {
        XCTAssertThrowsError(try UpdateInstallPlanner.makeReplacementPlan(
            currentAppPath: "/Applications/DeckBar",
            processID: 1
        )) { error in
            XCTAssertEqual(error as? UpdateFailure, .invalidInstallPath)
        }
    }

    func testBundleFactsParseIdentifierAndExecutableName() throws {
        let plist: [String: Any] = [
            "CFBundleIdentifier": "com.wangdada8208.deckbar",
            "CFBundleExecutable": "DeckBar"
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let facts = try XCTUnwrap(UpdateInstallPlanner.bundleFacts(infoPlistData: data, mainExecutableExists: true))

        XCTAssertEqual(facts.bundleIdentifier, "com.wangdada8208.deckbar")
        XCTAssertEqual(facts.executableName, "DeckBar")
        XCTAssertTrue(facts.mainExecutableExists)
    }

    func testValidateAcceptsExpectedBundleFacts() {
        let facts = UpdateBundleFacts(
            bundleIdentifier: UpdateInstallPlanner.expectedBundleIdentifier,
            executableName: "DeckBar",
            mainExecutableExists: true
        )
        XCTAssertNoThrow(try UpdateInstallPlanner.validateBundleFacts(facts))
    }

    func testValidateRejectsBundleIdentifierMismatch() {
        let facts = UpdateBundleFacts(
            bundleIdentifier: "com.example.fake",
            executableName: "DeckBar",
            mainExecutableExists: true
        )
        XCTAssertThrowsError(try UpdateInstallPlanner.validateBundleFacts(facts)) { error in
            XCTAssertEqual(
                error as? UpdateFailure,
                .invalidBundleIdentifier(expected: UpdateInstallPlanner.expectedBundleIdentifier, actual: "com.example.fake")
            )
        }
    }

    func testValidateRejectsMissingExecutable() {
        let facts = UpdateBundleFacts(
            bundleIdentifier: UpdateInstallPlanner.expectedBundleIdentifier,
            executableName: "DeckBar",
            mainExecutableExists: false
        )
        XCTAssertThrowsError(try UpdateInstallPlanner.validateBundleFacts(facts)) { error in
            XCTAssertEqual(error as? UpdateFailure, .missingMainExecutable)
        }
    }

    func testValidateRejectsEmptyAndPathTraversalExecutableNames() {
        let invalidNames = [
            "",
            ".",
            "..",
            "../DeckBar",
            "../../usr/bin/true",
            "sub/DeckBar",
            "sub\\DeckBar",
            "Deck..Bar",
            "DeckBar\0evil"
        ]
        for invalidName in invalidNames {
            XCTAssertFalse(
                UpdateInstallPlanner.isValidExecutableName(invalidName),
                "Expected invalid executable name to be rejected: \(invalidName)"
            )
            let facts = UpdateBundleFacts(
                bundleIdentifier: UpdateInstallPlanner.expectedBundleIdentifier,
                executableName: invalidName,
                mainExecutableExists: true
            )
            XCTAssertThrowsError(try UpdateInstallPlanner.validateBundleFacts(facts)) { error in
                XCTAssertEqual(error as? UpdateFailure, .missingMainExecutable)
            }
        }
        XCTAssertTrue(UpdateInstallPlanner.isValidExecutableName("DeckBar"))
    }
}
