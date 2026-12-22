#if os(macOS)
@testable import DeckBarCore
@testable import DeckBarMacOS
import Foundation
import XCTest

final class MacUpdateSwapSecurityTests: XCTestCase {

    // MARK: swap shape gate (pure)

    func testSwapShapeAcceptsPlannerPaths() {
        XCTAssertTrue(MacUpdateInstallerBackend.swapShapeIsValid(
            incomingPath: "/Applications/.DeckBar.app.incoming.4242",
            targetPath: "/Applications/DeckBar.app"
        ))
    }

    func testSwapShapeRejectsNonDeckBarTarget() {
        XCTAssertFalse(MacUpdateInstallerBackend.swapShapeIsValid(
            incomingPath: "/Applications/.DeckBar.app.incoming.4242",
            targetPath: "/Applications/Evil.app"
        ))
    }

    func testSwapShapeRejectsForeignIncomingName() {
        XCTAssertFalse(MacUpdateInstallerBackend.swapShapeIsValid(
            incomingPath: "/Applications/.evil.app",
            targetPath: "/Applications/DeckBar.app"
        ))
        XCTAssertFalse(MacUpdateInstallerBackend.swapShapeIsValid(
            incomingPath: "/Applications/DeckBar.app",
            targetPath: "/Applications/DeckBar.app"
        ))
    }

    func testSwapShapeRejectsDifferentParents() {
        XCTAssertFalse(MacUpdateInstallerBackend.swapShapeIsValid(
            incomingPath: "/tmp/.DeckBar.app.incoming.4242",
            targetPath: "/Applications/DeckBar.app"
        ))
    }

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
        XCTAssertEqual(MacUpdateInstallerBackend.runSwapCommand(["--swap-staged-app", "/tmp/.evil.app", "/tmp/DeckBar.app"]), 1)
        XCTAssertEqual(MacUpdateInstallerBackend.runSwapCommand(["--swap-staged-app", "relative", "/tmp/DeckBar.app"]), 1)
        XCTAssertEqual(MacUpdateInstallerBackend.runSwapCommand(["--swap-staged-app"]), 1)
        XCTAssertNil(MacUpdateInstallerBackend.runSwapCommand(["--not-the-swap-command"]))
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
        XCTAssertTrue(requirement?.contains("anchor apple generic") == true)
        XCTAssertTrue(requirement?.contains("identifier \"com.wangdada8208.deckbar\"") == true)
        XCTAssertTrue(requirement?.contains("certificate leaf[subject.OU] = \"ABCDE12345\"") == true)
        XCTAssertNil(MacUpdateInstallerBackend.designatedRequirement(teamIdentifier: "not set"))
    }

    private func makeAdHocSwapFixture() async throws -> (root: URL, target: URL, incoming: URL) {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("DeckBarSwapCodeSignTest-\(UUID().uuidString)", isDirectory: true)
        let target = root.appendingPathComponent("DeckBar.app", isDirectory: true)
        let incoming = root.appendingPathComponent(".DeckBar.app.incoming.4242", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        let sourceURL = root.appendingPathComponent("main.c")
        let binaryURL = root.appendingPathComponent("DeckBarBin")
        try "int main(void) { return 0; }\n".write(to: sourceURL, atomically: true, encoding: .utf8)
        let compile = try await MacCommandRunner.run(
            executablePath: "/usr/bin/clang",
            arguments: [sourceURL.path, "-o", binaryURL.path],
            timeout: .seconds(30)
        )
        XCTAssertEqual(compile.terminationStatus, 0)

        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
          <key>CFBundleIdentifier</key><string>com.wangdada8208.deckbar</string>
          <key>CFBundleExecutable</key><string>DeckBar</string>
          <key>CFBundlePackageType</key><string>APPL</string>
        </dict></plist>
        """
        for (bundle, marker) in [(target, "original"), (incoming, "replacement")] {
            let macOSDir = bundle.appendingPathComponent("Contents/MacOS", isDirectory: true)
            let resourcesDir = bundle.appendingPathComponent("Contents/Resources", isDirectory: true)
            try fm.createDirectory(at: macOSDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: resourcesDir, withIntermediateDirectories: true)
            try plist.write(to: bundle.appendingPathComponent("Contents/Info.plist"), atomically: true, encoding: .utf8)
            try marker.write(to: resourcesDir.appendingPathComponent("marker.txt"), atomically: true, encoding: .utf8)
            try fm.copyItem(at: binaryURL, to: macOSDir.appendingPathComponent("DeckBar"))
            let sign = try await MacCommandRunner.run(
                executablePath: "/usr/bin/codesign",
                arguments: ["--force", "--deep", "--sign", "-", "--timestamp=none", bundle.path],
                timeout: .seconds(30)
            )
            XCTAssertEqual(sign.terminationStatus, 0)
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
}
#endif
