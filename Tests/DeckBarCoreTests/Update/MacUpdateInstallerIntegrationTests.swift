#if os(macOS)
import CryptoKit
import XCTest
@testable import DeckBarCore
@testable import DeckBarMacOS

final class MacUpdateInstallerIntegrationTests: XCTestCase {
    #if DEBUG
    func testRealArchiveVerificationAtomicReplacementAndRollback() async throws {
        let replacementExecutable = Bundle(for: MacUpdateInstallerIntegrationTests.self).bundleURL
            .deletingLastPathComponent().appendingPathComponent("DeckBar")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: replacementExecutable.path))
        let fileManager = FileManager.default
        let rootURL = fileManager.temporaryDirectory
            .appendingPathComponent("DeckBarUpdaterIntegration-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: rootURL) }

        let backend = MacUpdateInstallerBackend(
            openCommandForTesting: "/usr/bin/true",
            replacementExecutable: replacementExecutable,
            signaturePolicy: .allowAdHocForTesting,
            settleDelaySeconds: 0,
            backupCleanupDelaySeconds: 0
        )
        let sourceAppURL = rootURL.appendingPathComponent("source/DeckBar.app", isDirectory: true)
        try await makeFakeApp(at: sourceAppURL, marker: "new-version")

        let archiveName = "DeckBar-v9.9.9-arm64.zip"
        let archiveURL = rootURL.appendingPathComponent(archiveName)
        try await runCommand("/usr/bin/ditto", [
            "-c", "-k", "--sequesterRsrc", "--keepParent",
            sourceAppURL.path,
            archiveURL.path
        ])
        let expectedSHA256 = try sha256Hex(forFileAt: archiveURL)
        let archiveAttributes = try fileManager.attributesOfItem(atPath: archiveURL.path)
        let archiveSizeBytes = (archiveAttributes[.size] as? NSNumber)?.int64Value ?? 0
        let zipAsset = ReleaseAsset(
            id: 1,
            name: archiveName,
            apiURL: "https://api.github.com/repos/wangdada8208/DeckBar/releases/assets/1",
            browserDownloadURL: "https://github.com/wangdada8208/DeckBar/releases/download/v9.9.9/\(archiveName)",
            sizeBytes: archiveSizeBytes
        )
        let update = AvailableUpdate(
            version: SemanticVersion(major: 9, minor: 9, patch: 9),
            tagName: "v9.9.9",
            releaseURL: "https://github.com/wangdada8208/DeckBar/releases/tag/v9.9.9",
            releaseNotes: "integration test",
            zipAsset: zipAsset,
            checksumAsset: nil,
            publishedAt: nil
        )

        let staged = try await backend.verifyAndStage(
            update: update,
            archiveURL: archiveURL,
            expectedSHA256: expectedSHA256
        )
        let extractedMarker = try String(
            contentsOf: staged.stagedAppURL.appendingPathComponent("Contents/Resources/version-marker.txt"),
            encoding: .utf8
        )
        XCTAssertEqual(extractedMarker, "new-version")

        let installDirectoryURL = rootURL.appendingPathComponent("install", isDirectory: true)
        try fileManager.createDirectory(at: installDirectoryURL, withIntermediateDirectories: true)
        let targetAppURL = installDirectoryURL.appendingPathComponent("DeckBar.app", isDirectory: true)
        try await makeFakeApp(at: targetAppURL, marker: "old-version")

        try await backend.scheduleInstallation(
            of: staged,
            replacingAppAt: targetAppURL,
            processID: 999_999
        )

        let replacementSucceeded = try await waitForMarker("new-version", in: targetAppURL)
        XCTAssertTrue(replacementSucceeded)
        // The replacement script deliberately waits (sleep 3 + sleep 2)
        // after the swap so the new instance can start before the old app
        // leftovers, staging dir and archive are removed. Poll briefly
        // for that cleanup instead of asserting it has already happened.
        let leftoverPaths = [
            installDirectoryURL.appendingPathComponent(".DeckBar.app.backup.999999").path,
            installDirectoryURL.appendingPathComponent(".DeckBar.app.incoming.999999").path,
            staged.stagingDirectoryURL.path,
            archiveURL.path,
        ]
        var cleanedUp = false
        for _ in 0..<100 {
            if leftoverPaths.allSatisfy({ !fileManager.fileExists(atPath: $0) }) {
                cleanedUp = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(cleanedUp, "replacement script should remove backup/incoming/staging/archive after its settle window: \(leftoverPaths)")
        for leftoverPath in leftoverPaths where fileManager.fileExists(atPath: leftoverPath) {
            XCTFail("leftover not cleaned up: \(leftoverPath)")
        }

        let rollbackDirectoryURL = rootURL.appendingPathComponent("rollback", isDirectory: true)
        try fileManager.createDirectory(at: rollbackDirectoryURL, withIntermediateDirectories: true)
        let rollbackTargetURL = rollbackDirectoryURL.appendingPathComponent("DeckBar.app", isDirectory: true)
        try await makeFakeApp(at: rollbackTargetURL, marker: "rollback-original")
        let rollbackIncomingURL = rollbackDirectoryURL.appendingPathComponent(".DeckBar.app.incoming.999999", isDirectory: true)
        try fileManager.createDirectory(at: rollbackIncomingURL, withIntermediateDirectories: true)
        let rollbackBackupURL = rollbackDirectoryURL.appendingPathComponent(".DeckBar.app.backup.999999", isDirectory: true)
        let rollbackScriptURL = rootURL.appendingPathComponent("rollback-test.sh")
        let rollbackScript = MacUpdateInstallerBackend.replacementShellScript(
            openCommand: "/usr/bin/true",
            simulateIncomingRemovalForRollbackTest: true,
            settleDelaySeconds: 0,
            backupCleanupDelaySeconds: 0
        )
        XCTAssertTrue(rollbackScript.contains("app pid $pid exited after ${wait_count}s"))
        try rollbackScript.write(to: rollbackScriptURL, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: rollbackScriptURL.path)

        let rollbackResult = try await MacCommandRunner.run(
            executablePath: "/bin/sh",
            arguments: [
                rollbackScriptURL.path,
                "999999",
                rollbackTargetURL.path,
                rollbackIncomingURL.path,
                "",
                "",
                replacementExecutable.path
            ],
            timeout: .seconds(10)
        )
        XCTAssertNotEqual(rollbackResult.terminationStatus, 0)
        let rollbackMarker = try String(
            contentsOf: rollbackTargetURL.appendingPathComponent("Contents/Resources/version-marker.txt"),
            encoding: .utf8
        )
        XCTAssertEqual(rollbackMarker, "rollback-original")
        XCTAssertFalse(fileManager.fileExists(atPath: rollbackBackupURL.path))
    }
    #endif

    func testVerifyAndStageRejectsAdHocSignedBundleByDefault() async throws {
        let replacementExecutable = Bundle(for: MacUpdateInstallerIntegrationTests.self).bundleURL
            .deletingLastPathComponent().appendingPathComponent("DeckBar")
        let fileManager = FileManager.default
        let rootURL = fileManager.temporaryDirectory
            .appendingPathComponent("DeckBarAdHocReject-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: rootURL) }

        let backend = MacUpdateInstallerBackend(
            openCommandForTesting: "/usr/bin/true",
            replacementExecutable: replacementExecutable
        )
        let (update, archiveURL, expectedSHA256) = try await makeArchivedFakeUpdate(in: rootURL, marker: "adhoc-reject")

        do {
            _ = try await backend.verifyAndStage(
                update: update,
                archiveURL: archiveURL,
                expectedSHA256: expectedSHA256
            )
            XCTFail("Expected verifyAndStage to reject ad-hoc-signed bundle by default")
        } catch let failure as UpdateFailure {
            XCTAssertEqual(failure, .codeSignatureInvalid)
        }
    }

    func testVerifyAndStageRejectsMismatchedTeamIdentifier() async throws {
        let replacementExecutable = Bundle(for: MacUpdateInstallerIntegrationTests.self).bundleURL
            .deletingLastPathComponent().appendingPathComponent("DeckBar")
        let fileManager = FileManager.default
        let rootURL = fileManager.temporaryDirectory
            .appendingPathComponent("DeckBarTeamReject-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: rootURL) }

        let backend = MacUpdateInstallerBackend(
            openCommandForTesting: "/usr/bin/true",
            replacementExecutable: replacementExecutable,
            signaturePolicy: .strictDeveloperID(expectedTeamIdentifier: "ABCDE12345")
        )
        let (update, archiveURL, expectedSHA256) = try await makeArchivedFakeUpdate(in: rootURL, marker: "wrong-team")

        do {
            _ = try await backend.verifyAndStage(
                update: update,
                archiveURL: archiveURL,
                expectedSHA256: expectedSHA256
            )
            XCTFail("Expected verifyAndStage to reject bundle with mismatched Team ID")
        } catch let failure as UpdateFailure {
            XCTAssertEqual(failure, .codeSignatureInvalid)
        }
    }

    #if DEBUG
    func testVerifyAndStageRejectsMissingHelperBinaryMissingPlistAndMismatchedMetadata() async throws {
        let replacementExecutable = Bundle(for: MacUpdateInstallerIntegrationTests.self).bundleURL
            .deletingLastPathComponent().appendingPathComponent("DeckBar")
        let fileManager = FileManager.default
        let backend = MacUpdateInstallerBackend(
            openCommandForTesting: "/usr/bin/true",
            replacementExecutable: replacementExecutable,
            signaturePolicy: .allowAdHocForTesting,
            settleDelaySeconds: 0,
            backupCleanupDelaySeconds: 0
        )

        enum Mutation {
            case missingBinary
            case missingPlist
            case wrongLabel
            case wrongBundleProgram
            case wrongAssociatedID
            case missingMachServices
            case wrongMachServiceName
            case disabledMachService
            case integerMachServiceValue
            case nestedDottedMachService
        }

        let cases: [(String, Mutation, String)] = [
            ("missingBinary", .missingBinary, "特权助手"),
            ("missingPlist", .missingPlist, "描述文件无效"),
            ("wrongLabel", .wrongLabel, "描述文件无效"),
            ("wrongBundleProgram", .wrongBundleProgram, "描述文件无效"),
            ("wrongAssociatedID", .wrongAssociatedID, "描述文件无效"),
            ("missingMachServices", .missingMachServices, "描述文件无效"),
            ("wrongMachServiceName", .wrongMachServiceName, "描述文件无效"),
            ("disabledMachService", .disabledMachService, "描述文件无效"),
            ("integerMachServiceValue", .integerMachServiceValue, "描述文件无效"),
            ("nestedDottedMachService", .nestedDottedMachService, "描述文件无效")
        ]

        for (name, mutation, expectedSubstring) in cases {
            let rootURL = fileManager.temporaryDirectory
                .appendingPathComponent("DeckBarHelperReject-\(name)-\(UUID().uuidString)", isDirectory: true)
            try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
            defer { try? fileManager.removeItem(at: rootURL) }

            let sourceAppURL = rootURL.appendingPathComponent("source/DeckBar.app", isDirectory: true)
            try await makeFakeApp(at: sourceAppURL, marker: name)
            let helperURL = sourceAppURL.appendingPathComponent(UpdateInstallPlanner.expectedHelperRelativePath)
            let helperPlistURL = sourceAppURL.appendingPathComponent(UpdateInstallPlanner.expectedHelperPlistRelativePath)

            var hasHelper = true
            switch mutation {
            case .missingBinary:
                try fileManager.removeItem(at: helperURL)
                hasHelper = false
            case .missingPlist:
                try fileManager.removeItem(at: helperPlistURL)
            case .wrongLabel:
                try makeHelperPlist(
                    label: "com.deckbar",
                    bundleProgram: UpdateInstallPlanner.expectedHelperRelativePath,
                    associatedIDs: [UpdateInstallPlanner.expectedBundleIdentifier]
                ).write(to: helperPlistURL, atomically: true, encoding: .utf8)
            case .wrongBundleProgram:
                try makeHelperPlist(
                    label: UpdateInstallPlanner.expectedHelperBundleIdentifier,
                    bundleProgram: "Contents/Library/LaunchDaemons/other",
                    associatedIDs: [UpdateInstallPlanner.expectedBundleIdentifier]
                ).write(to: helperPlistURL, atomically: true, encoding: .utf8)
            case .wrongAssociatedID:
                try makeHelperPlist(
                    label: UpdateInstallPlanner.expectedHelperBundleIdentifier,
                    bundleProgram: UpdateInstallPlanner.expectedHelperRelativePath,
                    associatedIDs: ["com.example.other"]
                ).write(to: helperPlistURL, atomically: true, encoding: .utf8)
            case .missingMachServices:
                try makeHelperPlist(
                    label: UpdateInstallPlanner.expectedHelperBundleIdentifier,
                    bundleProgram: UpdateInstallPlanner.expectedHelperRelativePath,
                    associatedIDs: [UpdateInstallPlanner.expectedBundleIdentifier],
                    machServicesXML: ""
                ).write(to: helperPlistURL, atomically: true, encoding: .utf8)
            case .wrongMachServiceName:
                try makeHelperPlist(
                    label: UpdateInstallPlanner.expectedHelperBundleIdentifier,
                    bundleProgram: UpdateInstallPlanner.expectedHelperRelativePath,
                    associatedIDs: [UpdateInstallPlanner.expectedBundleIdentifier],
                    machServicesXML: "<key>MachServices</key><dict><key>com.deckbar.other</key><true/></dict>"
                ).write(to: helperPlistURL, atomically: true, encoding: .utf8)
            case .disabledMachService:
                try makeHelperPlist(
                    label: UpdateInstallPlanner.expectedHelperBundleIdentifier,
                    bundleProgram: UpdateInstallPlanner.expectedHelperRelativePath,
                    associatedIDs: [UpdateInstallPlanner.expectedBundleIdentifier],
                    machServicesXML: "<key>MachServices</key><dict><key>com.deckbar.power-helper</key><false/></dict>"
                ).write(to: helperPlistURL, atomically: true, encoding: .utf8)
            case .integerMachServiceValue:
                try makeHelperPlist(
                    label: UpdateInstallPlanner.expectedHelperBundleIdentifier,
                    bundleProgram: UpdateInstallPlanner.expectedHelperRelativePath,
                    associatedIDs: [UpdateInstallPlanner.expectedBundleIdentifier],
                    machServicesXML: "<key>MachServices</key><dict><key>com.deckbar.power-helper</key><integer>1</integer></dict>"
                ).write(to: helperPlistURL, atomically: true, encoding: .utf8)
            case .nestedDottedMachService:
                try makeHelperPlist(
                    label: UpdateInstallPlanner.expectedHelperBundleIdentifier,
                    bundleProgram: UpdateInstallPlanner.expectedHelperRelativePath,
                    associatedIDs: [UpdateInstallPlanner.expectedBundleIdentifier],
                    machServicesXML: "<key>MachServices</key><dict><key>com</key><dict><key>deckbar</key><dict><key>power-helper</key><true/></dict></dict></dict>"
                ).write(to: helperPlistURL, atomically: true, encoding: .utf8)
            }

            if hasHelper {
                try await runCommand("/usr/bin/codesign", [
                    "--force", "--identifier", UpdateInstallPlanner.expectedHelperBundleIdentifier, "--sign", "-", "--timestamp=none", helperURL.path
                ])
            }
            try await runCommand("/usr/bin/codesign", [
                "--force", "--sign", "-", "--timestamp=none", sourceAppURL.path
            ])

            let archiveName = "DeckBar-v9.9.9-arm64.zip"
            let archiveURL = rootURL.appendingPathComponent(archiveName)
            try await runCommand("/usr/bin/ditto", [
                "-c", "-k", "--sequesterRsrc", "--keepParent",
                sourceAppURL.path,
                archiveURL.path
            ])
            let expectedSHA256 = try sha256Hex(forFileAt: archiveURL)
            let archiveSizeBytes = ((try fileManager.attributesOfItem(atPath: archiveURL.path))[.size] as? NSNumber)?.int64Value ?? 0
            let update = AvailableUpdate(
                version: SemanticVersion(major: 9, minor: 9, patch: 9),
                tagName: "v9.9.9",
                releaseURL: "https://github.com/wangdada8208/DeckBar/releases/tag/v9.9.9",
                releaseNotes: "helper completeness test",
                zipAsset: ReleaseAsset(
                    id: 1,
                    name: archiveName,
                    apiURL: "https://api.github.com/repos/wangdada8208/DeckBar/releases/assets/1",
                    browserDownloadURL: "https://github.com/wangdada8208/DeckBar/releases/download/v9.9.9/\(archiveName)",
                    sizeBytes: archiveSizeBytes
                ),
                checksumAsset: nil,
                publishedAt: nil
            )

            do {
                _ = try await backend.verifyAndStage(
                    update: update,
                    archiveURL: archiveURL,
                    expectedSHA256: expectedSHA256
                )
                XCTFail("Expected verifyAndStage to reject \(name)")
            } catch let failure as UpdateFailure {
                guard case .installFailed(let message) = failure else {
                    return XCTFail("Expected installFailed for \(name), got \(failure)")
                }
                XCTAssertTrue(message.contains(expectedSubstring), "\(name): \(message)")
            }
            XCTAssertFalse(fileManager.fileExists(atPath: archiveURL.path), "archive should be cleaned up on rejection for \(name)")
        }
    }

    func testVerifyAndStagePreservesQuarantineAttribute() async throws {
        let replacementExecutable = Bundle(for: MacUpdateInstallerIntegrationTests.self).bundleURL
            .deletingLastPathComponent().appendingPathComponent("DeckBar")
        let fileManager = FileManager.default
        let rootURL = fileManager.temporaryDirectory
            .appendingPathComponent("DeckBarQuarantineKeep-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: rootURL) }

        let backend = MacUpdateInstallerBackend(
            openCommandForTesting: "/usr/bin/true",
            replacementExecutable: replacementExecutable,
            signaturePolicy: .allowAdHocForTesting,
            settleDelaySeconds: 0,
            backupCleanupDelaySeconds: 0
        )
        let sourceAppURL = rootURL.appendingPathComponent("source/DeckBar.app", isDirectory: true)
        try await makeFakeApp(at: sourceAppURL, marker: "quarantine-check")
        let customXattrName = "com.wangdada8208.deckbar.test-xattr"
        let sourceMarkerURL = sourceAppURL.appendingPathComponent("Contents/Resources/version-marker.txt")
        try await runCommand("/usr/bin/xattr", [
            "-w", customXattrName, "DeckBarTest", sourceMarkerURL.path
        ])

        let archiveName = "DeckBar-v9.9.9-arm64.zip"
        let archiveURL = rootURL.appendingPathComponent(archiveName)
        try await runCommand("/usr/bin/ditto", [
            "-c", "-k", "--sequesterRsrc", "--keepParent",
            sourceAppURL.path,
            archiveURL.path
        ])
        let probeExtractURL = rootURL.appendingPathComponent("ditto-probe", isDirectory: true)
        try fileManager.createDirectory(at: probeExtractURL, withIntermediateDirectories: true)
        try await runCommand("/usr/bin/ditto", ["-xk", archiveURL.path, probeExtractURL.path])
        let dittoPreservesXattr = (try? await MacCommandRunner.run(
            executablePath: "/usr/bin/xattr",
            arguments: ["-p", customXattrName, probeExtractURL.appendingPathComponent("DeckBar.app/Contents/Resources/version-marker.txt").path],
            timeout: .seconds(10)
        ))?.terminationStatus == 0

        let expectedSHA256 = try sha256Hex(forFileAt: archiveURL)
        let archiveAttributes = try fileManager.attributesOfItem(atPath: archiveURL.path)
        let archiveSizeBytes = (archiveAttributes[.size] as? NSNumber)?.int64Value ?? 0
        let update = AvailableUpdate(
            version: SemanticVersion(major: 9, minor: 9, patch: 9),
            tagName: "v9.9.9",
            releaseURL: "https://github.com/wangdada8208/DeckBar/releases/tag/v9.9.9",
            releaseNotes: "quarantine preservation test",
            zipAsset: ReleaseAsset(
                id: 1,
                name: archiveName,
                apiURL: "https://api.github.com/repos/wangdada8208/DeckBar/releases/assets/1",
                browserDownloadURL: "https://github.com/wangdada8208/DeckBar/releases/download/v9.9.9/\(archiveName)",
                sizeBytes: archiveSizeBytes
            ),
            checksumAsset: nil,
            publishedAt: nil
        )

        let staged = try await backend.verifyAndStage(
            update: update,
            archiveURL: archiveURL,
            expectedSHA256: expectedSHA256
        )
        defer { try? fileManager.removeItem(at: staged.stagingDirectoryURL) }

        if dittoPreservesXattr {
            let stagedXattrResult = try await MacCommandRunner.run(
                executablePath: "/usr/bin/xattr",
                arguments: ["-p", customXattrName, staged.stagedAppURL.appendingPathComponent("Contents/Resources/version-marker.txt").path],
                timeout: .seconds(10)
            )
            XCTAssertEqual(stagedXattrResult.terminationStatus, 0, "Expected custom xattr to remain intact after verifyAndStage")
            let stagedXattrValue = String(data: stagedXattrResult.stdout, encoding: .utf8) ?? ""
            XCTAssertTrue(stagedXattrValue.contains("DeckBarTest"))
        }

        try await runCommand("/usr/bin/xattr", [
            "-w", "com.apple.quarantine", "0081;00000000;DeckBarTest;", staged.stagedAppURL.path
        ])

        let installDirectoryURL = rootURL.appendingPathComponent("install", isDirectory: true)
        try fileManager.createDirectory(at: installDirectoryURL, withIntermediateDirectories: true)
        let targetAppURL = installDirectoryURL.appendingPathComponent("DeckBar.app", isDirectory: true)
        try await makeFakeApp(at: targetAppURL, marker: "old-version")

        try await backend.scheduleInstallation(
            of: staged,
            replacingAppAt: targetAppURL,
            processID: 999_999
        )

        let replacementSucceeded = try await waitForMarker("quarantine-check", in: targetAppURL)
        XCTAssertTrue(replacementSucceeded)

        let quarantineResult = try await MacCommandRunner.run(
            executablePath: "/usr/bin/xattr",
            arguments: ["-p", "com.apple.quarantine", targetAppURL.path],
            timeout: .seconds(10)
        )
        XCTAssertEqual(quarantineResult.terminationStatus, 0, "Expected com.apple.quarantine to remain intact after scheduleInstallation")
        let quarantineValue = String(data: quarantineResult.stdout, encoding: .utf8) ?? ""
        XCTAssertTrue(quarantineValue.contains("DeckBarTest"))
    }
    #endif

    private func makeArchivedFakeUpdate(in rootURL: URL, marker: String) async throws -> (AvailableUpdate, URL, String) {
        let fileManager = FileManager.default
        let sourceAppURL = rootURL.appendingPathComponent("source/DeckBar.app", isDirectory: true)
        try await makeFakeApp(at: sourceAppURL, marker: marker)

        let archiveName = "DeckBar-v9.9.9-arm64.zip"
        let archiveURL = rootURL.appendingPathComponent(archiveName)
        try await runCommand("/usr/bin/ditto", [
            "-c", "-k", "--sequesterRsrc", "--keepParent",
            sourceAppURL.path,
            archiveURL.path
        ])
        let expectedSHA256 = try sha256Hex(forFileAt: archiveURL)
        let archiveAttributes = try fileManager.attributesOfItem(atPath: archiveURL.path)
        let archiveSizeBytes = (archiveAttributes[.size] as? NSNumber)?.int64Value ?? 0
        let update = AvailableUpdate(
            version: SemanticVersion(major: 9, minor: 9, patch: 9),
            tagName: "v9.9.9",
            releaseURL: "https://github.com/wangdada8208/DeckBar/releases/tag/v9.9.9",
            releaseNotes: "security test",
            zipAsset: ReleaseAsset(
                id: 1,
                name: archiveName,
                apiURL: "https://api.github.com/repos/wangdada8208/DeckBar/releases/assets/1",
                browserDownloadURL: "https://github.com/wangdada8208/DeckBar/releases/download/v9.9.9/\(archiveName)",
                sizeBytes: archiveSizeBytes
            ),
            checksumAsset: nil,
            publishedAt: nil
        )
        return (update, archiveURL, expectedSHA256)
    }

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
        <plist version="1.0">
        <dict>
          <key>Label</key><string>\(label)</string>
          <key>BundleProgram</key><string>\(bundleProgram)</string>
          <key>AssociatedBundleIdentifiers</key><array>\(associatedItems)</array>
          \(machServicesXML)
          <key>RunAtLoad</key><false/>
        </dict>
        </plist>
        """
    }

    private final class LockedURLCache: @unchecked Sendable {
        private let lock = NSLock()
        private var url: URL?
        func get() -> URL? { lock.withLock { url } }
        func set(_ newURL: URL) { lock.withLock { url = newURL } }
    }

    private static let cachedDummyBinary = LockedURLCache()

    private func sharedDummyBinary() async throws -> URL {
        let fileManager = FileManager.default
        if let existing = Self.cachedDummyBinary.get(), fileManager.isExecutableFile(atPath: existing.path) {
            return existing
        }
        let dir = fileManager.temporaryDirectory.appendingPathComponent("DeckBarInstallerDummy-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        let sourceURL = dir.appendingPathComponent("main.c")
        let binaryURL = dir.appendingPathComponent("DeckBarBin")
        try "int main() { return 0; }\n".write(to: sourceURL, atomically: true, encoding: .utf8)
        try await runCommand("/usr/bin/clang", [sourceURL.path, "-o", binaryURL.path])
        Self.cachedDummyBinary.set(binaryURL)
        return binaryURL
    }

    private func makeFakeApp(at appURL: URL, marker: String) async throws {
        let fileManager = FileManager.default
        let macOSDirectory = appURL.appendingPathComponent("Contents/MacOS", isDirectory: true)
        let resourcesDirectory = appURL.appendingPathComponent("Contents/Resources", isDirectory: true)
        let launchDaemonsDirectory = appURL.appendingPathComponent("Contents/Library/LaunchDaemons", isDirectory: true)
        try fileManager.createDirectory(at: macOSDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: resourcesDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: launchDaemonsDirectory, withIntermediateDirectories: true)
        try marker.write(to: resourcesDirectory.appendingPathComponent("version-marker.txt"), atomically: true, encoding: .utf8)

        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>CFBundleIdentifier</key>
          <string>com.wangdada8208.deckbar</string>
          <key>CFBundleExecutable</key>
          <string>DeckBar</string>
          <key>CFBundlePackageType</key>
          <string>APPL</string>
        </dict>
        </plist>
        """
        try plist.write(to: appURL.appendingPathComponent("Contents/Info.plist"), atomically: true, encoding: .utf8)

        let dummyBinary = try await sharedDummyBinary()
        let executableURL = macOSDirectory.appendingPathComponent("DeckBar")
        try fileManager.copyItem(at: dummyBinary, to: executableURL)

        let helperURL = appURL.appendingPathComponent(UpdateInstallPlanner.expectedHelperRelativePath)
        try fileManager.copyItem(at: dummyBinary, to: helperURL)
        try makeHelperPlist(
            label: UpdateInstallPlanner.expectedHelperBundleIdentifier,
            bundleProgram: UpdateInstallPlanner.expectedHelperRelativePath,
            associatedIDs: [UpdateInstallPlanner.expectedBundleIdentifier]
        ).write(
            to: appURL.appendingPathComponent(UpdateInstallPlanner.expectedHelperPlistRelativePath),
            atomically: true,
            encoding: .utf8
        )
        try await runCommand("/usr/bin/codesign", [
            "--force", "--identifier", UpdateInstallPlanner.expectedHelperBundleIdentifier, "--sign", "-", "--timestamp=none", helperURL.path
        ])
        try await runCommand("/usr/bin/codesign", [
            "--force", "--sign", "-", "--timestamp=none", appURL.path
        ])
    }

    private func sha256Hex(forFileAt fileURL: URL) throws -> String {
        let data = try Data(contentsOf: fileURL)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func waitForMarker(_ expectedMarker: String, in appURL: URL) async throws -> Bool {
        let markerURL = appURL.appendingPathComponent("Contents/Resources/version-marker.txt")
        for _ in 0..<60 {
            if let marker = try? String(contentsOf: markerURL, encoding: .utf8), marker == expectedMarker {
                return true
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    @discardableResult
    private func runCommand(_ executablePath: String, _ arguments: [String]) async throws -> CommandResult {
        let result = try await MacCommandRunner.run(
            executablePath: executablePath,
            arguments: arguments,
            timeout: .seconds(30)
        )
        let stderr = String(data: result.stderr, encoding: .utf8) ?? ""
        XCTAssertEqual(result.terminationStatus, 0, stderr)
        return result
    }
}
#endif
