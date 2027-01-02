#if os(macOS)
@testable import DeckBarCore
@testable import DeckBarMacOS
import Foundation
import XCTest

final class MacUpdateSwapSecurityTests: XCTestCase {

    // MARK: bundle plist gate

    func testHasValidDeckBarPlist() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("DeckBarSwapTest-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root.appendingPathComponent("DeckBar.app/Contents", isDirectory: true), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let appURL = root.appendingPathComponent("DeckBar.app", isDirectory: true)
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
          <key>CFBundleIdentifier</key><string>com.wangdada8208.deckbar</string>
          <key>CFBundleExecutable</key><string>DeckBar</string>
        </dict></plist>
        """
        try plist.write(to: appURL.appendingPathComponent("Contents/Info.plist"), atomically: true, encoding: .utf8)
        XCTAssertTrue(MacUpdateInstallerBackend.hasValidDeckBarPlist(at: appURL))

        let evilPlist = plist.replacingOccurrences(of: "com.wangdada8208.deckbar", with: "com.evil.app")
        try evilPlist.write(to: appURL.appendingPathComponent("Contents/Info.plist"), atomically: true, encoding: .utf8)
        XCTAssertFalse(MacUpdateInstallerBackend.hasValidDeckBarPlist(at: appURL))
    }

    func testSwapCommandRejectsBadShapesWithoutRename() {
        // Malformed / foreign shapes return 1 before any rename attempt.
        XCTAssertEqual(MacUpdateInstallerBackend.runSwapCommand(["--swap-staged-app", "/Applications/.DeckBar.app.incoming.4242", "/Applications/Evil.app"]), 1)
        XCTAssertEqual(MacUpdateInstallerBackend.runSwapCommand(["--swap-staged-app", "/Applications/.evil.app", "/Applications/DeckBar.app"]), 1)
        XCTAssertEqual(MacUpdateInstallerBackend.runSwapCommand(["--swap-staged-app", "/Applications/DeckBar.app", "/Applications/DeckBar.app"]), 1)
        XCTAssertEqual(MacUpdateInstallerBackend.runSwapCommand(["--swap-staged-app", "/tmp/.DeckBar.app.incoming.4242", "/Applications/DeckBar.app"]), 1)
        XCTAssertEqual(MacUpdateInstallerBackend.runSwapCommand(["--swap-staged-app", "/tmp/.evil.app", "/tmp/DeckBar.app"]), 1)
        XCTAssertEqual(MacUpdateInstallerBackend.runSwapCommand(["--swap-staged-app", "relative", "/tmp/DeckBar.app"]), 1)
        XCTAssertEqual(MacUpdateInstallerBackend.runSwapCommand(["--swap-staged-app"]), 1)
        XCTAssertNil(MacUpdateInstallerBackend.runSwapCommand(["--not-the-swap-command"]))
    }

    func testFetchLatestReleaseThrowsInvalidReleasePayloadWhenManifestURLMissingOrMalformed() async throws {
        try XCTSkipIf(
            ProcessInfo.processInfo.environment[AppUpdateConfig.manifestURLEnvironmentKey]?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty == false,
            "Skipped when DECKBAR_UPDATE_MANIFEST_URL is set"
        )
        let backend = MacUpdateNetworkBackend()
        let invalidConfigs = [
            AppUpdateConfig(manifestURL: nil),
            AppUpdateConfig(manifestURL: "   "),
            AppUpdateConfig(manifestURL: "not a valid url"),
            AppUpdateConfig(manifestURL: "://bad")
        ]
        for config in invalidConfigs {
            do {
                _ = try await backend.fetchLatestRelease(config: config, authentication: .none)
                XCTFail("Expected invalidReleasePayload for manifestURL=\(String(describing: config.manifestURL))")
            } catch {
                XCTAssertEqual(error as? UpdateFailure, .invalidReleasePayload)
            }
        }
    }

    func testHasValidDeckBarPlistRejectsPathTraversalExecutable() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("DeckBarSwapExecTest-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root.appendingPathComponent("DeckBar.app/Contents", isDirectory: true), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let appURL = root.appendingPathComponent("DeckBar.app", isDirectory: true)
        let traversalPlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
          <key>CFBundleIdentifier</key><string>com.wangdada8208.deckbar</string>
          <key>CFBundleExecutable</key><string>../../usr/bin/true</string>
        </dict></plist>
        """
        try traversalPlist.write(to: appURL.appendingPathComponent("Contents/Info.plist"), atomically: true, encoding: .utf8)
        XCTAssertFalse(MacUpdateInstallerBackend.hasValidDeckBarPlist(at: appURL))
    }

