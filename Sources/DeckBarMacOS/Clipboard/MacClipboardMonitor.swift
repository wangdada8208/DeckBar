#if os(macOS)
import AppKit
import ApplicationServices
import CoreGraphics
import DeckBarCore
import Foundation
import ImageIO

@MainActor
final class MacClipboardMonitor {
    private nonisolated static let maxImageInputBytes = 25 * 1024 * 1024
    private nonisolated static let maxThumbnailCacheBytes = 20 * 1024 * 1024
    private nonisolated static let maxThumbnailDimension = 480

    private var store = ClipboardHistoryStore()
    private var pollTask: Task<Void, Never>?
    private var lastObservedChangeCount: Int
    private var ignoredSelfChangeCount: Int?
    private let cacheDirectory: URL
    private let historyFileURL: URL
    private let onHistoryChanged: @MainActor ([ClipboardEntry]) -> Void

    init(
        cacheDirectory: URL? = nil,
        historyFileURL: URL? = nil,
        onHistoryChanged: @escaping @MainActor ([ClipboardEntry]) -> Void
    ) {
        let fm = FileManager.default
        let resolvedCacheDir = cacheDirectory ?? fm.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("DeckBar/Clipboard", isDirectory: true)
        let resolvedSupportDir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("DeckBar", isDirectory: true)
        self.cacheDirectory = resolvedCacheDir
        self.historyFileURL = historyFileURL ?? resolvedSupportDir.appendingPathComponent("clipboard-history.json", isDirectory: false)
        self.onHistoryChanged = onHistoryChanged
        self.lastObservedChangeCount = NSPasteboard.general.changeCount

        loadPersistedHistory()
    }

    var entries: [ClipboardEntry] {
        store.entries
    }

    func setRecordingEnabled(_ enabled: Bool) {
        store.isRecordingPaused = !enabled
        if enabled {
            startPollingIfNeeded()
        } else {
            stopPolling()
        }
    }

    func stop() {
        stopPolling()
    }

    func togglePin(id: UUID) {
        let result = store.togglePin(id: id)
        guard result.didMutate else { return }
        onHistoryChanged(store.entries)
        persistHistory()
    }

    func delete(id: UUID) {
        let result = store.delete(id: id)
        guard result.didMutate else { return }
        deleteFiles(result.removedThumbnailPaths)
        onHistoryChanged(store.entries)
        persistHistory()
    }

    func clearUnpinned() {
        let result = store.clearUnpinned()
        guard result.didMutate else { return }
        deleteFiles(result.removedThumbnailPaths)
        onHistoryChanged(store.entries)
        persistHistory()
    }

    func copyEntryToPasteboard(_ entry: ClipboardEntry) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()

        switch entry.content {
        case .text(let text):
            pasteboard.setString(text, forType: .string)
        case .image(let thumbnailPath, _, _, _):
            if let image = NSImage(contentsOfFile: thumbnailPath) {
                pasteboard.writeObjects([image])
            } else if let data = try? Data(contentsOf: URL(fileURLWithPath: thumbnailPath)) {
                pasteboard.setData(data, forType: .png)
            }
        }

