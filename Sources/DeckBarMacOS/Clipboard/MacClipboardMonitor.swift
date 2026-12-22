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
    private var copyGeneration = 0
    private var isHydrated = false
    private var pendingPersist = false
    private var pendingClearUnpinned = false
    private var inFlightThumbnails: Set<String> = []
    private var pendingUnlinks: Set<String> = []
    private var loadTask: Task<Void, Never>?
    private var reconcileTask: Task<Void, Never>?
    private var pendingReconcile = false
    private var pendingReconcilePruneOrphans = false
    private var unlinkTask: Task<Void, Never>?
    private var needsAnotherUnlinkPass = false
    private var cleanupRetry: Task<Void, Never>?
    private var copyTasks: [Int: Task<Data?, Never>] = [:]
    private var pollTask: Task<Void, Never>?
    private var drainingPoll: Task<Void, Never>?
    private var pollingSuspended = false
    private var sessionInactive = false
    private var lastObservedChangeCount: Int
    private var ignoredSelfChangeCount: Int?
    private let pasteboard: NSPasteboard
    private let cacheDirectory: URL
    private let historyFileURL: URL
    private let maxThumbnailCacheBytes: Int
    private let cleanupRetryDelay: Duration
    private let fileRemover: @Sendable (String) throws -> Void
    private let imageDataReader: @Sendable (URL) throws -> Data
    private let onHistoryChanged: @MainActor ([ClipboardEntry]) -> Void

    init(
        cacheDirectory: URL? = nil,
        historyFileURL: URL? = nil,
        pasteboard: NSPasteboard? = nil,
        maxThumbnailCacheBytes: Int? = nil,
        cleanupRetryDelay: Duration = .seconds(2),
        fileRemover: (@Sendable (String) throws -> Void)? = nil,
        imageDataReader: (@Sendable (URL) throws -> Data)? = nil,
        onHistoryChanged: @escaping @MainActor ([ClipboardEntry]) -> Void
    ) {
        let fm = FileManager.default
        let resolvedCacheDir = cacheDirectory ?? fm.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("DeckBar/Clipboard", isDirectory: true)
        let resolvedSupportDir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("DeckBar", isDirectory: true)
        let resolvedPasteboard = pasteboard ?? .general
        self.pasteboard = resolvedPasteboard
        self.cacheDirectory = resolvedCacheDir
        self.historyFileURL = historyFileURL ?? resolvedSupportDir.appendingPathComponent("clipboard-history.json", isDirectory: false)
        self.maxThumbnailCacheBytes = maxThumbnailCacheBytes ?? Self.maxThumbnailCacheBytes
        self.cleanupRetryDelay = cleanupRetryDelay
        self.fileRemover = fileRemover ?? { try FileManager.default.removeItem(atPath: $0) }
        self.imageDataReader = imageDataReader ?? { try Data(contentsOf: $0) }
        self.onHistoryChanged = onHistoryChanged
        self.lastObservedChangeCount = resolvedPasteboard.changeCount

        startInitialHydration()
    }

    func setRecordingEnabled(_ enabled: Bool) {
        if enabled && store.isRecordingPaused {
            lastObservedChangeCount = pasteboard.changeCount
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
        loadTask?.cancel()
        loadTask = nil
        reconcileTask?.cancel()
        reconcileTask = nil
        pendingReconcile = false
        pendingReconcilePruneOrphans = false
        unlinkTask?.cancel()
        unlinkTask = nil
        needsAnotherUnlinkPass = false
        cleanupRetry?.cancel()
        cleanupRetry = nil
        copyGeneration &+= 1
        for task in copyTasks.values {
            task.cancel()
        }
        copyTasks.removeAll()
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
        guard isHydrated else {
            pendingClearUnpinned = true
            return
        }
        let result = store.clearUnpinned()
        guard result.didMutate else { return }
        deleteFiles(result.removedThumbnailPaths)
        publishHistory()
    }

    @discardableResult
    func copyEntryToPasteboard(_ entry: ClipboardEntry) async -> Bool {
        copyGeneration &+= 1
        let generation = copyGeneration

        switch entry.content {
        case .text(let text):
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            let currentCount = pasteboard.changeCount
            ignoredSelfChangeCount = currentCount
            lastObservedChangeCount = currentCount
            return true

        case .image(let thumbnailPath, _, _, _):
            let reader = imageDataReader
            let readTask = Task.detached(priority: .userInitiated) {
                try? reader(URL(fileURLWithPath: thumbnailPath))
            }
            copyTasks[generation] = readTask
            defer { copyTasks.removeValue(forKey: generation) }

            let data = await withTaskCancellationHandler {
                await readTask.value
            } onCancel: {
                readTask.cancel()
            }

            guard !Task.isCancelled, generation == copyGeneration, let data else {
                return false
            }

            pasteboard.clearContents()
            if let image = NSImage(data: data) {
                pasteboard.writeObjects([image])
            } else {
                pasteboard.setData(data, forType: .png)
            }

            let currentCount = pasteboard.changeCount
            ignoredSelfChangeCount = currentCount
            lastObservedChangeCount = currentCount
            return true
        }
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
        let pendingLoad = loadTask
        pollTask = Task { @MainActor [weak self] in
            await previous?.value
            await pendingLoad?.value
            guard !Task.isCancelled, let self, !self.store.isRecordingPaused, !self.pollingSuspended else { return }
            self.drainingPoll = nil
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

        // Read as Data first so an oversized text payload is rejected
        // before a full String is built on the main actor, and re-verify
        // changeCount so a concurrent rewrite cannot slip a different
        // (possibly concealed) payload past the privacy check above.
        if let textData = pasteboard.data(forType: NSPasteboard.PasteboardType("public.utf8-plain-text")) ?? pasteboard.data(forType: .string) {
            guard pasteboard.changeCount == currentCount else { return }
            if textData.count <= ClipboardHistoryStore.maxTextByteCount,
               let text = String(data: textData, encoding: .utf8),
               ClipboardPrivacyFilter.isMeaningfulText(text) {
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
        }

        // Prefer the representation the pasteboard already carries:
        // asking for PNG when only TIFF exists makes AppKit synthesize a
        // PNG synchronously on this (main) actor.
        let availableTypes = pasteboard.types ?? []
        let imageData: Data?
        if availableTypes.contains(.png) {
            imageData = pasteboard.data(forType: .png)
        } else if availableTypes.contains(.tiff) {
            imageData = pasteboard.data(forType: .tiff)
        } else {
            imageData = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff)
        }
        guard let imageData,
              !imageData.isEmpty,
              imageData.count <= Self.maxImageInputBytes,
              pasteboard.changeCount == currentCount else {
            return
        }

        // Full-payload FNV runs off the main actor; up to 25 MB of
        // byte-at-a-time hashing must not freeze the UI.
        let imageHash = await Task.detached(priority: .utility) {
            ClipboardHash.fnv1aHex(imageData)
        }.value
        guard pasteboard.changeCount == currentCount else { return }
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

    private func startInitialHydration() {
        let fileURL = historyFileURL
        loadTask = Task { @MainActor [weak self] in
            let loaded = await Task.detached(priority: .utility) {
                Self.loadPersistedEntries(from: fileURL)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.applyHydratedHistory(loaded)
        }
    }

    private func applyHydratedHistory(_ entries: [ClipboardEntry]) {
        isHydrated = true
        loadTask = nil
        store = ClipboardHistoryStore(entries: entries, isRecordingPaused: store.isRecordingPaused)
        if pendingClearUnpinned {
            pendingClearUnpinned = false
            let result = store.clearUnpinned()
            if result.didMutate {
                deleteFiles(result.removedThumbnailPaths)
                pendingPersist = true
            }
        }
        onHistoryChanged(store.entries)
        if pendingPersist {
            pendingPersist = false
            persistHistory()
        }
        reconcileCache(pruneOrphans: true)
    }

    private nonisolated static func loadPersistedEntries(from fileURL: URL) -> [ClipboardEntry] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        // P2-4: a read failure (permissions/IO) must not silently keep an
        // empty store that the next publish then overwrites onto the
        // unreadable file. Quarantine it exactly like corrupt content.
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            if let backupURL = ClipboardHistoryPersistence.moveCorruptHistoryAside(at: fileURL) {
                NSLog("DeckBar backed up unreadable clipboard history to %@", backupURL.path)
            } else {
                NSLog("DeckBar could not read clipboard history: %@", error.localizedDescription)
            }
            return []
        }
        do {
            let decoded = try ClipboardHistoryPersistence.decodeEntries(from: data)
            return decoded.filter { entry in
                if let text = entry.content.textValue {
                    return text.utf8.count <= ClipboardHistoryStore.maxTextByteCount
                }
                if let path = entry.content.thumbnailPath {
                    return FileManager.default.fileExists(atPath: path)
                }
                return true
            }
        } catch {
            // Never let the next publish silently overwrite a corrupt file:
            // quarantine it as *.corrupt.<timestamp> and start empty.
            if let backupURL = ClipboardHistoryPersistence.moveCorruptHistoryAside(at: fileURL) {
                NSLog("DeckBar backed up unreadable clipboard history to %@", backupURL.path)
            } else {
                NSLog("DeckBar could not read clipboard history: %@", error.localizedDescription)
            }
            return []
        }
    }

    private func publishHistory() {
        onHistoryChanged(store.entries)
        persistHistory()
    }

    private func persistHistory() {
        guard isHydrated else {
            pendingPersist = true
            return
        }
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

    private struct UnlinkResult: Sendable {
        let removed: [String]
        let failed: [String]
    }

    private nonisolated static func removeFiles(
        at paths: [String],
        remover: @Sendable (String) throws -> Void
    ) -> UnlinkResult {
        var removed: [String] = []
        var failed: [String] = []
        for path in paths {
            do {
                try remover(path)
                removed.append(path)
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
                removed.append(path)
            } catch {
                NSLog("DeckBar could not remove a clipboard thumbnail: %@", error.localizedDescription)
                failed.append(path)
            }
        }
        return UnlinkResult(removed: removed, failed: failed)
    }

    private func flushPendingUnlinks() {
        if unlinkTask != nil {
            needsAnotherUnlinkPass = true
            return
        }
        let active = Set(store.entries.compactMap(\.content.thumbnailPath)).union(inFlightThumbnails)
        pendingUnlinks.subtract(active)
        let batch = Array(pendingUnlinks)
        guard !batch.isEmpty else { return }

        cleanupRetry?.cancel()
        cleanupRetry = nil

        let remover = fileRemover
        unlinkTask = Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .utility) {
                Self.removeFiles(at: batch, remover: remover)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.unlinkTask = nil
            self.pendingUnlinks.subtract(result.removed)

            let failedSet = Set(result.failed)
            if self.needsAnotherUnlinkPass {
                self.needsAnotherUnlinkPass = false
                if !self.pendingUnlinks.subtracting(failedSet).isEmpty {
                    self.flushPendingUnlinks()
                    return
                }
            }

            guard !self.pendingUnlinks.isEmpty, self.cleanupRetry == nil else { return }
            let retryDelay = self.cleanupRetryDelay
            self.cleanupRetry = Task { @MainActor [weak self] in
                try? await Task.sleep(for: retryDelay)
                guard !Task.isCancelled, let self else { return }
                self.cleanupRetry = nil
                self.flushPendingUnlinks()
            }
        }
    }

    private struct CacheFileMetadata: Sendable {
        let path: String
        let size: Int
        let modified: Date
    }

    private nonisolated static func scanCacheDirectory(at cacheDirectory: URL) -> [CacheFileMetadata] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: Array(keys)
        ) else {
            return []
        }
        return files.map { file in
            let values = try? file.resourceValues(forKeys: keys)
            return CacheFileMetadata(
                path: file.path,
                size: values?.fileSize ?? 0,
                modified: values?.contentModificationDate ?? .distantPast
            )
        }
    }

    private func reconcileCache(pruneOrphans: Bool = false) {
        if reconcileTask != nil {
            pendingReconcile = true
            pendingReconcilePruneOrphans = pendingReconcilePruneOrphans || pruneOrphans
            return
        }
        let directory = cacheDirectory
        reconcileTask = Task { @MainActor [weak self] in
            var shouldPruneOrphans = pruneOrphans
            while !Task.isCancelled {
                let scannedFiles = await Task.detached(priority: .utility) {
                    Self.scanCacheDirectory(at: directory)
                }.value
                guard !Task.isCancelled, let self else { return }
                self.commitCacheReconciliation(files: scannedFiles, pruneOrphans: shouldPruneOrphans)
                if self.pendingReconcile {
                    shouldPruneOrphans = self.pendingReconcilePruneOrphans
                    self.pendingReconcile = false
                    self.pendingReconcilePruneOrphans = false
                } else {
                    self.reconcileTask = nil
                    return
                }
            }
            self?.reconcileTask = nil
        }
    }

    private func commitCacheReconciliation(files: [CacheFileMetadata], pruneOrphans: Bool) {
        let references = Dictionary(grouping: store.entries.compactMap { entry in
            entry.content.thumbnailPath.map { (path: $0, entry: entry) }
        }, by: \.path)

        var total = 0
        var candidates: [CacheFileMetadata] = []
        for file in files where !inFlightThumbnails.contains(file.path) {
            let entries = references[file.path] ?? []
            total += file.size
            if pruneOrphans, entries.isEmpty {
                pendingUnlinks.insert(file.path)
            } else if !entries.contains(where: { $0.entry.isPinned }) {
                candidates.append(file)
            }
        }

        var didEvictEntries = false
        if total > maxThumbnailCacheBytes {
            for candidate in candidates.sorted(by: { $0.modified < $1.modified }) {
                guard total > maxThumbnailCacheBytes else { break }
                guard !inFlightThumbnails.contains(candidate.path) else { continue }
                for reference in references[candidate.path] ?? [] {
                    if store.delete(id: reference.entry.id).didMutate {
                        didEvictEntries = true
                    }
                }
                pendingUnlinks.insert(candidate.path)
                total -= candidate.size
            }
        }

        if didEvictEntries {
            publishHistory()
        }
        flushPendingUnlinks()
    }

    // MARK: - Test Support

    var currentEntries: [ClipboardEntry] { store.entries }
    var isRecordingPaused: Bool { store.isRecordingPaused }
    var hasPendingUnlinks: Bool { !pendingUnlinks.isEmpty }

    func waitForInitialLoad() async {
        await loadTask?.value
    }

    func waitForPendingMaintenance() async {
        while reconcileTask != nil || unlinkTask != nil {
            if let task = reconcileTask {
                await task.value
            }
            if let task = unlinkTask {
                await task.value
            }
        }
    }

    func waitForPendingPersist() async {
        await withCheckedContinuation { continuation in
            historyQueue.async {
                continuation.resume()
            }
        }
    }

    func triggerReconcileForTesting(pruneOrphans: Bool = false) {
        reconcileCache(pruneOrphans: pruneOrphans)
    }

    func setInFlightThumbnailForTesting(_ path: String, active: Bool) {
        if active {
            inFlightThumbnails.insert(path)
        } else {
            inFlightThumbnails.remove(path)
        }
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