    func testRunSwapCommandRejectsAdHocSignedBundleByDefault() async throws {
        let (root, target, incoming) = try await makeAdHocSwapFixture()
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertEqual(
            MacUpdateInstallerBackend.runSwapCommand(["--swap-staged-app", incoming.path, target.path]),
            1
        )
        let targetMarker = try String(
            contentsOf: target.appendingPathComponent("Contents/Resources/marker.txt"),
            encoding: .utf8
        )
        XCTAssertEqual(targetMarker, "original")
    }

    func testRunSwapCommandRejectsMismatchedTeamIdentifier() async throws {
        let (root, target, incoming) = try await makeAdHocSwapFixture()
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertEqual(
            MacUpdateInstallerBackend.runSwapCommand(
                ["--swap-staged-app", incoming.path, target.path],
                signaturePolicy: .strictDeveloperID(expectedTeamIdentifier: "ABCDE12345")
            ),
            1
        )
        let targetMarker = try String(
            contentsOf: target.appendingPathComponent("Contents/Resources/marker.txt"),
            encoding: .utf8
        )
        XCTAssertEqual(targetMarker, "original")
    }

    func testDesignatedRequirementAndTeamIDParsing() {
        let developerIDOutput = """
        Executable=/Applications/DeckBar.app/Contents/MacOS/DeckBar
        Identifier=com.wangdada8208.deckbar
        CodeDirectory v=20500 size=1000 flags=0x10000(runtime) hashes=10+7 location=embedded
        Authority=Developer ID Application: Example Developer (ABCDE12345)
        Authority=Developer ID Certification Authority
        Authority=Apple Root CA
        TeamIdentifier=ABCDE12345
        """
        XCTAssertEqual(
            MacUpdateInstallerBackend.parseDeveloperIDTeamIdentifier(fromCodesignOutput: developerIDOutput),
            "ABCDE12345"
        )

        let adHocOutput = """
        Executable=/tmp/DeckBar.app/Contents/MacOS/DeckBar
        Identifier=com.wangdada8208.deckbar
        CodeDirectory v=20400 size=500 flags=0x2(adhoc) hashes=5+7 location=embedded
        Signature=adhoc
        TeamIdentifier=not set
        """
        XCTAssertNil(MacUpdateInstallerBackend.parseDeveloperIDTeamIdentifier(fromCodesignOutput: adHocOutput))

        let selfSignedOutput = """
        Executable=/tmp/DeckBar.app/Contents/MacOS/DeckBar
        Identifier=com.wangdada8208.deckbar
        Authority=DeckBar Local Signing
        TeamIdentifier=ABCDE12345
        """
        XCTAssertNil(MacUpdateInstallerBackend.parseDeveloperIDTeamIdentifier(fromCodesignOutput: selfSignedOutput))

        XCTAssertTrue(MacUpdateInstallerBackend.isValidTeamIdentifier("ABCDE12345"))
        XCTAssertFalse(MacUpdateInstallerBackend.isValidTeamIdentifier("not set"))
        XCTAssertFalse(MacUpdateInstallerBackend.isValidTeamIdentifier("abcde12345"))
        XCTAssertFalse(MacUpdateInstallerBackend.isValidTeamIdentifier("ABCDE1234\""))

        let requirement = MacUpdateInstallerBackend.designatedRequirement(teamIdentifier: "ABCDE12345")
        XCTAssertNotNil(requirement)
        XCTAssertEqual(requirement?.hasPrefix("="), false)
        XCTAssertTrue(requirement?.contains("anchor apple generic") == true)
        XCTAssertTrue(requirement?.contains("identifier \"com.wangdada8208.deckbar\"") == true)
        XCTAssertTrue(requirement?.contains("certificate leaf[subject.OU] = \"ABCDE12345\"") == true)
        XCTAssertNil(MacUpdateInstallerBackend.designatedRequirement(teamIdentifier: "not set"))
    }

    func testParseDeveloperIDTeamIdentifierMatchesSanitizedProductionCodesignOutput() {
        let productionFormatOutput = """
        Executable=/Applications/DeckBar.app/Contents/MacOS/DeckBar
        Identifier=com.wangdada8208.deckbar
        Format=app bundle with Mach-O thin (arm64)
        CodeDirectory v=20500 size=1000 flags=0x10000(runtime) hashes=10+7 location=embedded
        Authority=Developer ID Application: Example Owner (T97J93Q237)
        Authority=Developer ID Certification Authority
        Authority=Apple Root CA
        TeamIdentifier=T97J93Q237
        """
        XCTAssertEqual(
            MacUpdateInstallerBackend.parseDeveloperIDTeamIdentifier(fromCodesignOutput: productionFormatOutput),
            "T97J93Q237"
        )
    }

