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
            let collapsed = text
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            if collapsed.count <= 160 {
                return collapsed
            }
            return String(collapsed.prefix(159)) + "…"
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

public struct ClipboardHotKey: Equatable, Hashable, Sendable, Codable {
    /// Carbon-compatible modifier bit flags (matching `<HIToolbox/Events.h>`).
    public static let commandModifier: UInt32 = 1 << 8
    public static let shiftModifier: UInt32 = 1 << 9
    public static let optionModifier: UInt32 = 1 << 11
    public static let controlModifier: UInt32 = 1 << 12

    public static let supportedModifiersMask: UInt32 = commandModifier | shiftModifier | optionModifier | controlModifier
    public static let requiredModifiersMask: UInt32 = commandModifier | optionModifier | controlModifier

    public static let escapeKeyCode: UInt32 = 0x35
    private static let modifierOnlyKeyCodes: Set<UInt32> = [
        0x36, // Right Command
        0x37, // Left Command
        0x38, // Left Shift
        0x39, // Caps Lock
        0x3A, // Left Option
        0x3B, // Left Control
        0x3C, // Right Shift
        0x3D, // Right Option
        0x3E, // Right Control
        0x3F  // Function
    ]

    /// Default global clipboard shortcut: `⌘⇧V` (`kVK_ANSI_V` + `cmdKey | shiftKey`).
    public static let `default` = ClipboardHotKey(
        keyCode: 0x09,
        modifiers: commandModifier | shiftModifier
    )

    public var keyCode: UInt32
    public var modifiers: UInt32

    private enum CodingKeys: String, CodingKey {
        case keyCode
        case modifiers
    }

    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers & Self.supportedModifiersMask
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let keyCode = try container.decode(UInt32.self, forKey: .keyCode)
        let modifiers = try container.decode(UInt32.self, forKey: .modifiers)
        self.init(keyCode: keyCode, modifiers: modifiers)
    }

    /// Requires at least one of Command, Option, or Control and a non-modifier, non-Escape key.
    public var isValid: Bool {
        guard (modifiers & Self.requiredModifiersMask) != 0 else { return false }
        guard keyCode != Self.escapeKeyCode else { return false }
        guard !Self.modifierOnlyKeyCodes.contains(keyCode) else { return false }
        return true
    }

    public var displayString: String {
        var result = ""
        if (modifiers & Self.controlModifier) != 0 { result += "⌃" }
        if (modifiers & Self.optionModifier) != 0 { result += "⌥" }
        if (modifiers & Self.commandModifier) != 0 { result += "⌘" }
        if (modifiers & Self.shiftModifier) != 0 { result += "⇧" }
        result += Self.keyLabel(for: keyCode)
        return result
    }

    public static func keyLabel(for keyCode: UInt32) -> String {
        switch keyCode {
        case 0x00: "A"
        case 0x01: "S"
        case 0x02: "D"
        case 0x03: "F"
        case 0x04: "H"
        case 0x05: "G"
        case 0x06: "Z"
        case 0x07: "X"
        case 0x08: "C"
        case 0x09: "V"
        case 0x0B: "B"
        case 0x0C: "Q"
        case 0x0D: "W"
        case 0x0E: "E"
        case 0x0F: "R"
        case 0x10: "Y"
        case 0x11: "T"
        case 0x12: "1"
        case 0x13: "2"
        case 0x14: "3"
        case 0x15: "4"
        case 0x16: "6"
        case 0x17: "5"
        case 0x18: "="
        case 0x19: "9"
        case 0x1A: "7"
        case 0x1B: "-"
        case 0x1C: "8"
        case 0x1D: "0"
        case 0x1E: "]"
        case 0x1F: "O"
        case 0x20: "U"
        case 0x21: "["
        case 0x22: "I"
        case 0x23: "P"
        case 0x24: "↩"
        case 0x25: "L"
        case 0x26: "J"
        case 0x27: "'"
        case 0x28: "K"
        case 0x29: ";"
        case 0x2A: "\\"
        case 0x2B: ","
        case 0x2C: "/"
        case 0x2D: "N"
        case 0x2E: "M"
        case 0x2F: "."
        case 0x30: "⇥"
        case 0x31: "Space"
        case 0x32: "`"
        case 0x33: "⌫"
        case 0x35: "⎋"
        case 0x60: "F5"
        case 0x61: "F6"
        case 0x62: "F7"
        case 0x63: "F3"
        case 0x64: "F8"
        case 0x65: "F9"
        case 0x67: "F11"
        case 0x6D: "F10"
        case 0x6F: "F12"
        case 0x73: "↖"
        case 0x74: "⇞"
        case 0x75: "⌦"
        case 0x76: "F4"
        case 0x77: "↘"
        case 0x78: "F2"
        case 0x79: "⇟"
        case 0x7A: "F1"
        case 0x7B: "←"
        case 0x7C: "→"
        case 0x7D: "↓"
        case 0x7E: "↑"
        default: "Key\(keyCode)"
        }
    }
}

public enum ClipboardHotKeyRegistrationStatus: Equatable, Sendable {
    case disabled
    case registered(ClipboardHotKey)
    case conflict(ClipboardHotKey, statusCode: Int32)

    public var isRegistered: Bool {
        if case .registered = self { return true }
        return false
    }

    public var isConflict: Bool {
        if case .conflict = self { return true }
        return false
    }
}

public struct ClipboardSettings: Equatable, Sendable, Codable {
    public var isRecordingEnabled: Bool
    public var hotKeyEnabled: Bool
    public var pasteOnSelectEnabled: Bool
    public var hotKey: ClipboardHotKey

    private enum CodingKeys: String, CodingKey {
        case isRecordingEnabled
        case hotKeyEnabled
        case pasteOnSelectEnabled
        case hotKey
    }

    public init(
        isRecordingEnabled: Bool = true,
        hotKeyEnabled: Bool = true,
        pasteOnSelectEnabled: Bool = false,
        hotKey: ClipboardHotKey = .default
    ) {
        self.isRecordingEnabled = isRecordingEnabled
        self.hotKeyEnabled = hotKeyEnabled
        self.pasteOnSelectEnabled = pasteOnSelectEnabled
        self.hotKey = hotKey.isValid ? hotKey : .default
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isRecordingEnabled = try container.decodeIfPresent(Bool.self, forKey: .isRecordingEnabled) ?? true
        hotKeyEnabled = try container.decodeIfPresent(Bool.self, forKey: .hotKeyEnabled) ?? true
        pasteOnSelectEnabled = try container.decodeIfPresent(Bool.self, forKey: .pasteOnSelectEnabled) ?? false
        let decodedHotKey = try container.decodeIfPresent(ClipboardHotKey.self, forKey: .hotKey)
        hotKey = (decodedHotKey?.isValid == true ? decodedHotKey : nil) ?? .default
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
