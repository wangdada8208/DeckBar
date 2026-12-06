import Foundation

public struct ClipboardHistoryStore: Equatable, Sendable {
    public static let defaultMaxEntries = 50

    public private(set) var entries: [ClipboardEntry]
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
        }

        let resolvedHash = input.contentHash.flatMap { $0.isEmpty ? nil : $0 }
            ?? ClipboardEntry.defaultHash(for: input.content)

        var removedPaths: [String] = []
        let targetEntry: ClipboardEntry

        if let existingIndex = entries.firstIndex(where: { $0.contentHash == resolvedHash }) {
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
        entries.removeAll { !$0.isPinned }
        return ClipboardMutationResult(didMutate: true, removedThumbnailPaths: removedPaths)
    }

    public func filtered(query: String) -> [ClipboardEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return entries }

        return entries.filter { entry in
            if let rawText = entry.content.textValue, rawText.localizedCaseInsensitiveContains(trimmed) {
                return true
            }
            if entry.previewText.localizedCaseInsensitiveContains(trimmed) {
                return true
            }
            if let appName = entry.sourceAppName, appName.localizedCaseInsensitiveContains(trimmed) {
                return true
            }
            return false
        }
    }

    private mutating func insert(_ entry: ClipboardEntry) {
        var low = 0
        var high = entries.count
        while low < high {
            let middle = low + (high - low) / 2
            if Self.precedes(entry, entries[middle]) {
                high = middle
            } else {
                low = middle + 1
            }
        }
        entries.insert(entry, at: low)
    }

    private static func precedes(_ lhs: ClipboardEntry, _ rhs: ClipboardEntry) -> Bool {
        if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
        if lhs.copiedAt != rhs.copiedAt { return lhs.copiedAt > rhs.copiedAt }
        return lhs.id.uuidString < rhs.id.uuidString
    }
}
