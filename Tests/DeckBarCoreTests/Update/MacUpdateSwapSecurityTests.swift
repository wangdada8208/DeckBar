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
