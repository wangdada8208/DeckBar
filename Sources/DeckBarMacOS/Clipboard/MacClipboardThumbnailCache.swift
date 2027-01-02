#if os(macOS)
import AppKit
import DeckBarCore
import Foundation
import ImageIO

@MainActor
final class MacClipboardThumbnailCache {
    static let defaultMaxEntries = 24
    static let defaultMaxTotalCostBytes = 2 * 1024 * 1024
    static let defaultMaxPixelSize = 96

    private let maxPixelSize: Int
    private var cache: BoundedCostLRUCache<String, NSImage>

    init(
        maxEntries: Int = defaultMaxEntries,
        maxTotalCostBytes: Int = defaultMaxTotalCostBytes,
        maxPixelSize: Int = defaultMaxPixelSize
    ) {
        self.maxPixelSize = max(16, maxPixelSize)
        self.cache = BoundedCostLRUCache(maxEntries: maxEntries, maxTotalCost: maxTotalCostBytes)
    }

    var count: Int {
        cache.count
    }

    var totalCostBytes: Int {
        cache.totalCost
    }

    func thumbnail(forPath path: String) -> NSImage? {
        if let cached = cache.value(forKey: path) {
            return cached
        }
        let url = URL(fileURLWithPath: path)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        let cost = max(1, cgImage.bytesPerRow * cgImage.height)
        cache.insert(image, forKey: path, cost: cost)
        return image
    }

    func remove(path: String) {
        cache.removeValue(forKey: path)
    }

    func prune(retainingPaths validPaths: Set<String>) {
        cache.prune(retaining: validPaths)
    }

    func removeAll() {
        cache.removeAll()
    }
}
#endif
