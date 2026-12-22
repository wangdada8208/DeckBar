import Foundation

public enum ClipboardNavigationDirection: Equatable, Sendable {
    case up
    case down
    case pageUp
    case pageDown
}

public enum ClipboardKeyboardCommand: Equatable, Sendable {
    case move(ClipboardNavigationDirection)
    case copySelected
    case pasteSelected
    case quickSelect(Int)
    case togglePinSelected
    case deleteSelected
    case escape
}

public struct ClipboardKeyInput: Equatable, Sendable {
    public let keyCode: UInt16
    public let charactersIgnoringModifiers: String
    public let hasCommand: Bool
    public let hasControl: Bool
    public let hasOption: Bool
    public let hasShift: Bool

    public init(
        keyCode: UInt16,
        charactersIgnoringModifiers: String = "",
        hasCommand: Bool = false,
        hasControl: Bool = false,
        hasOption: Bool = false,
        hasShift: Bool = false
    ) {
        self.keyCode = keyCode
        self.charactersIgnoringModifiers = charactersIgnoringModifiers
        self.hasCommand = hasCommand
        self.hasControl = hasControl
        self.hasOption = hasOption
        self.hasShift = hasShift
    }

    public var hasNoModifiers: Bool {
        !hasCommand && !hasControl && !hasOption && !hasShift
    }
}

public enum ClipboardKeyboardNavigation {
    public enum KeyCode {
        public static let returnKey: UInt16 = 36
        public static let keypadEnter: UInt16 = 76
        public static let delete: UInt16 = 51
        public static let forwardDelete: UInt16 = 117
        public static let escape: UInt16 = 53
        public static let pageUp: UInt16 = 116
        public static let pageDown: UInt16 = 121
        public static let downArrow: UInt16 = 125
        public static let upArrow: UInt16 = 126
        public static let keyP: UInt16 = 35
        public static let keyN: UInt16 = 45
    }

    public static func command(for input: ClipboardKeyInput) -> ClipboardKeyboardCommand? {
        let lowercased = input.charactersIgnoringModifiers.lowercased()

        if input.hasNoModifiers {
            switch input.keyCode {
            case KeyCode.upArrow:
                return .move(.up)
            case KeyCode.downArrow:
                return .move(.down)
            case KeyCode.pageUp:
                return .move(.pageUp)
            case KeyCode.pageDown:
                return .move(.pageDown)
            case KeyCode.returnKey, KeyCode.keypadEnter:
                return .copySelected
            case KeyCode.escape:
                return .escape
            default:
                return nil
            }
        }

        if input.hasControl && !input.hasCommand && !input.hasOption && !input.hasShift {
            if matchesLetter("p", lowercased: lowercased, fallbackKeyCode: KeyCode.keyP, keyCode: input.keyCode) {
                return .move(.up)
            }
            if matchesLetter("n", lowercased: lowercased, fallbackKeyCode: KeyCode.keyN, keyCode: input.keyCode) {
                return .move(.down)
            }
            return nil
        }

        if input.hasOption && !input.hasCommand && !input.hasControl && !input.hasShift {
            switch input.keyCode {
            case KeyCode.returnKey, KeyCode.keypadEnter:
                return .pasteSelected
            case KeyCode.delete, KeyCode.forwardDelete:
                return .deleteSelected
            default:
                if matchesLetter("p", lowercased: lowercased, fallbackKeyCode: KeyCode.keyP, keyCode: input.keyCode) {
                    return .togglePinSelected
                }
                return nil
            }
        }

        if input.hasCommand && !input.hasOption && !input.hasControl && !input.hasShift {
            if lowercased.count == 1,
               let scalar = lowercased.unicodeScalars.first,
               scalar.value >= UnicodeScalar("1").value,
               scalar.value <= UnicodeScalar("9").value {
                return .quickSelect(Int(scalar.value - UnicodeScalar("1").value))
            }
            return nil
        }

        return nil
    }

    private static func matchesLetter(
        _ target: String,
        lowercased: String,
        fallbackKeyCode: UInt16,
        keyCode: UInt16
    ) -> Bool {
        if lowercased == target {
            return true
        }
        let isASCIILetter = lowercased.count == 1
            && lowercased.unicodeScalars.first.map { $0.value >= 97 && $0.value <= 122 } == true
        if !isASCIILetter {
            return keyCode == fallbackKeyCode
        }
        return false
    }
}

public enum ClipboardSelectionLogic {
    public static let defaultPageStep = 5
    public static let maxQuickSelectCount = 9

    public static func reconciledSelection(currentID: UUID?, in entryIDs: [UUID]) -> UUID? {
        guard !entryIDs.isEmpty else { return nil }
        if let currentID, entryIDs.contains(currentID) {
            return currentID
        }
        return entryIDs.first
    }

    public static func selectionAfterFilterChange(in entryIDs: [UUID]) -> UUID? {
        entryIDs.first
    }

    public static func movedSelection(
        currentID: UUID?,
        in entryIDs: [UUID],
        direction: ClipboardNavigationDirection,
        pageStep: Int = defaultPageStep
    ) -> UUID? {
        guard !entryIDs.isEmpty else { return nil }
        let step = max(1, pageStep)
        guard let currentID, let currentIndex = entryIDs.firstIndex(of: currentID) else {
            return entryIDs.first
        }

        let targetIndex: Int
        switch direction {
        case .up:
            targetIndex = max(0, currentIndex - 1)
        case .down:
            targetIndex = min(entryIDs.count - 1, currentIndex + 1)
        case .pageUp:
            targetIndex = max(0, currentIndex - step)
        case .pageDown:
            targetIndex = min(entryIDs.count - 1, currentIndex + step)
        }
        return entryIDs[targetIndex]
    }

    public static func selectionAfterDeleting(
        deletedID: UUID,
        currentID: UUID?,
        in entryIDsBeforeDelete: [UUID]
    ) -> UUID? {
        guard let deletedIndex = entryIDsBeforeDelete.firstIndex(of: deletedID) else {
            return reconciledSelection(currentID: currentID, in: entryIDsBeforeDelete)
        }

        var remaining = entryIDsBeforeDelete
        remaining.remove(at: deletedIndex)
        guard !remaining.isEmpty else { return nil }

        if let currentID, currentID != deletedID, remaining.contains(currentID) {
            return currentID
        }
        let nextIndex = min(deletedIndex, remaining.count - 1)
        return remaining[nextIndex]
    }

    public static func entryID(atQuickSelectIndex index: Int, in entryIDs: [UUID]) -> UUID? {
        guard index >= 0, index < maxQuickSelectCount, index < entryIDs.count else {
            return nil
        }
        return entryIDs[index]
    }

    public static func shortcutBadge(forIndex index: Int) -> String? {
        guard index >= 0, index < maxQuickSelectCount else {
            return nil
        }
        return "⌘\(index + 1)"
    }
}
