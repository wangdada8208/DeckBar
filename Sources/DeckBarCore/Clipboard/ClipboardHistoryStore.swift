import Foundation

public struct ClipboardHistoryStore: Equatable, Sendable {
    public static let defaultMaxEntries = 50
    /// Upper bound for a single text entry's UTF-8 payload. Without it a
    /// multi-hundred-MB copy would be held in memory, JSON-encoded on
    /// every publish, and laid out by the UI.
    public static let maxTextByteCount = 256 * 1024

    public private(set) var entries: [ClipboardEntry]
    // Older persisted histories can contain repeated hashes. Preserve those
    // entries and the original first-match behavior when opening such a file.
    private var uniqueEntriesByHash: [String: ClipboardEntry]?
    public let maxEntries: Int
    public var isRecordingPaused: Bool

    public init(
        entries: [ClipboardEntry] = [],
        maxEntries: Int = ClipboardHistoryStore.defaultMaxEntries,
        isRecordingPaused: Bool = false
    ) {
        self.maxEntries = max(1, maxEntries)
        self.isRecordingPaused = isRecordingPaused
        self.entries = entries.sorted(by: Self.precedes)
        let index = Dictionary(self.entries.map { ($0.contentHash, $0) }, uniquingKeysWith: { first, _ in first })
        uniqueEntriesByHash = index.count == entries.count ? index : nil
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.entries == rhs.entries && lhs.maxEntries == rhs.maxEntries && lhs.isRecordingPaused == rhs.isRecordingPaused
    }

    public func entry(withContentHash hash: String) -> ClipboardEntry? {
        if let uniqueEntriesByHash { return uniqueEntriesByHash[hash] }
        return entries.first { $0.contentHash == hash }
    }

    @discardableResult
    public mutating func ingest(_ input: ClipboardSnapshotInput) -> ClipboardMutationResult {
        var rejectedThumbnail: [String] = []
        if let incomingThumb = input.content.thumbnailPath {
            rejectedThumbnail = [incomingThumb]
        }

        guard !isRecordingPaused else {
            return ClipboardMutationResult(didMutate: false, removedThumbnailPaths: rejectedThumbnail)
        }
        guard !ClipboardPrivacyFilter.shouldIgnore(
            pasteboardTypes: input.pasteboardTypes,
            sourceBundleID: input.sourceBundleID
        ) else {
            return ClipboardMutationResult(didMutate: false, removedThumbnailPaths: rejectedThumbnail)
        }

        if case .text(let rawText) = input.content {
            guard ClipboardPrivacyFilter.isMeaningfulText(rawText) else {
                return .unchanged
            }
            guard rawText.utf8.count <= Self.maxTextByteCount else {
                return .unchanged
            }
        }

        let resolvedHash = input.contentHash.flatMap { $0.isEmpty ? nil : $0 }
            ?? ClipboardEntry.defaultHash(for: input.content)

        var removedPaths: [String] = []
        let targetEntry: ClipboardEntry

        if let existingIndex = index(forContentHash: resolvedHash) {
            var existing = entries.remove(at: existingIndex)
            if let incomingThumb = input.content.thumbnailPath,
               let existingThumb = existing.content.thumbnailPath,
               incomingThumb != existingThumb {
                removedPaths.append(incomingThumb)
            }
            existing.copiedAt = input.copiedAt
            if let sourceAppName = input.sourceAppName, !sourceAppName.isEmpty {
                existing.sourceAppName = sourceAppName
            }
            if let sourceBundleID = input.sourceBundleID, !sourceBundleID.isEmpty {
                existing.sourceBundleID = sourceBundleID
            }
            targetEntry = existing
        } else {
            targetEntry = ClipboardEntry(
                content: input.content,
                contentHash: resolvedHash,
                copiedAt: input.copiedAt,
                sourceAppName: input.sourceAppName,
                sourceBundleID: input.sourceBundleID,
                isPinned: false
            )
        }

        insert(targetEntry)

        while entries.count > maxEntries {
            guard let evictionIndex = entries.lastIndex(where: { !$0.isPinned }) else {
                break
            }
            let evicted = entries.remove(at: evictionIndex)
            uniqueEntriesByHash?.removeValue(forKey: evicted.contentHash)
            if let thumb = evicted.content.thumbnailPath {
                removedPaths.append(thumb)
            }
        }

        return ClipboardMutationResult(
            didMutate: true,
            affectedEntry: targetEntry,
            removedThumbnailPaths: removedPaths
        )
    }

