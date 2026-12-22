#if os(macOS)
import AppKit
import CoreGraphics
import Dispatch
import Foundation
import ImageIO
import os
import XCTest
@testable import DeckBarMacOS

final class ClipboardThumbnailCacheTests: XCTestCase {
    private func makeTemporaryDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeckBarThumbnailCacheTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writePNG(width: Int, height: Int, to url: URL) throws {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            XCTFail("Failed to allocate CGContext for test PNG")
            return
        }

        context.setFillColor(red: 0.18, green: 0.45, blue: 0.85, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 0.95, green: 0.72, blue: 0.2, alpha: 1.0)
        context.fill(CGRect(x: width / 4, y: height / 4, width: width / 2, height: height / 2))

        guard let cgImage = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(
                  url as CFURL,
                  "public.png" as CFString,
                  1,
                  nil
              ) else {
            XCTFail("Failed to create CGImageDestination for test PNG")
            return
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    func testTargetPixelSizeClampsDisplayScale() {
        XCTAssertEqual(ClipboardThumbnailCache.targetPixelSize(forDisplayScale: 0.5), 36)
        XCTAssertEqual(ClipboardThumbnailCache.targetPixelSize(forDisplayScale: 1.0), 36)
        XCTAssertEqual(ClipboardThumbnailCache.targetPixelSize(forDisplayScale: 2.0), 72)
        XCTAssertEqual(ClipboardThumbnailCache.targetPixelSize(forDisplayScale: 3.0), 108)
        XCTAssertEqual(ClipboardThumbnailCache.targetPixelSize(forDisplayScale: 4.0), 108)
    }

    @MainActor
    func testDownsamples480x480AndRectangularPNGsToTargetPixelLimit() async throws {
        let dir = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let squareURL = dir.appendingPathComponent("square-480.png")
        try writePNG(width: 480, height: 480, to: squareURL)

        let wideURL = dir.appendingPathComponent("wide-480x240.png")
        try writePNG(width: 480, height: 240, to: wideURL)

        let cache = ClipboardThumbnailCache(maxPixelSize: 108)

        let loadedSquare = await cache.loadThumbnail(forPath: squareURL.path)
        let squareImage = try XCTUnwrap(loadedSquare)
        let squareCG = try XCTUnwrap(squareImage.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertLessThanOrEqual(squareCG.width, 108)
        XCTAssertLessThanOrEqual(squareCG.height, 108)
        XCTAssertEqual(squareCG.width, 108)
        XCTAssertEqual(squareCG.height, 108)

        let loadedWide = await cache.loadThumbnail(forPath: wideURL.path)
        let wideImage = try XCTUnwrap(loadedWide)
        let wideCG = try XCTUnwrap(wideImage.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertEqual(wideCG.width, 108)
        XCTAssertEqual(wideCG.height, 54)
        XCTAssertEqual(wideImage.size.width, 108)
        XCTAssertEqual(wideImage.size.height, 54)
    }

    @MainActor
    func testCacheHitSkipsDiskReads() async throws {
        let dir = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pngURL = dir.appendingPathComponent("cached.png")
        try writePNG(width: 480, height: 480, to: pngURL)

        let decodeCount = OSAllocatedUnfairLock(initialState: 0)
        let cache = ClipboardThumbnailCache(maxPixelSize: 72) { path, maxPixelSize in
            decodeCount.withLock { $0 += 1 }
            return ClipboardThumbnailCache.decodeThumbnailCGImage(atPath: path, maxPixelSize: maxPixelSize)
        }

        XCTAssertNil(cache.cachedImage(forPath: pngURL.path))
        let firstLoaded = await cache.loadThumbnail(forPath: pngURL.path)
        let first = try XCTUnwrap(firstLoaded)
        XCTAssertEqual(decodeCount.withLock { $0 }, 1)

        // Delete the file from disk to prove subsequent cache hits do not touch disk.
        try FileManager.default.removeItem(at: pngURL)

        let syncHit = try XCTUnwrap(cache.cachedImage(forPath: pngURL.path))
        let asyncLoaded = await cache.loadThumbnail(forPath: pngURL.path)
        let asyncHit = try XCTUnwrap(asyncLoaded)
        XCTAssertTrue(first === syncHit)
        XCTAssertTrue(first === asyncHit)
        XCTAssertEqual(decodeCount.withLock { $0 }, 1)
    }

    @MainActor
    func testMissingAndCorruptFilesReturnNilWithoutCachingFailure() async throws {
        let dir = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let missingPath = dir.appendingPathComponent("does-not-exist.png").path
        let corruptURL = dir.appendingPathComponent("corrupt.png")
        try Data("not-a-valid-png".utf8).write(to: corruptURL)

        let cache = ClipboardThumbnailCache(maxPixelSize: 108)

        let missingImage = await cache.loadThumbnail(forPath: missingPath)
        XCTAssertNil(missingImage)
        XCTAssertNil(cache.cachedImage(forPath: missingPath))

        let corruptImage = await cache.loadThumbnail(forPath: corruptURL.path)
        XCTAssertNil(corruptImage)
        XCTAssertNil(cache.cachedImage(forPath: corruptURL.path))

        // Replacing the corrupt file with a valid PNG should succeed on retry.
        try writePNG(width: 480, height: 480, to: corruptURL)
        let recovered = await cache.loadThumbnail(forPath: corruptURL.path)
        XCTAssertNotNil(recovered)
        XCTAssertNotNil(cache.cachedImage(forPath: corruptURL.path))
    }

    @MainActor
    func testConcurrentRequestsCoalesceIntoSingleDecode() async throws {
        let dir = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pngURL = dir.appendingPathComponent("coalesce.png")
        try writePNG(width: 480, height: 480, to: pngURL)

        let decodeCount = OSAllocatedUnfairLock(initialState: 0)
        let decodeStarted = AsyncStream<Void>.makeStream()
        let decodeStartedContinuation = decodeStarted.continuation
        let releaseDecode = DispatchSemaphore(value: 0)

        let cache = ClipboardThumbnailCache(maxPixelSize: 108) { path, maxPixelSize in
            decodeCount.withLock { $0 += 1 }
            decodeStartedContinuation.yield(())
            _ = releaseDecode.wait(timeout: .now() + .seconds(5))
            return ClipboardThumbnailCache.decodeThumbnailCGImage(atPath: path, maxPixelSize: maxPixelSize)
        }

        let tasks = (0..<8).map { _ in
            Task { @MainActor () -> ObjectIdentifier? in
                guard let image = await cache.loadThumbnail(forPath: pngURL.path) else { return nil }
                return ObjectIdentifier(image)
            }
        }

        var startedIterator = decodeStarted.stream.makeAsyncIterator()
        _ = await startedIterator.next()
        await Task.yield()
        releaseDecode.signal()

        var identifiers: [ObjectIdentifier] = []
        for task in tasks {
            let value = await task.value
            let identifier = try XCTUnwrap(value)
            identifiers.append(identifier)
        }

        XCTAssertEqual(decodeCount.withLock { $0 }, 1)
        XCTAssertEqual(Set(identifiers).count, 1)
    }

    @MainActor
    func testEvictionClearsCachedEntriesAndPreventsStaleInFlightPopulation() async throws {
        let dir = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let firstURL = dir.appendingPathComponent("first.png")
        let secondURL = dir.appendingPathComponent("second.png")
        let inFlightURL = dir.appendingPathComponent("inflight.png")
        try writePNG(width: 480, height: 480, to: firstURL)
        try writePNG(width: 480, height: 480, to: secondURL)
        try writePNG(width: 480, height: 480, to: inFlightURL)

        let cache = ClipboardThumbnailCache(maxPixelSize: 108)
        let firstLoaded = await cache.loadThumbnail(forPath: firstURL.path)
        _ = try XCTUnwrap(firstLoaded)
        let secondLoaded = await cache.loadThumbnail(forPath: secondURL.path)
        _ = try XCTUnwrap(secondLoaded)

        cache.remove(paths: [firstURL.path])
        XCTAssertNil(cache.cachedImage(forPath: firstURL.path))
        XCTAssertNotNil(cache.cachedImage(forPath: secondURL.path))

        // Verify evicting an in-flight load prevents it from repopulating the cache.
        let decodeStarted = AsyncStream<Void>.makeStream()
        let decodeStartedContinuation = decodeStarted.continuation
        let releaseDecode = DispatchSemaphore(value: 0)
        let gatedCache = ClipboardThumbnailCache(maxPixelSize: 108) { path, maxPixelSize in
            decodeStartedContinuation.yield(())
            _ = releaseDecode.wait(timeout: .now() + .seconds(5))
            return ClipboardThumbnailCache.decodeThumbnailCGImage(atPath: path, maxPixelSize: maxPixelSize)
        }

        let loadTask = Task { @MainActor () -> Bool in
            await gatedCache.loadThumbnail(forPath: inFlightURL.path) != nil
        }

        var startedIterator = decodeStarted.stream.makeAsyncIterator()
        _ = await startedIterator.next()
        gatedCache.remove(paths: [inFlightURL.path])
        releaseDecode.signal()

        let didReturnImage = await loadTask.value
        XCTAssertFalse(didReturnImage)
        XCTAssertNil(gatedCache.cachedImage(forPath: inFlightURL.path))
    }

    @MainActor
    func testRepeatedLoadsBenchmarkCachedLookupVsSynchronousDecode() async throws {
        let dir = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pngURL = dir.appendingPathComponent("bench-480.png")
        try writePNG(width: 480, height: 480, to: pngURL)

        let iterations = 100
        let clock = ContinuousClock()

        let syncStart = clock.now
        var syncDecodedPixels = 0
        for _ in 0..<iterations {
            if let image = NSImage(contentsOfFile: pngURL.path),
               let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                syncDecodedPixels += cgImage.width
            }
        }
        let syncElapsed = syncStart.duration(to: clock.now)
        XCTAssertEqual(syncDecodedPixels, 480 * iterations)

        let cache = ClipboardThumbnailCache(maxPixelSize: 108)
        let preloaded = await cache.loadThumbnail(forPath: pngURL.path)
        _ = try XCTUnwrap(preloaded)

        let cacheStart = clock.now
        var cachedHits = 0
        for _ in 0..<iterations {
            if cache.cachedImage(forPath: pngURL.path) != nil {
                cachedHits += 1
            }
        }
        let cacheElapsed = cacheStart.duration(to: clock.now)
        XCTAssertEqual(cachedHits, iterations)

        let syncMs = Double(syncElapsed.components.seconds) * 1000
            + Double(syncElapsed.components.attoseconds) / 1e15
        let cacheMs = Double(cacheElapsed.components.seconds) * 1000
            + Double(cacheElapsed.components.attoseconds) / 1e15
        print(
            String(
                format: "BENCH clipboard-thumbnail iterations=%d sync_ms=%.3f cached_ms=%.3f",
                iterations,
                syncMs,
                cacheMs
            )
        )

        XCTAssertLessThan(cacheElapsed, syncElapsed)
        XCTAssertLessThan(cacheElapsed, .milliseconds(50))
    }
}
#endif
