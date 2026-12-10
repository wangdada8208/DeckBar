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
            // runSwapCommand's path-shape gate (U-P1-01) requires the
            // planner's incoming naming pattern, a valid Info.plist with
            // our bundle id on both bundles, and a codesign-valid incoming
            // bundle - build the fakes to that bar (mirrors
            // MacUpdateInstallerIntegrationTests.makeFakeApp).
            let incoming = directory.appendingPathComponent(".DeckBar.app.incoming.2147483647", isDirectory: true)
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
            for bundle in [target, incoming] {
                try fm.createDirectory(at: bundle.appendingPathComponent("Contents/MacOS", isDirectory: true), withIntermediateDirectories: true)
                try plist.write(to: bundle.appendingPathComponent("Contents/Info.plist"), atomically: true, encoding: .utf8)
                try "int main() { return 0; }\n".write(to: bundle.appendingPathComponent("Contents/MacOS/main.c"), atomically: true, encoding: .utf8)
                let build = try await MacCommandRunner.run(executablePath: "/usr/bin/clang", arguments: [bundle.appendingPathComponent("Contents/MacOS/main.c").path, "-o", bundle.appendingPathComponent("Contents/MacOS/DeckBar").path], timeout: .seconds(30))
                guard build.terminationStatus == 0 else { return false }
                let sign = try await MacCommandRunner.run(executablePath: "/usr/bin/codesign", arguments: ["--force", "--deep", "--sign", "-", "--timestamp=none", bundle.path], timeout: .seconds(30))
                guard sign.terminationStatus == 0 else { return false }
            }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = [(forceRollback ? rollback : install).path, String(Int32.max),
                                 target.path, incoming.path, archive.path, staging.path, replacementExecutable.path]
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
