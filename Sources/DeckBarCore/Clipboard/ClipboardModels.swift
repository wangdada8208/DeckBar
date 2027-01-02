import Foundation

public enum ClipboardEntryContent: Equatable, Sendable, Codable {
    case text(String)
    case image(thumbnailPath: String, width: Int, height: Int, byteSize: Int)

    public var textValue: String? {
        if case .text(let value) = self { return value }
        return nil
    }

    public var thumbnailPath: String? {
        if case .image(let path, _, _, _) = self { return path }
        return nil
    }
}

public struct ClipboardEntry: Identifiable, Equatable, Sendable, Codable {
    public let id: UUID
    public var content: ClipboardEntryContent
    public var contentHash: String
    public var copiedAt: Date
    public var sourceAppName: String?
    public var sourceBundleID: String?
    public var isPinned: Bool
    public var previewText: String

    public init(
        id: UUID = UUID(),
        content: ClipboardEntryContent,
        contentHash: String? = nil,
        copiedAt: Date,
        sourceAppName: String? = nil,
        sourceBundleID: String? = nil,
        isPinned: Bool = false,
        previewText: String? = nil
    ) {
        self.id = id
        self.content = content
        self.contentHash = contentHash ?? Self.defaultHash(for: content)
        self.copiedAt = copiedAt
        self.sourceAppName = sourceAppName
        self.sourceBundleID = sourceBundleID
        self.isPinned = isPinned
        self.previewText = previewText ?? Self.makePreviewText(for: content)
    }

    public static func defaultHash(for content: ClipboardEntryContent) -> String {
        switch content {
        case .text(let text):
            return ClipboardHash.fnv1aHex(text, prefix: "text:")
        case .image(let thumbnailPath, let width, let height, let byteSize):
            return ClipboardHash.fnv1aHex("image:\(width)x\(height):\(byteSize):\(thumbnailPath)")
        }
    }

    public static func makePreviewText(for content: ClipboardEntryContent) -> String {
        switch content {
        case .text(let text):
            var result = ""
            result.reserveCapacity(160)
            var count = 0
            var pendingSpace = false
            for character in text {
                if character.isWhitespace || character.isNewline {
                    if count > 0 {
                        pendingSpace = true
                    }
                    continue
                }
                if pendingSpace {
                    if count == 160 {
                        return String(result.prefix(159)) + "…"
                    }
                    result.append(" ")
                    count += 1
                    pendingSpace = false
                }
                if count == 160 {
                    return String(result.prefix(159)) + "…"
                }
                result.append(character)
                count += 1
            }
            return result
        case .image(_, let width, let height, let byteSize):
            let sizeText = ExternalVolumePolicy.formatCapacity(UInt64(max(0, byteSize)))
            if width > 0, height > 0 {
                return "图片 \(width)×\(height)（\(sizeText)）"
            }
            return "图片（\(sizeText)）"
        }
    }
}

public struct ClipboardSnapshotInput: Equatable, Sendable {
    public let content: ClipboardEntryContent
    public let contentHash: String?
    public let pasteboardTypes: [String]
    public let sourceAppName: String?
    public let sourceBundleID: String?
    public let copiedAt: Date

    public init(
        content: ClipboardEntryContent,
        contentHash: String? = nil,
        pasteboardTypes: [String] = [],
        sourceAppName: String? = nil,
        sourceBundleID: String? = nil,
        copiedAt: Date
    ) {
        self.content = content
        self.contentHash = contentHash
        self.pasteboardTypes = pasteboardTypes
        self.sourceAppName = sourceAppName
        self.sourceBundleID = sourceBundleID
        self.copiedAt = copiedAt
    }
}

public struct ClipboardMutationResult: Equatable, Sendable {
    public let didMutate: Bool
    public private(set) var affectedEntry: ClipboardEntry? = nil
    public private(set) var removedThumbnailPaths: [String] = []

    public static let unchanged = ClipboardMutationResult(didMutate: false)
}

public struct ClipboardSettings: Equatable, Sendable, Codable {
    public var isRecordingEnabled: Bool
    public var hotKeyEnabled: Bool
    public var pasteOnSelectEnabled: Bool

    public init(
        isRecordingEnabled: Bool = true,
        hotKeyEnabled: Bool = true,
        pasteOnSelectEnabled: Bool = false
    ) {
        self.isRecordingEnabled = isRecordingEnabled
        self.hotKeyEnabled = hotKeyEnabled
        self.pasteOnSelectEnabled = pasteOnSelectEnabled
    }
}

public enum ClipboardHash {
    public static func fnv1aHex(_ string: String) -> String {
        hex(hash(string.utf8))
    }

    public static func fnv1aHex(_ data: Data) -> String {
        data.withUnsafeBytes { hex(hash($0)) }
    }

    static func fnv1aHex(_ string: String, prefix: String) -> String {
        hex(hash(string.utf8, seed: hash(prefix.utf8)))
    }

    private static func hash(_ bytes: some Sequence<UInt8>, seed: UInt64 = 0xcbf2_9ce4_8422_2325) -> UInt64 {
        var value = seed
        for byte in bytes {
            value = (value ^ UInt64(byte)) &* 0x0100_0000_01b3
        }
        return value
    }

    private static func hex(_ value: UInt64) -> String {
        let digits = String(value, radix: 16)
        return String(repeating: "0", count: 16 - digits.utf8.count) + digits
    }
}