    @discardableResult
    public mutating func togglePin(id: UUID) -> ClipboardMutationResult {
        guard let index = entries.firstIndex(where: { $0.id == id }) else {
            return .unchanged
        }
        var updated = entries.remove(at: index)
        updated.isPinned.toggle()
        insert(updated)
        return ClipboardMutationResult(didMutate: true, affectedEntry: updated)
    }

    @discardableResult
    public mutating func delete(id: UUID) -> ClipboardMutationResult {
        guard let index = entries.firstIndex(where: { $0.id == id }) else {
            return .unchanged
        }
        let removed = entries.remove(at: index)
        uniqueEntriesByHash?.removeValue(forKey: removed.contentHash)
        let paths = removed.content.thumbnailPath.map { [$0] } ?? []
        return ClipboardMutationResult(didMutate: true, affectedEntry: removed, removedThumbnailPaths: paths)
    }

    @discardableResult
    public mutating func clearUnpinned() -> ClipboardMutationResult {
        let unpinned = entries.filter { !$0.isPinned }
        guard !unpinned.isEmpty else {
            return .unchanged
        }
        let removedPaths = unpinned.compactMap(\.content.thumbnailPath)
        for entry in unpinned {
            uniqueEntriesByHash?.removeValue(forKey: entry.contentHash)
        }
        entries.removeAll { !$0.isPinned }
        return ClipboardMutationResult(didMutate: true, removedThumbnailPaths: removedPaths)
    }

    public func filtered(query: String) -> [ClipboardEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return entries }

        return entries.filter { entry in
            let text = entry.content.textValue
            if text?.localizedCaseInsensitiveContains(trimmed) == true { return true }
            if text?.utf8.elementsEqual(entry.previewText.utf8) != true,
               entry.previewText.localizedCaseInsensitiveContains(trimmed) {
                return true
            }
            if let appName = entry.sourceAppName, appName.localizedCaseInsensitiveContains(trimmed) {
                return true
            }
            return false
        }
    }

    private mutating func insert(_ entry: ClipboardEntry) {
        entries.insert(entry, at: insertionIndex(for: entry))
        uniqueEntriesByHash?[entry.contentHash] = entry
    }

    private func index(forContentHash hash: String) -> Int? {
        guard let uniqueEntriesByHash else { return entries.firstIndex { $0.contentHash == hash } }
        guard let entry = uniqueEntriesByHash[hash] else { return nil }
        let position = insertionIndex(for: entry)
        if position < entries.count, entries[position].contentHash == hash { return position }
        return entries.firstIndex { $0.contentHash == hash }
    }

    private func insertionIndex(for entry: ClipboardEntry) -> Int {
        var low = 0
        var high = entries.count
        while low < high {
            let middle = low + (high - low) / 2
            if Self.precedes(entries[middle], entry) {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return low
    }

    private static func precedes(_ lhs: ClipboardEntry, _ rhs: ClipboardEntry) -> Bool {
        if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
        if lhs.copiedAt != rhs.copiedAt { return lhs.copiedAt > rhs.copiedAt }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}

/// Pure helpers for loading persisted history. A corrupt file must never be
/// silently overwritten by the next publish: callers quarantine it first so
/// the bytes survive for manual recovery.
public enum ClipboardHistoryPersistence {
    public static func decodeEntries(from data: Data) throws -> [ClipboardEntry] {
        try JSONDecoder().decode([ClipboardEntry].self, from: data)
    }

    private final class LockedQuarantineFormatter: @unchecked Sendable {
        private let lock = NSLock()
        private let formatter: DateFormatter = {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            return formatter
        }()

        func string(from date: Date) -> String {
            lock.lock()
            defer { lock.unlock() }
            return formatter.string(from: date)
        }
    }

    private static let quarantineFormatter = LockedQuarantineFormatter()

    public static func quarantinedURL(for fileURL: URL, now: Date = Date()) -> URL {
        URL(fileURLWithPath: fileURL.path + ".corrupt." + quarantineFormatter.string(from: now))
    }

    @discardableResult
    public static func moveCorruptHistoryAside(at fileURL: URL, now: Date = Date()) -> URL? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let basePath = quarantinedURL(for: fileURL, now: now).path
        var candidate = URL(fileURLWithPath: basePath)
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = URL(fileURLWithPath: basePath + "-\(suffix)")
            suffix += 1
        }
        do {
            try FileManager.default.moveItem(at: fileURL, to: candidate)
            try? FileManager.default.setAttributes(
                [.posixPermissions: NSNumber(value: Int16(0o600))],
                ofItemAtPath: candidate.path
            )
            return candidate
        } catch {
            return nil
        }
    }
}
