#if os(macOS)
import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import DeckBarCore
@testable import DeckBarMacOS

final class MacClipboardMonitorPermissionsTests: XCTestCase {
    private func posixMode(of url: URL) throws -> Int {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return try XCTUnwrap((attrs[.posixPermissions] as? NSNumber)?.intValue)
    }

    private static func makeSamplePNGData() throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(
            data: nil,
            width: 4,
            height: 4,
            bitsPerComponent: 8,
            bytesPerRow: 4 * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw XCTSkip("Could not create CGContext")
        }
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        guard let cgImage = context.makeImage() else {
            throw XCTSkip("Could not create CGImage")
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output as CFMutableData,
            "public.png" as CFString,
            1,
            nil
        ) else {
            throw XCTSkip("Could not create PNG destination")
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw XCTSkip("Could not finalize PNG destination")
        }
        return output as Data
    }

    func testWriteRestrictedHistoryDataEnforcesPermissionsOnNewAndExistingPaths() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .resolvingSymlinksInPath()
            .appendingPathComponent("DeckBarClipboardHistoryPerms-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let supportDir = root.appendingPathComponent("DeckBar", isDirectory: true)
        let historyURL = supportDir.appendingPathComponent("clipboard-history.json", isDirectory: false)
        let initialPayload = Data("{\"v\":1}".utf8)

        try MacClipboardMonitor.writeRestrictedHistoryData(initialPayload, to: historyURL, fileManager: fm)

        let createdDirMode = try posixMode(of: supportDir)
        let createdFileMode = try posixMode(of: historyURL)
        XCTAssertEqual(createdDirMode, 0o700)
        XCTAssertEqual(createdFileMode, 0o600)
        XCTAssertEqual(createdFileMode & 0o077, 0)
        XCTAssertEqual(try Data(contentsOf: historyURL), initialPayload)

        let dirContentsAfterCreate = try fm.contentsOfDirectory(atPath: supportDir.path)
        XCTAssertEqual(dirContentsAfterCreate, ["clipboard-history.json"])

        // Pre-existing permissive directory and file must also be tightened on overwrite.
        try fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o755))], ofItemAtPath: supportDir.path)
        try fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o644))], ofItemAtPath: historyURL.path)

        let updatedPayload = Data("{\"v\":2}".utf8)
        try MacClipboardMonitor.writeRestrictedHistoryData(updatedPayload, to: historyURL, fileManager: fm)

        let tightenedDirMode = try posixMode(of: supportDir)
        let tightenedFileMode = try posixMode(of: historyURL)
        XCTAssertEqual(tightenedDirMode, 0o700)
        XCTAssertEqual(tightenedFileMode, 0o600)
        XCTAssertEqual(tightenedFileMode & 0o077, 0)
        XCTAssertEqual(try Data(contentsOf: historyURL), updatedPayload)

        let dirContentsAfterUpdate = try fm.contentsOfDirectory(atPath: supportDir.path)
        XCTAssertEqual(dirContentsAfterUpdate, ["clipboard-history.json"])
    }

    func testCreateImageThumbnailEnforcesPermissionsOnNewAndExistingCacheDirectories() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .resolvingSymlinksInPath()
            .appendingPathComponent("DeckBarClipboardThumbPerms-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let deckBarCacheDir = root.appendingPathComponent("DeckBar", isDirectory: true)
        let clipboardCacheDir = deckBarCacheDir.appendingPathComponent("Clipboard", isDirectory: true)
        let firstTarget = clipboardCacheDir.appendingPathComponent("thumb-1.png", isDirectory: false)
        let pngData = try Self.makeSamplePNGData()

        let first = try XCTUnwrap(MacClipboardMonitor.createImageThumbnail(from: pngData, at: firstTarget))
        XCTAssertEqual(first.width, 4)
        XCTAssertEqual(first.height, 4)

        XCTAssertEqual(try posixMode(of: deckBarCacheDir), 0o700)
        XCTAssertEqual(try posixMode(of: clipboardCacheDir), 0o700)
        let firstThumbMode = try posixMode(of: firstTarget)
        XCTAssertEqual(firstThumbMode, 0o600)
        XCTAssertEqual(firstThumbMode & 0o077, 0)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: clipboardCacheDir.path), ["thumb-1.png"])

        // Pre-existing permissive DeckBar and Clipboard cache directories must be tightened.
        try fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o755))], ofItemAtPath: deckBarCacheDir.path)
        try fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o755))], ofItemAtPath: clipboardCacheDir.path)

        let secondTarget = clipboardCacheDir.appendingPathComponent("thumb-2.png", isDirectory: false)
        _ = try XCTUnwrap(MacClipboardMonitor.createImageThumbnail(from: pngData, at: secondTarget))

        XCTAssertEqual(try posixMode(of: deckBarCacheDir), 0o700)
        XCTAssertEqual(try posixMode(of: clipboardCacheDir), 0o700)
        let secondThumbMode = try posixMode(of: secondTarget)
        XCTAssertEqual(secondThumbMode, 0o600)
        XCTAssertEqual(secondThumbMode & 0o077, 0)
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: clipboardCacheDir.path)), ["thumb-1.png", "thumb-2.png"])
    }

    @MainActor
    func testStartupTightensExistingHistoryAndCachedThumbnailPermissions() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .resolvingSymlinksInPath()
            .appendingPathComponent("DeckBarClipboardStartupPerms-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let supportDir = root.appendingPathComponent("Support/DeckBar", isDirectory: true)
        let deckBarCacheDir = root.appendingPathComponent("Caches/DeckBar", isDirectory: true)
        let clipboardCacheDir = deckBarCacheDir.appendingPathComponent("Clipboard", isDirectory: true)
        try fm.createDirectory(at: supportDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: clipboardCacheDir, withIntermediateDirectories: true)

        let thumbnailURL = clipboardCacheDir.appendingPathComponent("existing.png", isDirectory: false)
        try Self.makeSamplePNGData().write(to: thumbnailURL)

        let historyURL = supportDir.appendingPathComponent("clipboard-history.json", isDirectory: false)
        let entry = ClipboardEntry(
            content: .image(thumbnailPath: thumbnailURL.path, width: 4, height: 4, byteSize: 64),
            copiedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let encoded = try JSONEncoder().encode([entry])
        try encoded.write(to: historyURL)

        // Simulate legacy umask-default permissions from an earlier release.
        try fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o755))], ofItemAtPath: supportDir.path)
        try fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o755))], ofItemAtPath: deckBarCacheDir.path)
        try fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o755))], ofItemAtPath: clipboardCacheDir.path)
        try fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o644))], ofItemAtPath: historyURL.path)
        try fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o644))], ofItemAtPath: thumbnailURL.path)

        var observedEntries: [ClipboardEntry] = []
        let monitor = MacClipboardMonitor(
            cacheDirectory: clipboardCacheDir,
            historyFileURL: historyURL
        ) { entries in
            observedEntries = entries
        }
        defer { monitor.stop() }

        XCTAssertEqual(observedEntries.count, 1)
        XCTAssertEqual(try posixMode(of: supportDir), 0o700)
        XCTAssertEqual(try posixMode(of: deckBarCacheDir), 0o700)
        XCTAssertEqual(try posixMode(of: clipboardCacheDir), 0o700)

        let historyMode = try posixMode(of: historyURL)
        let thumbMode = try posixMode(of: thumbnailURL)
        XCTAssertEqual(historyMode, 0o600)
        XCTAssertEqual(historyMode & 0o077, 0)
        XCTAssertEqual(thumbMode, 0o600)
        XCTAssertEqual(thumbMode & 0o077, 0)
    }

    @MainActor
    func testStartupQuarantinesCorruptHistoryWithOwnerOnlyPermissions() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .resolvingSymlinksInPath()
            .appendingPathComponent("DeckBarClipboardCorruptPerms-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let supportDir = root.appendingPathComponent("Support/DeckBar", isDirectory: true)
        let clipboardCacheDir = root.appendingPathComponent("Caches/DeckBar/Clipboard", isDirectory: true)
        try fm.createDirectory(at: supportDir, withIntermediateDirectories: true)

        let historyURL = supportDir.appendingPathComponent("clipboard-history.json", isDirectory: false)
        try Data("not valid json {{".utf8).write(to: historyURL)
        try fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o755))], ofItemAtPath: supportDir.path)
        try fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o644))], ofItemAtPath: historyURL.path)

        let monitor = MacClipboardMonitor(
            cacheDirectory: clipboardCacheDir,
            historyFileURL: historyURL
        ) { _ in }
        defer { monitor.stop() }

        XCTAssertEqual(try posixMode(of: supportDir), 0o700)
        XCTAssertFalse(fm.fileExists(atPath: historyURL.path))

        let files = try fm.contentsOfDirectory(at: supportDir, includingPropertiesForKeys: nil)
        let backupURL = try XCTUnwrap(files.first { $0.lastPathComponent.contains(".corrupt.") })
        let backupMode = try posixMode(of: backupURL)
        XCTAssertEqual(backupMode, 0o600)
        XCTAssertEqual(backupMode & 0o077, 0)
    }

    @MainActor
    func testStartupPreservesThumbnailReferencedViaSymlinkedCacheDirectory() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .resolvingSymlinksInPath()
            .appendingPathComponent("DeckBarClipboardSymlinkPerms-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let realRoot = root.appendingPathComponent("Real", isDirectory: true)
        let symlinkRoot = root.appendingPathComponent("Link", isDirectory: true)
        let supportDir = realRoot.appendingPathComponent("Support/DeckBar", isDirectory: true)
        let realCacheDir = realRoot.appendingPathComponent("Caches/DeckBar/Clipboard", isDirectory: true)
        try fm.createDirectory(at: supportDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: realCacheDir, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: symlinkRoot, withDestinationURL: realRoot)

        let symlinkCacheDir = symlinkRoot.appendingPathComponent("Caches/DeckBar/Clipboard", isDirectory: true)
        let symlinkThumbnailURL = symlinkCacheDir.appendingPathComponent("existing.png", isDirectory: false)
        let realThumbnailURL = realCacheDir.appendingPathComponent("existing.png", isDirectory: false)
        try Self.makeSamplePNGData().write(to: realThumbnailURL)
        try fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o644))], ofItemAtPath: realThumbnailURL.path)

        let historyURL = supportDir.appendingPathComponent("clipboard-history.json", isDirectory: false)
        let entry = ClipboardEntry(
            content: .image(thumbnailPath: symlinkThumbnailURL.path, width: 4, height: 4, byteSize: 64),
            copiedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        try JSONEncoder().encode([entry]).write(to: historyURL)

        var observedEntries: [ClipboardEntry] = []
        let monitor = MacClipboardMonitor(
            cacheDirectory: symlinkCacheDir,
            historyFileURL: historyURL
        ) { entries in
            observedEntries = entries
        }
        defer { monitor.stop() }

        XCTAssertEqual(observedEntries.count, 1)
        XCTAssertTrue(fm.fileExists(atPath: realThumbnailURL.path))
        let thumbMode = try posixMode(of: realThumbnailURL)
        XCTAssertEqual(thumbMode, 0o600)
        XCTAssertEqual(thumbMode & 0o077, 0)
    }
}
#endif
