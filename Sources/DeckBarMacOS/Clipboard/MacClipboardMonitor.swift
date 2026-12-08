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
    private let historyQueue = DispatchQueue(label: "DeckBar.ClipboardHistory", qos: .utility)
    private var historyRevision = 0
    private var captureGeneration = 0
    private var inFlightThumbnails: Set<String> = []
    private var pendingUnlinks: Set<String> = []
    private var cleanupRetry: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var drainingPoll: Task<Void, Never>?
    private var pollingSuspended = false
    private var sessionInactive = false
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
        let loadedCount = store.entries.count
        reconcileCache(pruneOrphans: true)
        if store.entries.count != loadedCount { persistHistory() }
        onHistoryChanged(store.entries)
    }

    var entries: [ClipboardEntry] {
        store.entries
    }

    func setRecordingEnabled(_ enabled: Bool) {
        if enabled && store.isRecordingPaused {
            lastObservedChangeCount = NSPasteboard.general.changeCount
        }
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

    func setPollingState(suspended: Bool, sessionInactive: Bool) {
        guard pollingSuspended != suspended || self.sessionInactive != sessionInactive else { return }
        pollingSuspended = suspended
        self.sessionInactive = sessionInactive
        stopPolling()
        startPollingIfNeeded()
    }

    func togglePin(id: UUID) {
        let result = store.togglePin(id: id)
        guard result.didMutate else { return }
        if result.affectedEntry?.content.thumbnailPath != nil { reconcileCache() }
        publishHistory()
    }

    func delete(id: UUID) {
        let result = store.delete(id: id)
        guard result.didMutate else { return }
        deleteFiles(result.removedThumbnailPaths)
        publishHistory()
    }

    func clearUnpinned() {
        captureGeneration &+= 1
        let result = store.clearUnpinned()
        guard result.didMutate else { return }
        deleteFiles(result.removedThumbnailPaths)
        publishHistory()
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
        guard pollTask == nil, !pollingSuspended, !store.isRecordingPaused else { return }
        let previous = drainingPoll
        pollTask = Task { @MainActor [weak self] in
            await previous?.value
            guard !Task.isCancelled else { return }
            self?.drainingPoll = nil
            var unchangedPolls = 0
            while !Task.isCancelled {
                guard !Task.isCancelled, let self else { return }
                let before = self.lastObservedChangeCount
                await self.pollPasteboardOnce()
                unchangedPolls = before == self.lastObservedChangeCount ? min(3, unchangedPolls + 1) : 0
                let multiplier = self.sessionInactive ? 1 << unchangedPolls : 1
                try? await ContinuousClock().sleep(
                    for: .milliseconds(600 * multiplier), tolerance: .milliseconds(120 * multiplier)
                )
            }
        }
    }

    private func stopPolling() {
        captureGeneration &+= 1
        guard let previous = pollTask else { return }
        previous.cancel()
        drainingPoll = previous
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
        if let existing = store.entry(withContentHash: imageHash) {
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

        let generation = captureGeneration
        let target = cacheDirectory.appendingPathComponent("\(UUID().uuidString).png")
        inFlightThumbnails.insert(target.path)
        let generated = await Task.detached(priority: .utility) {
            Self.createImageThumbnail(from: imageData, at: target)
        }.value
        inFlightThumbnails.remove(target.path)

        guard generation == captureGeneration, !Task.isCancelled, let generated else {
            deleteFiles([target.path])
            return
        }

        let input = ClipboardSnapshotInput(
            content: .image(
                thumbnailPath: target.path,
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
        if input.content.thumbnailPath != nil { reconcileCache() }
        publishHistory()
    }

    private func loadPersistedHistory() {
        let fileURL = historyFileURL
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([ClipboardEntry].self, from: data) else {
            return
        }
        let valid = decoded.filter { entry in
            if let path = entry.content.thumbnailPath {
                return FileManager.default.fileExists(atPath: path)
            }
            return true
        }
        store = ClipboardHistoryStore(entries: valid, isRecordingPaused: store.isRecordingPaused)
    }

    private func publishHistory() {
        onHistoryChanged(store.entries)
        persistHistory()
    }

    private func persistHistory() {
        historyRevision &+= 1
        let revision = historyRevision
        let entries = store.entries
        let file = historyFileURL
        historyQueue.async { [weak self] in
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(entries).write(to: file, options: .atomic)
            } catch {
                NSLog("DeckBar could not save clipboard history: %@", error.localizedDescription)
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(2))
                    guard let self, self.historyRevision == revision else { return }
                    self.persistHistory()
                }
            }
        }
    }

    private func deleteFiles(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        pendingUnlinks.formUnion(paths)
        flushPendingUnlinks()
    }

    private func flushPendingUnlinks() {
        let active = Set(store.entries.compactMap(\.content.thumbnailPath)).union(inFlightThumbnails)
        for path in pendingUnlinks {
            do {
                if !active.contains(path) { try FileManager.default.removeItem(atPath: path) }
                pendingUnlinks.remove(path)
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
                pendingUnlinks.remove(path)
            } catch {
                NSLog("DeckBar could not remove a clipboard thumbnail: %@", error.localizedDescription)
            }
        }
        guard !pendingUnlinks.isEmpty, cleanupRetry == nil else { return }
        cleanupRetry = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self else { return }
            self.cleanupRetry = nil
            self.flushPendingUnlinks()
        }
    }

    private func reconcileCache(pruneOrphans: Bool = false) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: cacheDirectory, includingPropertiesForKeys: Array(keys)
        ) else { return }
        let references = Dictionary(grouping: store.entries.compactMap { entry in
            entry.content.thumbnailPath.map { (path: $0, entry: entry) }
        }, by: \.path)

        var total = 0
        var candidates: [(path: String, size: Int, modified: Date)] = []
        for file in files where !inFlightThumbnails.contains(file.path) {
            let path = file.path
            let entries = references[path] ?? []
            let values = try? file.resourceValues(forKeys: keys)
            let size = values?.fileSize ?? 0
            total += size
            if pruneOrphans, entries.isEmpty {
                pendingUnlinks.insert(path)
            } else if !entries.contains(where: { $0.entry.isPinned }) {
                candidates.append((path, size, values?.contentModificationDate ?? .distantPast))
            }
        }

        if total > Self.maxThumbnailCacheBytes {
            for candidate in candidates.sorted(by: { $0.modified < $1.modified }) {
                guard total > Self.maxThumbnailCacheBytes else { break }
                for reference in references[candidate.path] ?? [] {
                    store.delete(id: reference.entry.id)
                }
                pendingUnlinks.insert(candidate.path)
                total -= candidate.size
            }
        }
        flushPendingUnlinks()
    }

    private struct GeneratedThumbnail: Sendable {
        let width: Int
        let height: Int
    }

    private nonisolated static func createImageThumbnail(from data: Data, at targetURL: URL) -> GeneratedThumbnail? {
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
        try? fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let destination = CGImageDestinationCreateWithURL(
            targetURL as CFURL,
            "public.png" as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }

        return GeneratedThumbnail(
            width: pixelWidth > 0 ? pixelWidth : cgImage.width,
            height: pixelHeight > 0 ? pixelHeight : cgImage.height
        )
    }
}
#endif
