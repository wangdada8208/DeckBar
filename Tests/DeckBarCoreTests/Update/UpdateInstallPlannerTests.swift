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
    }

    func testIncomingNamePatterns() {
        XCTAssertTrue(UpdateInstallPlanner.isDeckBarAppBundleName("DeckBar.app"))
        XCTAssertFalse(UpdateInstallPlanner.isDeckBarAppBundleName("Evil.app"))
        XCTAssertTrue(UpdateInstallPlanner.isIncomingAppName(".DeckBar.app.incoming.456"))
        XCTAssertTrue(UpdateInstallPlanner.isIncomingAppName(".DeckBar.app.incoming.0"))
        XCTAssertFalse(UpdateInstallPlanner.isIncomingAppName(".DeckBar.app.incoming."))
        XCTAssertFalse(UpdateInstallPlanner.isIncomingAppName(".DeckBar.app.incoming.0456"))
        XCTAssertFalse(UpdateInstallPlanner.isIncomingAppName(".DeckBar.app.incoming.abc"))
        XCTAssertFalse(UpdateInstallPlanner.isIncomingAppName("DeckBar.app"))
        XCTAssertFalse(UpdateInstallPlanner.isIncomingAppName(".evil.app.incoming.1"))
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

    func testPowerHelperPlistFactsParsesValidLaunchDaemonPlist() throws {
        let plist: [String: Any] = [
            "Label": UpdateInstallPlanner.expectedHelperBundleIdentifier,
            "BundleProgram": UpdateInstallPlanner.expectedHelperRelativePath,
            "AssociatedBundleIdentifiers": [UpdateInstallPlanner.expectedBundleIdentifier],
            "MachServices": [UpdateInstallPlanner.expectedHelperMachServiceName: true]
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let facts = try XCTUnwrap(UpdateInstallPlanner.powerHelperPlistFacts(plistData: data, helperExecutableExists: true))

        XCTAssertEqual(facts.label, UpdateInstallPlanner.expectedHelperBundleIdentifier)
        XCTAssertEqual(facts.bundleProgram, UpdateInstallPlanner.expectedHelperRelativePath)
        XCTAssertEqual(facts.associatedBundleIdentifiers, [UpdateInstallPlanner.expectedBundleIdentifier])
        XCTAssertEqual(facts.machServices, [UpdateInstallPlanner.expectedHelperMachServiceName: .boolean(true)])
        XCTAssertTrue(facts.helperExecutableExists)
        XCTAssertNil(UpdateInstallPlanner.powerHelperPlistFacts(plistData: Data("not-a-plist".utf8), helperExecutableExists: true))
    }

    func testValidatePowerHelperPlistFactsAcceptsValidBundle() {
        let booleanFacts = UpdatePowerHelperPlistFacts(
            label: UpdateInstallPlanner.expectedHelperBundleIdentifier,
            bundleProgram: UpdateInstallPlanner.expectedHelperRelativePath,
            associatedBundleIdentifiers: [UpdateInstallPlanner.expectedBundleIdentifier],
            machServices: [UpdateInstallPlanner.expectedHelperMachServiceName: .boolean(true)],
            helperExecutableExists: true
        )
        XCTAssertNoThrow(try UpdateInstallPlanner.validatePowerHelperPlistFacts(booleanFacts))

        let dictionaryFacts = UpdatePowerHelperPlistFacts(
            label: UpdateInstallPlanner.expectedHelperBundleIdentifier,
            bundleProgram: UpdateInstallPlanner.expectedHelperRelativePath,
            associatedBundleIdentifiers: [UpdateInstallPlanner.expectedBundleIdentifier],
            machServices: [UpdateInstallPlanner.expectedHelperMachServiceName: .dictionary],
            helperExecutableExists: true
        )
        XCTAssertNoThrow(try UpdateInstallPlanner.validatePowerHelperPlistFacts(dictionaryFacts))
    }

    func testValidatePowerHelperPlistFactsRejectsMissingHelperExecutable() {
        let facts = UpdatePowerHelperPlistFacts(
            label: UpdateInstallPlanner.expectedHelperBundleIdentifier,
            bundleProgram: UpdateInstallPlanner.expectedHelperRelativePath,
            associatedBundleIdentifiers: [UpdateInstallPlanner.expectedBundleIdentifier],
            machServices: [UpdateInstallPlanner.expectedHelperMachServiceName: .boolean(true)],
            helperExecutableExists: false
        )
        XCTAssertThrowsError(try UpdateInstallPlanner.validatePowerHelperPlistFacts(facts)) { error in
            guard case .installFailed(let message)? = error as? UpdateFailure else {
                return XCTFail("Expected installFailed, got \(error)")
            }
            XCTAssertTrue(message.contains("特权助手"))
        }
    }

    func testValidatePowerHelperPlistFactsRejectsMismatchedLabelBundleProgramAndAssociatedBundleIdentifiers() {
        let validMachServices = [UpdateInstallPlanner.expectedHelperMachServiceName: UpdateMachServiceEntry.boolean(true)]
        let invalidCases: [UpdatePowerHelperPlistFacts] = [
            UpdatePowerHelperPlistFacts(
                label: "com.deckbar",
                bundleProgram: UpdateInstallPlanner.expectedHelperRelativePath,
                associatedBundleIdentifiers: [UpdateInstallPlanner.expectedBundleIdentifier],
                machServices: validMachServices,
                helperExecutableExists: true
            ),
            UpdatePowerHelperPlistFacts(
                label: UpdateInstallPlanner.expectedHelperBundleIdentifier,
                bundleProgram: "Contents/Library/LaunchDaemons/other-helper",
                associatedBundleIdentifiers: [UpdateInstallPlanner.expectedBundleIdentifier],
                machServices: validMachServices,
                helperExecutableExists: true
            ),
            UpdatePowerHelperPlistFacts(
                label: UpdateInstallPlanner.expectedHelperBundleIdentifier,
                bundleProgram: UpdateInstallPlanner.expectedHelperRelativePath,
                associatedBundleIdentifiers: ["com.example.other"],
                machServices: validMachServices,
                helperExecutableExists: true
            ),
            UpdatePowerHelperPlistFacts(
                label: UpdateInstallPlanner.expectedHelperBundleIdentifier,
                bundleProgram: UpdateInstallPlanner.expectedHelperRelativePath,
                associatedBundleIdentifiers: [UpdateInstallPlanner.expectedBundleIdentifier, "com.example.extra"],
                machServices: validMachServices,
                helperExecutableExists: true
            ),
            UpdatePowerHelperPlistFacts(
                label: UpdateInstallPlanner.expectedHelperBundleIdentifier,
                bundleProgram: UpdateInstallPlanner.expectedHelperRelativePath,
                associatedBundleIdentifiers: nil,
                machServices: validMachServices,
                helperExecutableExists: true
            )
        ]

        for facts in invalidCases {
            XCTAssertThrowsError(try UpdateInstallPlanner.validatePowerHelperPlistFacts(facts)) { error in
                guard case .installFailed(let message)? = error as? UpdateFailure else {
                    return XCTFail("Expected installFailed for \(facts), got \(error)")
                }
                XCTAssertTrue(message.contains("描述文件无效"))
            }
        }
    }

    func testPowerHelperPlistMachServicesXMLValidationCases() throws {
        func makeXML(machServicesSection: String) -> Data {
            Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0"><dict>
              <key>Label</key><string>\(UpdateInstallPlanner.expectedHelperBundleIdentifier)</string>
              <key>BundleProgram</key><string>\(UpdateInstallPlanner.expectedHelperRelativePath)</string>
              <key>AssociatedBundleIdentifiers</key><array><string>\(UpdateInstallPlanner.expectedBundleIdentifier)</string></array>
              \(machServicesSection)
              <key>RunAtLoad</key><false/>
            </dict></plist>
            """.utf8)
        }

        let validCases = [
            ("booleanTrue", "<key>MachServices</key><dict><key>com.deckbar.power-helper</key><true/></dict>"),
            ("emptyDict", "<key>MachServices</key><dict><key>com.deckbar.power-helper</key><dict/></dict>")
        ]
        for (name, section) in validCases {
            let facts = try XCTUnwrap(
                UpdateInstallPlanner.powerHelperPlistFacts(plistData: makeXML(machServicesSection: section), helperExecutableExists: true),
                name
            )
            XCTAssertNoThrow(try UpdateInstallPlanner.validatePowerHelperPlistFacts(facts), name)
        }

        let invalidCases = [
            ("missingMachServices", ""),
            ("emptyMachServices", "<key>MachServices</key><dict/>"),
            ("wrongServiceOther", "<key>MachServices</key><dict><key>com.deckbar.other</key><true/></dict>"),
            ("wrongServiceOld", "<key>MachServices</key><dict><key>com.deckbar</key><true/></dict>"),
            ("nestedDottedKey", "<key>MachServices</key><dict><key>com</key><dict><key>deckbar</key><dict><key>power-helper</key><true/></dict></dict></dict>"),
            ("disabledFalse", "<key>MachServices</key><dict><key>com.deckbar.power-helper</key><false/></dict>"),
            ("integerOne", "<key>MachServices</key><dict><key>com.deckbar.power-helper</key><integer>1</integer></dict>"),
            ("stringTrue", "<key>MachServices</key><dict><key>com.deckbar.power-helper</key><string>true</string></dict>"),
            ("arrayValue", "<key>MachServices</key><dict><key>com.deckbar.power-helper</key><array/></dict>")
        ]
        for (name, section) in invalidCases {
            let facts = try XCTUnwrap(
                UpdateInstallPlanner.powerHelperPlistFacts(plistData: makeXML(machServicesSection: section), helperExecutableExists: true),
                name
            )
            XCTAssertThrowsError(try UpdateInstallPlanner.validatePowerHelperPlistFacts(facts), name) { error in
                guard case .installFailed(let message)? = error as? UpdateFailure else {
                    return XCTFail("Expected installFailed for \(name), got \(error)")
                }
                XCTAssertTrue(message.contains("描述文件无效"), "\(name): \(message)")
            }
        }
    }
}