        let currentCount = pasteboard.changeCount
        ignoredSelfChangeCount = currentCount
        lastObservedChangeCount = currentCount
    }

    func performDirectPasteIfTrusted() -> Bool {
        guard MacAccessibilityPermission.isTrusted() else { return false }
        let virtualKeyV: CGKeyCode = 0x09
        guard let keyDown = CGEvent(keyboardEventSource: nil, virtualKey: virtualKeyV, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: nil, virtualKey: virtualKeyV, keyDown: false) else {
            return false
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
        return true
    }

    private func startPollingIfNeeded() {
        guard pollTask == nil else { return }
        lastObservedChangeCount = NSPasteboard.general.changeCount
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled, let self else { return }
                await self.pollPasteboardOnce()
            }
        }
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    private func pollPasteboardOnce() async {
        guard !store.isRecordingPaused else { return }
        let pasteboard = NSPasteboard.general
        let currentCount = pasteboard.changeCount
        guard currentCount != lastObservedChangeCount else { return }
        lastObservedChangeCount = currentCount

        if ignoredSelfChangeCount == currentCount {
            ignoredSelfChangeCount = nil
            return
        }

        let typeStrings = (pasteboard.types ?? []).map(\.rawValue)
        let frontApp = NSWorkspace.shared.frontmostApplication
        let sourceAppName = frontApp?.localizedName
        let sourceBundleID = frontApp?.bundleIdentifier

        guard !ClipboardPrivacyFilter.shouldIgnore(
            pasteboardTypes: typeStrings,
            sourceBundleID: sourceBundleID
        ) else {
            return
        }

        if let text = pasteboard.string(forType: .string), ClipboardPrivacyFilter.isMeaningfulText(text) {
            let input = ClipboardSnapshotInput(
                content: .text(text),
                pasteboardTypes: typeStrings,
                sourceAppName: sourceAppName,
                sourceBundleID: sourceBundleID,
                copiedAt: Date()
            )
            applyIngestion(input)
            return
        }

        guard let imageData = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff),
              !imageData.isEmpty,
              imageData.count <= Self.maxImageInputBytes else {
            return
        }

        let imageHash = ClipboardHash.fnv1aHex(imageData)
        if let existing = store.entries.first(where: { $0.contentHash == imageHash }) {
            let input = ClipboardSnapshotInput(
                content: existing.content,
                contentHash: imageHash,
                pasteboardTypes: typeStrings,
                sourceAppName: sourceAppName,
                sourceBundleID: sourceBundleID,
                copiedAt: Date()
            )
            applyIngestion(input)
            return
        }

        let cacheDir = cacheDirectory
        let generated = await Task.detached(priority: .utility) {
            Self.createImageThumbnail(from: imageData, in: cacheDir)
        }.value

        guard !store.isRecordingPaused, let generated else {
            if let generated {
                deleteFiles([generated.path])
            }
            return
        }

        let input = ClipboardSnapshotInput(
            content: .image(
                thumbnailPath: generated.path,
                width: generated.width,
                height: generated.height,
                byteSize: imageData.count
            ),
            contentHash: imageHash,
            pasteboardTypes: typeStrings,
            sourceAppName: sourceAppName,
            sourceBundleID: sourceBundleID,
            copiedAt: Date()
        )
        applyIngestion(input)
    }

    private func applyIngestion(_ input: ClipboardSnapshotInput) {
        let result = store.ingest(input)
        deleteFiles(result.removedThumbnailPaths)
        guard result.didMutate else { return }
        onHistoryChanged(store.entries)
        persistHistory()
        enforceDiskCacheLimit()
    }

    private func loadPersistedHistory() {
        let fileURL = historyFileURL
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([ClipboardEntry].self, from: data) else {
            onHistoryChanged(store.entries)
            return
        }
        let valid = decoded.filter { entry in
            if let path = entry.content.thumbnailPath {
                return FileManager.default.fileExists(atPath: path)
            }
            return true
        }
        store = ClipboardHistoryStore(entries: valid, isRecordingPaused: store.isRecordingPaused)
        onHistoryChanged(store.entries)
        pruneOrphanedCacheFiles()
    }

    private func persistHistory() {
        let entriesSnapshot = store.entries
        let fileURL = historyFileURL
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            let parent = fileURL.deletingLastPathComponent()
            try? fm.createDirectory(at: parent, withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(entriesSnapshot) {
                try? data.write(to: fileURL, options: .atomic)
            }
        }
    }

    private func deleteFiles(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            for path in paths {
                try? fm.removeItem(atPath: path)
            }
        }
    }

    private func pruneOrphanedCacheFiles() {
        let referenced = Set(store.entries.compactMap(\.content.thumbnailPath))
        let dir = cacheDirectory
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
            for fileURL in files where !referenced.contains(fileURL.path) {
                try? fm.removeItem(at: fileURL)
            }
        }
    }

    private func enforceDiskCacheLimit() {
        let dir = cacheDirectory
        let pinnedPaths = Set(store.entries.filter(\.isPinned).compactMap(\.content.thumbnailPath))
        let limit = Self.maxThumbnailCacheBytes
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            guard let files = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]
            ) else { return }

            var items: [(url: URL, size: Int, modifiedAt: Date)] = []
            var totalBytes = 0
            for file in files {
                let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                let size = values?.fileSize ?? 0
                let date = values?.contentModificationDate ?? .distantPast
                totalBytes += size
                if !pinnedPaths.contains(file.path) {
                    items.append((file, size, date))
                }
            }
            guard totalBytes > limit else { return }
            items.sort { $0.modifiedAt < $1.modifiedAt }
            for item in items {
                guard totalBytes > limit else { break }
                try? fm.removeItem(at: item.url)
                totalBytes -= item.size
            }
        }
    }

    private struct GeneratedThumbnail: Sendable {
        let path: String
        let width: Int
        let height: Int
    }

    private nonisolated static func createImageThumbnail(from data: Data, in directory: URL) -> GeneratedThumbnail? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [AnyHashable: Any]
        let pixelWidth = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let pixelHeight = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxThumbnailDimension
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }

        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let targetURL = directory.appendingPathComponent("\(UUID().uuidString).png", isDirectory: false)
        guard let destination = CGImageDestinationCreateWithURL(
            targetURL as CFURL,
            "public.png" as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            try? fm.removeItem(at: targetURL)
            return nil
        }

        return GeneratedThumbnail(
            path: targetURL.path,
            width: pixelWidth > 0 ? pixelWidth : cgImage.width,
            height: pixelHeight > 0 ? pixelHeight : cgImage.height
        )
    }
}
#endif
