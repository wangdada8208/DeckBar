#if os(macOS)
import AppKit
import DeckBarCore
import Foundation
import XCTest
@testable import DeckBarMacOS

final class MacClipboardMonitorTests: XCTestCase {
    private final class SendableSemaphore: @unchecked Sendable {
        private let semaphore = DispatchSemaphore(value: 0)

        func signal() {
            semaphore.signal()
        }

        @discardableResult
        func wait(timeout: DispatchTime) -> DispatchTimeoutResult {
            semaphore.wait(timeout: timeout)
        }
    }

    private final class LockedAttemptCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        func next() -> Int {
            lock.lock()
            defer { lock.unlock() }
            count += 1
            return count
        }

        var value: Int {
            lock.lock()
            defer { lock.unlock() }
            return count
        }
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .resolvingSymlinksInPath()
            .appendingPathComponent("DeckBarMonitorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeMinimalPNGData() -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 2,
            pixelsHigh: 2,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        return rep.representation(using: .png, properties: [:])!
    }

    @MainActor
    func testInitDoesNotBlockMainActorOnMultiMegabyteHistoryAndHydratesAsynchronously() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let cacheDir = root.appendingPathComponent("cache", isDirectory: true)
        let historyFile = root.appendingPathComponent("clipboard-history.json")
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let payload = String(repeating: "A", count: 200 * 1024)
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let entries = (0..<24).map { index in
            ClipboardEntry(
                content: .text("\(index)-\(payload)"),
                copiedAt: baseDate.addingTimeInterval(Double(index))
            )
        }
        let encoded = try JSONEncoder().encode(entries)
        XCTAssertGreaterThan(encoded.count, 4 * 1024 * 1024)
        try encoded.write(to: historyFile, options: .atomic)

        var deliveredCounts: [Int] = []
        let pasteboard = NSPasteboard.withUniqueName()
        let start = ContinuousClock.now
        let monitor = MacClipboardMonitor(
            cacheDirectory: cacheDir,
            historyFileURL: historyFile,
            pasteboard: pasteboard
        ) { updated in
            deliveredCounts.append(updated.count)
        }
        let initElapsed = ContinuousClock.now - start
        defer { monitor.stop() }

        XCTAssertTrue(monitor.currentEntries.isEmpty, "init should hydrate asynchronously instead of blocking MainActor")
        XCTAssertLessThan(initElapsed, .milliseconds(500))

