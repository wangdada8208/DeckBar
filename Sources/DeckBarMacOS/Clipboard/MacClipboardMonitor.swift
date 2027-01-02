#if os(macOS)
import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import DeckBarCore
import Foundation
import ImageIO

@MainActor
final class MacClipboardMonitor {
    private nonisolated static let maxImageInputBytes = 25 * 1024 * 1024
    private nonisolated static let maxThumbnailCacheBytes = 20 * 1024 * 1024
    private nonisolated static let maxThumbnailDimension = 480
    private nonisolated static let restrictedDirectoryPermissions: Int16 = 0o700
    private nonisolated static let restrictedFilePermissions: Int16 = 0o600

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
        let resolvedCacheDir = (cacheDirectory ?? fm.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("DeckBar/Clipboard", isDirectory: true))
            .resolvingSymlinksInPath()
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

    var isPollingActive: Bool {
        pollTask != nil
    }

    func stop() {
        stopPolling()
        cleanupRetry?.cancel()
        cleanupRetry = nil
    }

    func pollNowIfNeeded() {
        guard !pollingSuspended,
              !store.isRecordingPaused,
              NSPasteboard.general.changeCount != lastObservedChangeCount else {
            return
        }
        Task { @MainActor [weak self] in
            await self?.pollPasteboardOnce()
        }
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
                    for: .milliseconds(600 * multiplier), tolerance: .milliseconds(180 * multiplier)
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
        let normalizedTargetPath = Self.normalizedPath(for: target)
        inFlightThumbnails.insert(normalizedTargetPath)
        let generated = await Task.detached(priority: .utility) {
            Self.createImageThumbnail(from: imageData, at: target)
        }.value
        inFlightThumbnails.remove(normalizedTargetPath)

        guard generation == captureGeneration, !Task.isCancelled, let generated else {
            deleteFiles([normalizedTargetPath])
            return
        }

        let input = ClipboardSnapshotInput(
            content: .image(
                thumbnailPath: normalizedTargetPath,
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
        let fm = FileManager.default
        let fileURL = historyFileURL
        let historyDirectory = fileURL.deletingLastPathComponent()
        if fm.fileExists(atPath: historyDirectory.path) {
            try? Self.enforceOwnerOnlyDirectoryPermissions(at: historyDirectory, fileManager: fm)
        }
        guard fm.fileExists(atPath: fileURL.path) else { return }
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
            store = ClipboardHistoryStore(isRecordingPaused: store.isRecordingPaused)
            return
        }
        try? Self.enforceOwnerOnlyFilePermissions(at: fileURL, fileManager: fm)
        do {
            let decoded = try ClipboardHistoryPersistence.decodeEntries(from: data)
            let valid = decoded.filter { entry in
                if let text = entry.content.textValue {
                    return text.utf8.count <= ClipboardHistoryStore.maxTextByteCount
                }
                if let path = entry.content.thumbnailPath {
                    return FileManager.default.fileExists(atPath: path)
                }
                return true
            }
            store = ClipboardHistoryStore(entries: valid, isRecordingPaused: store.isRecordingPaused)
        } catch {
            // Never let the next publish silently overwrite a corrupt file:
            // quarantine it as *.corrupt.<timestamp> and start empty.
            if let backupURL = ClipboardHistoryPersistence.moveCorruptHistoryAside(at: fileURL) {
                NSLog("DeckBar backed up unreadable clipboard history to %@", backupURL.path)
            } else {
                NSLog("DeckBar could not read clipboard history: %@", error.localizedDescription)
            }
            store = ClipboardHistoryStore(isRecordingPaused: store.isRecordingPaused)
        }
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
                let encoded = try JSONEncoder().encode(entries)
                try Self.writeRestrictedHistoryData(encoded, to: file)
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

    private nonisolated static func normalizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    private nonisolated static func normalizedPath(for url: URL) -> String {
        url.resolvingSymlinksInPath().path
    }

    private func deleteFiles(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        pendingUnlinks.formUnion(paths.map(Self.normalizedPath))
        flushPendingUnlinks()
    }

    private func flushPendingUnlinks() {
        let active = Set(store.entries.compactMap(\.content.thumbnailPath).map(Self.normalizedPath))
            .union(inFlightThumbnails.map(Self.normalizedPath))
        for path in pendingUnlinks {
            let normalized = Self.normalizedPath(path)
            do {
                if !active.contains(normalized) { try FileManager.default.removeItem(atPath: normalized) }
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
        let fm = FileManager.default
        Self.tightenExistingCacheDirectories(at: cacheDirectory, fileManager: fm)
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        guard let files = try? fm.contentsOfDirectory(
            at: cacheDirectory, includingPropertiesForKeys: Array(keys)
        ) else { return }
        let references = Dictionary(grouping: store.entries.compactMap { entry in
            entry.content.thumbnailPath.map { (path: Self.normalizedPath($0), entry: entry) }
        }, by: \.path)
        let inFlight = Set(inFlightThumbnails.map(Self.normalizedPath))

        var total = 0
        var candidates: [(path: String, size: Int, modified: Date)] = []
        for file in files {
            let path = Self.normalizedPath(for: file)
            guard !inFlight.contains(path) else { continue }
            let entries = references[path] ?? []
            let values = try? file.resourceValues(forKeys: keys)
            if values?.isRegularFile == true {
                try? Self.enforceOwnerOnlyFilePermissions(at: file, fileManager: fm)
            }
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

    struct GeneratedThumbnail: Sendable {
        let width: Int
        let height: Int
    }

    nonisolated static func enforceOwnerOnlyDirectoryPermissions(
        at directory: URL,
        fileManager: FileManager = .default
    ) throws {
        let restrictedMode = NSNumber(value: restrictedDirectoryPermissions)
        try fileManager.setAttributes([.posixPermissions: restrictedMode], ofItemAtPath: directory.path)
        let attrs = try fileManager.attributesOfItem(atPath: directory.path)
        guard let mode = (attrs[.posixPermissions] as? NSNumber)?.intValue,
              mode & 0o077 == 0 else {
            throw CocoaError(.fileWriteNoPermission)
        }
    }

    nonisolated static func enforceOwnerOnlyFilePermissions(
        at fileURL: URL,
        fileManager: FileManager = .default
    ) throws {
        let restrictedMode = NSNumber(value: restrictedFilePermissions)
        try fileManager.setAttributes([.posixPermissions: restrictedMode], ofItemAtPath: fileURL.path)
        let attrs = try fileManager.attributesOfItem(atPath: fileURL.path)
        guard let mode = (attrs[.posixPermissions] as? NSNumber)?.intValue,
              mode & 0o077 == 0 else {
            throw CocoaError(.fileWriteNoPermission)
        }
    }

    nonisolated static func ensureRestrictedDirectory(
        at directory: URL,
        fileManager: FileManager = .default
    ) throws {
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: NSNumber(value: restrictedDirectoryPermissions)]
        )
        try enforceOwnerOnlyDirectoryPermissions(at: directory, fileManager: fileManager)
    }

    nonisolated static func ensureRestrictedCacheDirectory(
        at cacheDirectory: URL,
        fileManager: FileManager = .default
    ) throws {
        let cacheParent = cacheDirectory.deletingLastPathComponent()
        if cacheParent.lastPathComponent == "DeckBar" {
            try ensureRestrictedDirectory(at: cacheParent, fileManager: fileManager)
        }
        try ensureRestrictedDirectory(at: cacheDirectory, fileManager: fileManager)
    }

    nonisolated static func tightenExistingCacheDirectories(
        at cacheDirectory: URL,
        fileManager: FileManager = .default
    ) {
        let cacheParent = cacheDirectory.deletingLastPathComponent()
        if cacheParent.lastPathComponent == "DeckBar",
           fileManager.fileExists(atPath: cacheParent.path) {
            try? enforceOwnerOnlyDirectoryPermissions(at: cacheParent, fileManager: fileManager)
        }
        if fileManager.fileExists(atPath: cacheDirectory.path) {
            try? enforceOwnerOnlyDirectoryPermissions(at: cacheDirectory, fileManager: fileManager)
        }
    }

    nonisolated static func writeRestrictedHistoryData(
        _ data: Data,
        to fileURL: URL,
        fileManager: FileManager = .default
    ) throws {
        let directory = fileURL.deletingLastPathComponent()
        try ensureRestrictedDirectory(at: directory, fileManager: fileManager)

        let tempURL = directory.appendingPathComponent(
            ".\(fileURL.lastPathComponent).tmp.\(UUID().uuidString)",
            isDirectory: false
        )
        var movedToDestination = false
        defer {
            if !movedToDestination {
                try? fileManager.removeItem(at: tempURL)
            }
        }

        guard fileManager.createFile(
            atPath: tempURL.path,
            contents: data,
            attributes: [.posixPermissions: NSNumber(value: restrictedFilePermissions)]
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try enforceOwnerOnlyFilePermissions(at: tempURL, fileManager: fileManager)

        if Darwin.rename(tempURL.path, fileURL.path) != 0 {
            let code = POSIXErrorCode(rawValue: errno) ?? .EIO
            throw POSIXError(code)
        }
        movedToDestination = true
        try enforceOwnerOnlyFilePermissions(at: fileURL, fileManager: fileManager)
    }

    nonisolated static func createImageThumbnail(from data: Data, at targetURL: URL) -> GeneratedThumbnail? {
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
        let cacheDir = targetURL.deletingLastPathComponent()
        guard (try? ensureRestrictedCacheDirectory(at: cacheDir, fileManager: fm)) != nil else {
            return nil
        }

        let tempURL = cacheDir.appendingPathComponent(
            ".\(targetURL.lastPathComponent).tmp.\(UUID().uuidString)",
            isDirectory: false
        )
        var movedToDestination = false
        defer {
            if !movedToDestination {
                try? fm.removeItem(at: tempURL)
            }
        }

        guard fm.createFile(
            atPath: tempURL.path,
            contents: nil,
            attributes: [.posixPermissions: NSNumber(value: restrictedFilePermissions)]
        ) else {
            return nil
        }
        guard let destination = CGImageDestinationCreateWithURL(
            tempURL as CFURL,
            "public.png" as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        guard (try? enforceOwnerOnlyFilePermissions(at: tempURL, fileManager: fm)) != nil else {
            return nil
        }
        guard Darwin.rename(tempURL.path, targetURL.path) == 0 else {
            return nil
        }
        movedToDestination = true
        guard (try? enforceOwnerOnlyFilePermissions(at: targetURL, fileManager: fm)) != nil else {
            try? fm.removeItem(at: targetURL)
            return nil
        }

        return GeneratedThumbnail(
            width: pixelWidth > 0 ? pixelWidth : cgImage.width,
            height: pixelHeight > 0 ? pixelHeight : cgImage.height
        )
    }
}
#endif
