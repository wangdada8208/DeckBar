#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import ImageIO

@MainActor
final class ClipboardThumbnailCache {
    typealias DecodeHandler = @Sendable (_ path: String, _ maxPixelSize: Int) -> CGImage?

    static let shared = ClipboardThumbnailCache()

    nonisolated static let displayPointSize: CGFloat = 36
    nonisolated static let maxDisplayScale: CGFloat = 3
    nonisolated static let defaultMaxPixelSize: Int = Int(displayPointSize * maxDisplayScale)

    nonisolated static func targetPixelSize(forDisplayScale scale: CGFloat) -> Int {
        let clampedScale = min(max(scale, 1), maxDisplayScale)
        return Int((displayPointSize * clampedScale).rounded(.up))
    }

    nonisolated static func decodeThumbnailCGImage(
        atPath path: String,
        maxPixelSize: Int = defaultMaxPixelSize
    ) -> CGImage? {
        guard !path.isEmpty, maxPixelSize > 0 else { return nil }
        let url = URL(fileURLWithPath: path)
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary)
    }

    private struct InFlightLoad {
        let id: UInt64
        let task: Task<CGImage?, Never>
    }

    private let cache = NSCache<NSString, NSImage>()
    private let defaultMaxPixelSize: Int
    private let decode: DecodeHandler
    private var inFlightLoads: [String: InFlightLoad] = [:]
    private var nextLoadID: UInt64 = 0

    init(
        countLimit: Int = 128,
        totalCostLimit: Int = 8 * 1024 * 1024,
        maxPixelSize: Int = ClipboardThumbnailCache.defaultMaxPixelSize,
        decode: @escaping DecodeHandler = { ClipboardThumbnailCache.decodeThumbnailCGImage(atPath: $0, maxPixelSize: $1) }
    ) {
        self.defaultMaxPixelSize = max(1, maxPixelSize)
        self.decode = decode
        cache.countLimit = countLimit
        cache.totalCostLimit = totalCostLimit
    }

    func cachedImage(forPath path: String) -> NSImage? {
        guard !path.isEmpty else { return nil }
        return cache.object(forKey: path as NSString)
    }

    func loadThumbnail(forPath path: String, maxPixelSize: Int? = nil) async -> NSImage? {
        guard !path.isEmpty else { return nil }
        if let cached = cache.object(forKey: path as NSString) {
            return cached
        }

        let targetSize = max(1, maxPixelSize ?? defaultMaxPixelSize)
        let load: InFlightLoad
        if let existing = inFlightLoads[path] {
            load = existing
        } else {
            nextLoadID &+= 1
            let loadID = nextLoadID
            let decode = self.decode
            let task = Task.detached(priority: .userInitiated) {
                decode(path, targetSize)
            }
            load = InFlightLoad(id: loadID, task: task)
            inFlightLoads[path] = load
        }

        let cgImage = await load.task.value

        if let cached = cache.object(forKey: path as NSString) {
            return cached
        }

        guard inFlightLoads[path]?.id == load.id else {
            return nil
        }
        inFlightLoads.removeValue(forKey: path)

        guard let cgImage else { return nil }
        let image = NSImage(
            cgImage: cgImage,
            size: NSSize(width: cgImage.width, height: cgImage.height)
        )
        let cost = max(1, cgImage.bytesPerRow * cgImage.height)
        cache.setObject(image, forKey: path as NSString, cost: cost)
        return image
    }

    func remove(path: String) {
        guard !path.isEmpty else { return }
        cache.removeObject(forKey: path as NSString)
        inFlightLoads.removeValue(forKey: path)?.task.cancel()
    }

    func remove(paths: [String]) {
        for path in paths {
            remove(path: path)
        }
    }

    func removeAll() {
        cache.removeAllObjects()
        let loads = inFlightLoads.values
        inFlightLoads.removeAll()
        for load in loads {
            load.task.cancel()
        }
    }
}
#endif