        await monitor.waitForInitialLoad()
        XCTAssertEqual(monitor.currentEntries.count, 24)
        XCTAssertEqual(deliveredCounts.last, 24)
    }

    @MainActor
    func testAsyncHydrationQuarantinesCorruptHistoryFile() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let cacheDir = root.appendingPathComponent("cache", isDirectory: true)
        let historyFile = root.appendingPathComponent("clipboard-history.json")
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let corruptBytes = Data("not-valid-json {{{{".utf8)
        try corruptBytes.write(to: historyFile)

        let pasteboard = NSPasteboard.withUniqueName()
        let monitor = MacClipboardMonitor(
            cacheDirectory: cacheDir,
            historyFileURL: historyFile,
            pasteboard: pasteboard
        ) { _ in }
        defer { monitor.stop() }

        await monitor.waitForInitialLoad()

        XCTAssertTrue(monitor.currentEntries.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: historyFile.path))

        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        let backup = try XCTUnwrap(files.first { $0.lastPathComponent.contains(".corrupt.") })
        XCTAssertEqual(try Data(contentsOf: backup), corruptBytes)
    }

    @MainActor
    func testPreHydrationRecordingToggleAndClearUnpinnedPreserveState() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let cacheDir = root.appendingPathComponent("cache", isDirectory: true)
        let historyFile = root.appendingPathComponent("clipboard-history.json")
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let unpinnedThumb = cacheDir.appendingPathComponent("unpinned.png")
        try makeMinimalPNGData().write(to: unpinnedThumb)

        let base = Date(timeIntervalSince1970: 1_700_001_000)
        let pinnedEntry = ClipboardEntry(
            content: .text("keep pinned"),
            copiedAt: base,
            isPinned: true
        )
        let unpinnedText = ClipboardEntry(
            content: .text("drop text"),
            copiedAt: base.addingTimeInterval(1),
            isPinned: false
        )
        let unpinnedImage = ClipboardEntry(
            content: .image(thumbnailPath: unpinnedThumb.path, width: 2, height: 2, byteSize: 64),
            copiedAt: base.addingTimeInterval(2),
            isPinned: false
        )
        try JSONEncoder().encode([pinnedEntry, unpinnedText, unpinnedImage]).write(to: historyFile)

        let pasteboard = NSPasteboard.withUniqueName()
        let monitor = MacClipboardMonitor(
            cacheDirectory: cacheDir,
            historyFileURL: historyFile,
            pasteboard: pasteboard
        ) { _ in }
        defer { monitor.stop() }

        monitor.setRecordingEnabled(false)
        monitor.clearUnpinned()

        await monitor.waitForInitialLoad()
        await monitor.waitForPendingMaintenance()
        await monitor.waitForPendingPersist()

        XCTAssertTrue(monitor.isRecordingPaused)
        XCTAssertEqual(monitor.currentEntries.map(\.id), [pinnedEntry.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: unpinnedThumb.path))

        let persisted = try ClipboardHistoryPersistence.decodeEntries(from: Data(contentsOf: historyFile))
        XCTAssertEqual(persisted.map(\.id), [pinnedEntry.id])
    }

    @MainActor
    func testReconcileCachePrunesOrphansAndEvictsOldestUnpinnedWhileProtectingPinnedAndInFlight() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let cacheDir = root.appendingPathComponent("cache", isDirectory: true)
        let historyFile = root.appendingPathComponent("clipboard-history.json")
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let orphanURL = cacheDir.appendingPathComponent("orphan.png")
        let inFlightURL = cacheDir.appendingPathComponent("inflight.png")
        let pinnedURL = cacheDir.appendingPathComponent("pinned.png")
        let oldUnpinnedURL = cacheDir.appendingPathComponent("old-unpinned.png")
        let newUnpinnedURL = cacheDir.appendingPathComponent("new-unpinned.png")

        try Data(repeating: 0x11, count: 200).write(to: orphanURL)
        try Data(repeating: 0x22, count: 400).write(to: inFlightURL)
        try Data(repeating: 0x33, count: 400).write(to: pinnedURL)
        try Data(repeating: 0x44, count: 400).write(to: oldUnpinnedURL)
        try Data(repeating: 0x55, count: 400).write(to: newUnpinnedURL)

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: t0], ofItemAtPath: pinnedURL.path)
        try FileManager.default.setAttributes([.modificationDate: t0.addingTimeInterval(10)], ofItemAtPath: oldUnpinnedURL.path)
        try FileManager.default.setAttributes([.modificationDate: t0.addingTimeInterval(20)], ofItemAtPath: newUnpinnedURL.path)

        let pinnedEntry = ClipboardEntry(
            content: .image(thumbnailPath: pinnedURL.path, width: 10, height: 10, byteSize: 400),
            copiedAt: t0,
            isPinned: true
        )
        let oldUnpinnedEntry = ClipboardEntry(
            content: .image(thumbnailPath: oldUnpinnedURL.path, width: 10, height: 10, byteSize: 400),
            copiedAt: t0.addingTimeInterval(10),
            isPinned: false
        )
        let newUnpinnedEntry = ClipboardEntry(
            content: .image(thumbnailPath: newUnpinnedURL.path, width: 10, height: 10, byteSize: 400),
            copiedAt: t0.addingTimeInterval(20),
            isPinned: false
        )
        try JSONEncoder().encode([pinnedEntry, oldUnpinnedEntry, newUnpinnedEntry]).write(to: historyFile)

        let pasteboard = NSPasteboard.withUniqueName()
        let monitor = MacClipboardMonitor(
            cacheDirectory: cacheDir,
            historyFileURL: historyFile,
            pasteboard: pasteboard,
            maxThumbnailCacheBytes: 1050
        ) { _ in }
        defer { monitor.stop() }

        monitor.setInFlightThumbnailForTesting(inFlightURL.path, active: true)

        await monitor.waitForInitialLoad()
        await monitor.waitForPendingMaintenance()
        await monitor.waitForPendingPersist()

        XCTAssertFalse(FileManager.default.fileExists(atPath: orphanURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: inFlightURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: pinnedURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldUnpinnedURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: newUnpinnedURL.path))
        XCTAssertEqual(Set(monitor.currentEntries.map(\.id)), Set([pinnedEntry.id, newUnpinnedEntry.id]))
    }

    @MainActor
    func testFlushPendingUnlinksRetriesAfterTransientFailure() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let cacheDir = root.appendingPathComponent("cache", isDirectory: true)
        let historyFile = root.appendingPathComponent("clipboard-history.json")
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let targetURL = cacheDir.appendingPathComponent("retry-target.png")
        try makeMinimalPNGData().write(to: targetURL)

        let entry = ClipboardEntry(
            content: .image(thumbnailPath: targetURL.path, width: 2, height: 2, byteSize: 64),
            copiedAt: Date(timeIntervalSince1970: 1_700_002_000)
        )
        try JSONEncoder().encode([entry]).write(to: historyFile)

        let attempts = LockedAttemptCounter()
        let targetPath = targetURL.path
        let pasteboard = NSPasteboard.withUniqueName()
        let monitor = MacClipboardMonitor(
            cacheDirectory: cacheDir,
            historyFileURL: historyFile,
            pasteboard: pasteboard,
            cleanupRetryDelay: .milliseconds(50),
            fileRemover: { path in
                if path == targetPath, attempts.next() == 1 {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(EBUSY))
                }
                try FileManager.default.removeItem(atPath: path)
            }
        ) { _ in }
        defer { monitor.stop() }

        await monitor.waitForInitialLoad()
        await monitor.waitForPendingMaintenance()

        monitor.delete(id: entry.id)
        await monitor.waitForPendingMaintenance()

        XCTAssertTrue(monitor.hasPendingUnlinks)
        XCTAssertTrue(FileManager.default.fileExists(atPath: targetPath))

        let deadline = ContinuousClock.now + .seconds(2)
        while monitor.hasPendingUnlinks && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
            await monitor.waitForPendingMaintenance()
        }

        XCTAssertGreaterThanOrEqual(attempts.value, 2)
        XCTAssertFalse(monitor.hasPendingUnlinks)
        XCTAssertFalse(FileManager.default.fileExists(atPath: targetPath))
    }

    @MainActor
    func testCopyEntryToPasteboardEnforcesCopyGenerationOrdering() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let cacheDir = root.appendingPathComponent("cache", isDirectory: true)
        let historyFile = root.appendingPathComponent("clipboard-history.json")
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let slowImageURL = cacheDir.appendingPathComponent("slow.png")
        let fastImageURL = cacheDir.appendingPathComponent("fast.png")
        let pngData = makeMinimalPNGData()
        try pngData.write(to: slowImageURL)
        try pngData.write(to: fastImageURL)

        let enteredSlowRead = SendableSemaphore()
        let releaseSlowRead = SendableSemaphore()
        let slowPath = slowImageURL.path

        let pasteboard = NSPasteboard.withUniqueName()
        let monitor = MacClipboardMonitor(
            cacheDirectory: cacheDir,
            historyFileURL: historyFile,
            pasteboard: pasteboard,
            imageDataReader: { url in
                if url.path == slowPath {
                    enteredSlowRead.signal()
                    _ = releaseSlowRead.wait(timeout: .now() + 5)
                }
                return try Data(contentsOf: url)
            }
        ) { _ in }
        defer { monitor.stop() }

        let slowImageEntry = ClipboardEntry(
            content: .image(thumbnailPath: slowImageURL.path, width: 2, height: 2, byteSize: pngData.count),
            copiedAt: Date(timeIntervalSince1970: 1_700_003_000)
        )
        let newerTextEntry = ClipboardEntry(
            content: .text("newer selection"),
            copiedAt: Date(timeIntervalSince1970: 1_700_003_010)
        )
        let fastImageEntry = ClipboardEntry(
            content: .image(thumbnailPath: fastImageURL.path, width: 2, height: 2, byteSize: pngData.count),
            copiedAt: Date(timeIntervalSince1970: 1_700_003_020)
        )

        let slowCopyTask = Task { @MainActor in
            await monitor.copyEntryToPasteboard(slowImageEntry)
        }

        let waitResult = await Task.detached {
            enteredSlowRead.wait(timeout: .now() + 5)
        }.value
        XCTAssertEqual(waitResult, .success, "Image read should execute off MainActor")

        let textResult = await monitor.copyEntryToPasteboard(newerTextEntry)
        XCTAssertTrue(textResult)
        XCTAssertEqual(pasteboard.string(forType: .string), "newer selection")

        releaseSlowRead.signal()
        let slowResult = await slowCopyTask.value
        XCTAssertFalse(slowResult, "Stale image copy must not overwrite a newer pasteboard selection")
        XCTAssertEqual(pasteboard.string(forType: .string), "newer selection")

        let fastImageResult = await monitor.copyEntryToPasteboard(fastImageEntry)
        XCTAssertTrue(fastImageResult)
        let wroteImage = pasteboard.data(forType: .tiff) != nil || pasteboard.data(forType: .png) != nil
        XCTAssertTrue(wroteImage)
    }
}
#endif