    func testCodesignVerifyArgumentsPrefixesInlineRequirementWithEquals() throws {
        let appURL = URL(fileURLWithPath: "/tmp/DeckBar.app", isDirectory: true)
        let expectedRequirement = try XCTUnwrap(
            MacUpdateInstallerBackend.designatedRequirement(teamIdentifier: "T97J93Q237")
        )
        XCTAssertFalse(expectedRequirement.hasPrefix("="))

        let args = try XCTUnwrap(
            MacUpdateInstallerBackend.codesignVerifyArguments(
                for: appURL,
                policy: .strictDeveloperID(expectedTeamIdentifier: "T97J93Q237")
            )
        )
        XCTAssertEqual(args, ["--verify", "--deep", "--strict", "-R", "=\(expectedRequirement)", appURL.path])

        let flagIndex = try XCTUnwrap(args.firstIndex(of: "-R"))
        let requirementArg = args[flagIndex + 1]
        XCTAssertTrue(requirementArg.hasPrefix("="), "codesign -R requires leading '=' for inline requirement strings")
        XCTAssertEqual(requirementArg, "=\(expectedRequirement)")

        XCTAssertNil(
            MacUpdateInstallerBackend.codesignVerifyArguments(
                for: appURL,
                policy: .strictDeveloperID(expectedTeamIdentifier: "not set")
            )
        )

        #if DEBUG
        XCTAssertEqual(
            MacUpdateInstallerBackend.codesignVerifyArguments(for: appURL, policy: .allowAdHocForTesting),
            ["--verify", "--deep", "--strict", appURL.path]
        )
        #endif
    }

    func testHelperCodesignVerifyArgumentsEnforcesHelperIdentifierAndTeamID() throws {
        let appURL = URL(fileURLWithPath: "/tmp/DeckBar.app", isDirectory: true)
        let expectedHelperURL = appURL.appendingPathComponent("Contents/Library/LaunchDaemons/com.deckbar.power-helper")
        let expectedRequirement = try XCTUnwrap(
            MacUpdateInstallerBackend.designatedRequirement(
                teamIdentifier: "T97J93Q237",
                bundleIdentifier: "com.deckbar.power-helper"
            )
        )
        XCTAssertTrue(expectedRequirement.contains("identifier \"com.deckbar.power-helper\""))
        XCTAssertTrue(expectedRequirement.contains("certificate leaf[subject.OU] = \"T97J93Q237\""))

        let args = try XCTUnwrap(
            MacUpdateInstallerBackend.helperCodesignVerifyArguments(
                for: appURL,
                policy: .strictDeveloperID(expectedTeamIdentifier: "T97J93Q237")
            )
        )
        XCTAssertEqual(args, ["--verify", "--strict", "-R", "=\(expectedRequirement)", expectedHelperURL.path])

        XCTAssertNil(
            MacUpdateInstallerBackend.helperCodesignVerifyArguments(
                for: appURL,
                policy: .strictDeveloperID(expectedTeamIdentifier: "not set")
            )
        )
    }

    #if DEBUG
    func testPassesCodesignVerifyRejectsTamperedNestedHelper() async throws {
        let (root, _, incoming) = try await makeAdHocSwapFixture()
        defer { try? FileManager.default.removeItem(at: root) }

        let helperURL = incoming.appendingPathComponent(UpdateInstallPlanner.expectedHelperRelativePath)
        XCTAssertTrue(MacUpdateInstallerBackend.passesCodesignVerify(at: incoming, policy: .allowAdHocForTesting))

        let tamperedData = try Data(contentsOf: helperURL) + Data([0xDE, 0xAD, 0xBE, 0xEF])
        try tamperedData.write(to: helperURL)
        XCTAssertFalse(MacUpdateInstallerBackend.passesCodesignVerify(at: incoming, policy: .allowAdHocForTesting))
    }

