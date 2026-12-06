#if os(macOS)
@testable import DeckBarMacOS
import Foundation
import XCTest

final class MacUpdatePropertyTests: XCTestCase, @unchecked Sendable {
    // v0.3.0 6b7d3d6: a failed move must restore the old app with whitespace and Unicode install paths.
    @MainActor
    func testReplacementScriptInstallsOrRestoresTargetContents() async throws {
        let replacementExecutable = Bundle(for: MacUpdatePropertyTests.self).bundleURL
            .deletingLastPathComponent().appendingPathComponent("DeckBar")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: replacementExecutable.path))
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("DeckBarRollback-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let install = root.appendingPathComponent("install.sh")
        let rollback = root.appendingPathComponent("rollback.sh")
        try MacUpdateInstallerBackend.replacementShellScript(openCommand: "/usr/bin/true")
            .write(to: install, atomically: true, encoding: .utf8)
        try MacUpdateInstallerBackend.replacementShellScript(openCommand: "/usr/bin/true", simulateIncomingRemovalForRollbackTest: true)
            .write(to: rollback, atomically: true, encoding: .utf8)

        await assertAsyncProperty(iterations: 200, parallelism: 32, generator: { rng -> (String, String, Bool) in
            (rng.string(), rng.string(), rng.bool())
        }, shrink: { input in
            PropertyShrink.string(input.0).map { ($0, input.1, input.2) }
                + PropertyShrink.string(input.1).map { (input.0, $0, input.2) }
        }) { pathSuffix, marker, forceRollback in
            let label = String(String.UnicodeScalarView(pathSuffix.unicodeScalars.filter { $0.value != 0 }))
            let caseRoot = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let directory = caseRoot.appendingPathComponent("Some Apps \(label)", isDirectory: true)
            let target = directory.appendingPathComponent("DeckBar.app", isDirectory: true)
            let incoming = directory.appendingPathComponent(".incoming", isDirectory: true)
            let backup = directory.appendingPathComponent(".backup", isDirectory: true)
            let archive = directory.appendingPathComponent("update.zip")
            let staging = directory.appendingPathComponent("staging", isDirectory: true)
            let oldContent = "old:\(marker)"
            let newContent = "new:\(marker)"
            defer { try? fm.removeItem(at: caseRoot) }
            for folder in [target, incoming, staging] {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            try oldContent.write(to: target.appendingPathComponent("marker"), atomically: false, encoding: .utf8)
            try newContent.write(to: incoming.appendingPathComponent("marker"), atomically: false, encoding: .utf8)
            try Data().write(to: archive)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = [(forceRollback ? rollback : install).path, String(Int32.max),
                                 target.path, incoming.path, backup.path, archive.path, staging.path, replacementExecutable.path]
            process.standardError = FileHandle.nullDevice
            let status = try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { child in
                    continuation.resume(returning: child.terminationStatus)
                }
                do { try process.run() }
                catch { continuation.resume(throwing: error) }
            }
            let content = try String(contentsOf: target.appendingPathComponent("marker"), encoding: .utf8)
            return status == (forceRollback ? 1 : 0)
                && content == (forceRollback ? oldContent : newContent)
                && !fm.fileExists(atPath: backup.path) && !fm.fileExists(atPath: incoming.path)
                && fm.fileExists(atPath: archive.path) == forceRollback
                && fm.fileExists(atPath: staging.path) == forceRollback
        }
    }
}
#endif