    func testRunSwapCommandRejectsIncomingMissingHelperBinaryAndPreservesTarget() async throws {
        let (root, target, incoming) = try await makeAdHocSwapFixture()
        defer { try? FileManager.default.removeItem(at: root) }

        let helperURL = incoming.appendingPathComponent(UpdateInstallPlanner.expectedHelperRelativePath)
        try FileManager.default.removeItem(at: helperURL)
        try await reSignAppInsideOut(incoming, hasHelper: false)

        XCTAssertFalse(MacUpdateInstallerBackend.hasValidPowerHelperBundle(at: incoming))
        XCTAssertFalse(MacUpdateInstallerBackend.passesCodesignVerify(at: incoming, policy: .allowAdHocForTesting))
        XCTAssertFalse(
            MacUpdateInstallerBackend.passesCodesignVerify(
                at: incoming,
                policy: .strictDeveloperID(expectedTeamIdentifier: "T97J93Q237")
            )
        )
        XCTAssertEqual(
            MacUpdateInstallerBackend.runSwapCommand(
                ["--swap-staged-app", incoming.path, target.path],
                signaturePolicy: .allowAdHocForTesting
            ),
            1
        )
        XCTAssertEqual(
            try String(contentsOf: target.appendingPathComponent("Contents/Resources/marker.txt"), encoding: .utf8),
            "original"
        )
        XCTAssertTrue(FileManager.default.isExecutableFile(
            atPath: target.appendingPathComponent(UpdateInstallPlanner.expectedHelperRelativePath).path
        ))
    }

    func testRunSwapCommandRejectsIncomingMissingHelperPlistAndPreservesTarget() async throws {
        let (root, target, incoming) = try await makeAdHocSwapFixture()
        defer { try? FileManager.default.removeItem(at: root) }

        let helperPlistURL = incoming.appendingPathComponent(UpdateInstallPlanner.expectedHelperPlistRelativePath)
        try FileManager.default.removeItem(at: helperPlistURL)
        try await reSignAppInsideOut(incoming, hasHelper: true)

        XCTAssertFalse(MacUpdateInstallerBackend.hasValidPowerHelperBundle(at: incoming))
        XCTAssertFalse(MacUpdateInstallerBackend.passesCodesignVerify(at: incoming, policy: .allowAdHocForTesting))
        XCTAssertEqual(
            MacUpdateInstallerBackend.runSwapCommand(
                ["--swap-staged-app", incoming.path, target.path],
                signaturePolicy: .allowAdHocForTesting
            ),
            1
        )
        XCTAssertEqual(
            try String(contentsOf: target.appendingPathComponent("Contents/Resources/marker.txt"), encoding: .utf8),
            "original"
        )
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: target.appendingPathComponent(UpdateInstallPlanner.expectedHelperPlistRelativePath).path
        ))
    }

    func testRunSwapCommandRejectsIncomingMismatchedHelperPlistMetadataAndPreservesTarget() async throws {
        let invalidPlists = [
            makeHelperPlist(label: "com.deckbar", bundleProgram: UpdateInstallPlanner.expectedHelperRelativePath, associatedIDs: [UpdateInstallPlanner.expectedBundleIdentifier]),
            makeHelperPlist(label: UpdateInstallPlanner.expectedHelperBundleIdentifier, bundleProgram: "Contents/Library/LaunchDaemons/other", associatedIDs: [UpdateInstallPlanner.expectedBundleIdentifier]),
            makeHelperPlist(label: UpdateInstallPlanner.expectedHelperBundleIdentifier, bundleProgram: UpdateInstallPlanner.expectedHelperRelativePath, associatedIDs: ["com.evil.app"])
        ]

        for plist in invalidPlists {
            let (root, target, incoming) = try await makeAdHocSwapFixture()
            defer { try? FileManager.default.removeItem(at: root) }

            let helperPlistURL = incoming.appendingPathComponent(UpdateInstallPlanner.expectedHelperPlistRelativePath)
            try plist.write(to: helperPlistURL, atomically: true, encoding: .utf8)
            try await reSignAppInsideOut(incoming, hasHelper: true)

            XCTAssertFalse(MacUpdateInstallerBackend.hasValidPowerHelperBundle(at: incoming))
            XCTAssertFalse(MacUpdateInstallerBackend.passesCodesignVerify(at: incoming, policy: .allowAdHocForTesting))
            XCTAssertEqual(
                MacUpdateInstallerBackend.runSwapCommand(
                    ["--swap-staged-app", incoming.path, target.path],
                    signaturePolicy: .allowAdHocForTesting
                ),
                1
            )
            XCTAssertEqual(
                try String(contentsOf: target.appendingPathComponent("Contents/Resources/marker.txt"), encoding: .utf8),
                "original"
            )
        }
    }
    func testRunSwapCommandRejectsInvalidMachServicesAndPreservesTarget() async throws {
        let invalidMachSections = [
            ("missing", ""),
            ("empty", "<key>MachServices</key><dict/>"),
            ("wrongOther", "<key>MachServices</key><dict><key>com.deckbar.other</key><true/></dict>"),
            ("wrongOld", "<key>MachServices</key><dict><key>com.deckbar</key><true/></dict>"),
            ("nestedDotted", "<key>MachServices</key><dict><key>com</key><dict><key>deckbar</key><dict><key>power-helper</key><true/></dict></dict></dict>"),
            ("disabledFalse", "<key>MachServices</key><dict><key>com.deckbar.power-helper</key><false/></dict>"),
            ("integerOne", "<key>MachServices</key><dict><key>com.deckbar.power-helper</key><integer>1</integer></dict>"),
            ("stringTrue", "<key>MachServices</key><dict><key>com.deckbar.power-helper</key><string>true</string></dict>")
        ]

        for (name, machSection) in invalidMachSections {
            let (root, target, incoming) = try await makeAdHocSwapFixture()
            defer { try? FileManager.default.removeItem(at: root) }

            let helperPlistURL = incoming.appendingPathComponent(UpdateInstallPlanner.expectedHelperPlistRelativePath)
            let plist = makeHelperPlist(
                label: UpdateInstallPlanner.expectedHelperBundleIdentifier,
                bundleProgram: UpdateInstallPlanner.expectedHelperRelativePath,
                associatedIDs: [UpdateInstallPlanner.expectedBundleIdentifier],
                machServicesXML: machSection
            )
            try plist.write(to: helperPlistURL, atomically: true, encoding: .utf8)
            try await reSignAppInsideOut(incoming, hasHelper: true)

            XCTAssertFalse(MacUpdateInstallerBackend.hasValidPowerHelperBundle(at: incoming), name)
            XCTAssertFalse(MacUpdateInstallerBackend.passesCodesignVerify(at: incoming, policy: .allowAdHocForTesting), name)
            XCTAssertEqual(
                MacUpdateInstallerBackend.runSwapCommand(
                    ["--swap-staged-app", incoming.path, target.path],
                    signaturePolicy: .allowAdHocForTesting
                ),
                1,
                name
            )
            XCTAssertEqual(
                try String(contentsOf: target.appendingPathComponent("Contents/Resources/marker.txt"), encoding: .utf8),
                "original",
                name
            )
        }
    }

    func testRunSwapCommandAcceptsValidMachServicesBooleanAndDictionary() async throws {
        let validMachSections = [
            ("booleanTrue", "<key>MachServices</key><dict><key>com.deckbar.power-helper</key><true/></dict>"),
            ("dictionary", "<key>MachServices</key><dict><key>com.deckbar.power-helper</key><dict/></dict>")
        ]

        for (name, machSection) in validMachSections {
            let (root, target, incoming) = try await makeAdHocSwapFixture()
            defer { try? FileManager.default.removeItem(at: root) }

            let helperPlistURL = incoming.appendingPathComponent(UpdateInstallPlanner.expectedHelperPlistRelativePath)
            let plist = makeHelperPlist(
                label: UpdateInstallPlanner.expectedHelperBundleIdentifier,
                bundleProgram: UpdateInstallPlanner.expectedHelperRelativePath,
                associatedIDs: [UpdateInstallPlanner.expectedBundleIdentifier],
                machServicesXML: machSection
            )
            try plist.write(to: helperPlistURL, atomically: true, encoding: .utf8)
            try await reSignAppInsideOut(incoming, hasHelper: true)

            XCTAssertTrue(MacUpdateInstallerBackend.hasValidPowerHelperBundle(at: incoming), name)
            XCTAssertTrue(MacUpdateInstallerBackend.passesCodesignVerify(at: incoming, policy: .allowAdHocForTesting), name)
            XCTAssertEqual(
                MacUpdateInstallerBackend.runSwapCommand(
                    ["--swap-staged-app", incoming.path, target.path],
                    signaturePolicy: .allowAdHocForTesting
                ),
                0,
                name
            )
            XCTAssertEqual(
                try String(contentsOf: target.appendingPathComponent("Contents/Resources/marker.txt"), encoding: .utf8),
                "replacement",
                name
            )
        }
    }
    #endif

    private func makeHelperPlist(
        label: String,
        bundleProgram: String,
        associatedIDs: [String],
        machServicesXML: String = "<key>MachServices</key><dict><key>com.deckbar.power-helper</key><true/></dict>"
    ) -> String {
        let associatedItems = associatedIDs.map { "<string>\($0)</string>" }.joined()
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
          <key>Label</key><string>\(label)</string>
          <key>BundleProgram</key><string>\(bundleProgram)</string>
          <key>AssociatedBundleIdentifiers</key><array>\(associatedItems)</array>
          \(machServicesXML)
          <key>RunAtLoad</key><false/>
        </dict></plist>
        """
    }

    private func reSignAppInsideOut(_ bundle: URL, hasHelper: Bool) async throws {
        if hasHelper {
            let helperURL = bundle.appendingPathComponent(UpdateInstallPlanner.expectedHelperRelativePath)
            let signHelper = try await MacCommandRunner.run(
                executablePath: "/usr/bin/codesign",
                arguments: ["--force", "--identifier", UpdateInstallPlanner.expectedHelperBundleIdentifier, "--sign", "-", "--timestamp=none", helperURL.path],
                timeout: .seconds(30)
            )
            XCTAssertEqual(signHelper.terminationStatus, 0)
        }
        let signApp = try await MacCommandRunner.run(
            executablePath: "/usr/bin/codesign",
            arguments: ["--force", "--sign", "-", "--timestamp=none", bundle.path],
            timeout: .seconds(30)
        )
        XCTAssertEqual(signApp.terminationStatus, 0)
    }

    private final class LockedURLCache: @unchecked Sendable {
        private let lock = NSLock()
        private var url: URL?
        func get() -> URL? { lock.withLock { url } }
        func set(_ newURL: URL) { lock.withLock { url = newURL } }
    }

    private static let cachedDummyBinary = LockedURLCache()

    private func sharedDummyBinary() async throws -> URL {
        let fm = FileManager.default
        if let existing = Self.cachedDummyBinary.get(), fm.isExecutableFile(atPath: existing.path) {
            return existing
        }
        let dir = fm.temporaryDirectory.appendingPathComponent("DeckBarSwapDummy-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let sourceURL = dir.appendingPathComponent("main.c")
        let binaryURL = dir.appendingPathComponent("DeckBarBin")
        try "int main(void) { return 0; }\n".write(to: sourceURL, atomically: true, encoding: .utf8)
        let compile = try await MacCommandRunner.run(
            executablePath: "/usr/bin/clang",
            arguments: [sourceURL.path, "-o", binaryURL.path],
            timeout: .seconds(30)
        )
        XCTAssertEqual(compile.terminationStatus, 0)
        Self.cachedDummyBinary.set(binaryURL)
        return binaryURL
    }

    private func makeAdHocSwapFixture() async throws -> (root: URL, target: URL, incoming: URL) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("DeckBarSwapCodeSignTest-\(UUID().uuidString)", isDirectory: true)
        let target = root.appendingPathComponent("DeckBar.app", isDirectory: true)
        let incoming = root.appendingPathComponent(".DeckBar.app.incoming.4242", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        let binaryURL = try await sharedDummyBinary()

        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
          <key>CFBundleIdentifier</key><string>com.wangdada8208.deckbar</string>
          <key>CFBundleExecutable</key><string>DeckBar</string>
          <key>CFBundlePackageType</key><string>APPL</string>
        </dict></plist>
        """
        let helperPlist = makeHelperPlist(
            label: UpdateInstallPlanner.expectedHelperBundleIdentifier,
            bundleProgram: UpdateInstallPlanner.expectedHelperRelativePath,
            associatedIDs: [UpdateInstallPlanner.expectedBundleIdentifier]
        )
        for (bundle, marker) in [(target, "original"), (incoming, "replacement")] {
            let macOSDir = bundle.appendingPathComponent("Contents/MacOS", isDirectory: true)
            let resourcesDir = bundle.appendingPathComponent("Contents/Resources", isDirectory: true)
            let launchDaemonsDir = bundle.appendingPathComponent("Contents/Library/LaunchDaemons", isDirectory: true)
            try fm.createDirectory(at: macOSDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: resourcesDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: launchDaemonsDir, withIntermediateDirectories: true)
            try plist.write(to: bundle.appendingPathComponent("Contents/Info.plist"), atomically: true, encoding: .utf8)
            try marker.write(to: resourcesDir.appendingPathComponent("marker.txt"), atomically: true, encoding: .utf8)
            try fm.copyItem(at: binaryURL, to: macOSDir.appendingPathComponent("DeckBar"))
            try fm.copyItem(at: binaryURL, to: bundle.appendingPathComponent(UpdateInstallPlanner.expectedHelperRelativePath))
            try helperPlist.write(
                to: bundle.appendingPathComponent(UpdateInstallPlanner.expectedHelperPlistRelativePath),
                atomically: true,
                encoding: .utf8
            )
            try await reSignAppInsideOut(bundle, hasHelper: true)
        }
        return (root, target, incoming)
    }

    // MARK: file token store

    func testTokenFileRoundTripAndPermissions() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("DeckBarTokenTest-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let tokenURL = dir.appendingPathComponent("github-token")
        let provider = MacUpdateAuthProvider(environment: [:], tokenFileURL: tokenURL)

        XCTAssertNil(provider.readTokenFile())
        XCTAssertTrue(provider.writeTokenFile("ghp_exampletoken123"))
        XCTAssertEqual(provider.readTokenFile(), "ghp_exampletoken123")

        let attrs = try fm.attributesOfItem(atPath: tokenURL.path)
        let mode = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0o777
        XCTAssertEqual(mode & 0o077, 0, "token file must not be group/other accessible, mode=\(String(mode, radix: 8))")

        // Overwrite keeps restrictive mode and replaces contents.
        XCTAssertTrue(provider.writeTokenFile("ghp_rotated456"))
        XCTAssertEqual(provider.readTokenFile(), "ghp_rotated456")

        XCTAssertTrue(provider.removeTokenFile())
        XCTAssertNil(provider.readTokenFile())
    }

    func testSanitizedTokenRejectsWhitespaceAndEmpty() {
        XCTAssertEqual(MacUpdateAuthProvider.sanitizedToken("  abc123\n"), "abc123")
        XCTAssertEqual(MacUpdateAuthProvider.sanitizedToken("abc123\nsecond-line"), "abc123")
        XCTAssertNil(MacUpdateAuthProvider.sanitizedToken(""))
        XCTAssertNil(MacUpdateAuthProvider.sanitizedToken("   "))
        XCTAssertNil(MacUpdateAuthProvider.sanitizedToken("has space"))
        XCTAssertNil(MacUpdateAuthProvider.sanitizedToken(nil))
    }

    func testFileTokenTakesPrecedenceOverEnvironment() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("DeckBarTokenTest-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let tokenURL = dir.appendingPathComponent("github-token")
        let provider = MacUpdateAuthProvider(
            environment: ["DECKBAR_GITHUB_TOKEN": "env-token-value"],
            tokenFileURL: tokenURL
        )
        try await provider.saveToken("file-token-value")
        let auth = await provider.authentication()
        XCTAssertEqual(auth.token, "file-token-value")
        XCTAssertEqual(auth.source, .fileToken)

        try await provider.clearToken()
        // After clear, file is gone; environment fallback applies.
        let afterClear = await provider.authentication()
        XCTAssertEqual(afterClear.source, .environmentToken)
    }

    // MARK: download filename and temporary directory containment

    func testSafeFileNameRejectsDotSegmentsSeparatorsAndControlCharacters() {
        XCTAssertEqual(MacUpdateNetworkBackend.safeFileName(".."), "DeckBar-update.zip")
        XCTAssertEqual(MacUpdateNetworkBackend.safeFileName("."), "DeckBar-update.zip")
        XCTAssertEqual(MacUpdateNetworkBackend.safeFileName(""), "DeckBar-update.zip")
        XCTAssertEqual(MacUpdateNetworkBackend.safeFileName("   "), "DeckBar-update.zip")
        XCTAssertEqual(MacUpdateNetworkBackend.safeFileName(" .. "), "DeckBar-update.zip")
        XCTAssertEqual(MacUpdateNetworkBackend.safeFileName("../escape.zip"), "DeckBar-update.zip")
        XCTAssertEqual(MacUpdateNetworkBackend.safeFileName("sub/file.zip"), "DeckBar-update.zip")
        XCTAssertEqual(MacUpdateNetworkBackend.safeFileName("sub\\file.zip"), "DeckBar-update.zip")
        XCTAssertEqual(MacUpdateNetworkBackend.safeFileName("bad\0name.zip"), "DeckBar-update.zip")
        XCTAssertEqual(MacUpdateNetworkBackend.safeFileName("bad\nname.zip"), "DeckBar-update.zip")
        XCTAssertEqual(MacUpdateNetworkBackend.safeFileName("DeckBar-v0.12.0-arm64.zip"), "DeckBar-v0.12.0-arm64.zip")
    }

    func testValidatedDestinationURLStaysInsideDownloadDirectory() throws {
        let fm = FileManager.default
        let downloadDir = fm.temporaryDirectory.appendingPathComponent("DeckBarDownloadContainment-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: downloadDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: downloadDir) }

        let resolvedDir = downloadDir.standardizedFileURL.resolvingSymlinksInPath()
        let dotDotDestination = try MacUpdateNetworkBackend.validatedDestinationURL(forAssetNamed: "..", in: downloadDir)
        XCTAssertEqual(dotDotDestination.lastPathComponent, "DeckBar-update.zip")
        XCTAssertEqual(dotDotDestination.deletingLastPathComponent().path, resolvedDir.path)

        let normalDestination = try MacUpdateNetworkBackend.validatedDestinationURL(forAssetNamed: "DeckBar-v0.12.0-arm64.zip", in: downloadDir)
        XCTAssertEqual(normalDestination.lastPathComponent, "DeckBar-v0.12.0-arm64.zip")
        XCTAssertEqual(normalDestination.deletingLastPathComponent().path, resolvedDir.path)
    }

    func testRemoveIfInsideTemporaryDirectoryRefusesRootAndPrefixSibling() throws {
        let fm = FileManager.default
        let sandboxRoot = fm.temporaryDirectory.appendingPathComponent("DeckBarTempContainment-\(UUID().uuidString)", isDirectory: true)
        let fakeTemp = sandboxRoot.appendingPathComponent("tmp", isDirectory: true)
        let prefixSibling = sandboxRoot.appendingPathComponent("tmp-sibling", isDirectory: true)
        let childDir = fakeTemp.appendingPathComponent("DeckBarUpdateStage-child", isDirectory: true)
        let outsideFile = sandboxRoot.appendingPathComponent("outside.txt")
        let escapeSymlink = fakeTemp.appendingPathComponent("escape-link")

        try fm.createDirectory(at: childDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: prefixSibling, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: outsideFile)
        try fm.createSymbolicLink(at: escapeSymlink, withDestinationURL: outsideFile)
        defer { try? fm.removeItem(at: sandboxRoot) }

        XCTAssertFalse(MacUpdateInstallerBackend.isInsideTemporaryDirectory(fm.temporaryDirectory))
        XCTAssertFalse(MacUpdateInstallerBackend.isInsideTemporaryDirectory(fakeTemp, temporaryDirectory: fakeTemp))
        XCTAssertFalse(MacUpdateInstallerBackend.isInsideTemporaryDirectory(prefixSibling, temporaryDirectory: fakeTemp))
        XCTAssertFalse(MacUpdateInstallerBackend.isInsideTemporaryDirectory(escapeSymlink, temporaryDirectory: fakeTemp))
        XCTAssertTrue(MacUpdateInstallerBackend.isInsideTemporaryDirectory(childDir, temporaryDirectory: fakeTemp))

        let backend = MacUpdateInstallerBackend()
        backend.removeIfInsideTemporaryDirectory(fakeTemp, temporaryDirectory: fakeTemp)
        XCTAssertTrue(fm.fileExists(atPath: fakeTemp.path), "temporary directory root must not be removed")

        backend.removeIfInsideTemporaryDirectory(prefixSibling, temporaryDirectory: fakeTemp)
        XCTAssertTrue(fm.fileExists(atPath: prefixSibling.path), "prefix-matching sibling directory must not be removed")

        backend.removeIfInsideTemporaryDirectory(escapeSymlink, temporaryDirectory: fakeTemp)
        XCTAssertTrue(fm.fileExists(atPath: outsideFile.path), "symlink target outside temporary directory must not be removed")

        backend.removeIfInsideTemporaryDirectory(childDir, temporaryDirectory: fakeTemp)
        XCTAssertFalse(fm.fileExists(atPath: childDir.path), "child directory inside temporary directory should be removed")
    }

    func testGhTokenCacheDistinguishesNegativeHitFromMissAndResetsOnClear() {
        let cache = GhTokenCache()
        XCTAssertEqual(cache.lookup(), .miss)

        cache.store(nil)
        XCTAssertEqual(cache.lookup(), .hit(nil))

        cache.store("gho_exampletoken123")
        XCTAssertEqual(cache.lookup(), .hit("gho_exampletoken123"))

        cache.clear()
        XCTAssertEqual(cache.lookup(), .miss)
    }
}
#endif
