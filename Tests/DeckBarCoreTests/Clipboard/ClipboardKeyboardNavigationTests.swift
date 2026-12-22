import Foundation
import XCTest
@testable import DeckBarCore

final class ClipboardKeyboardNavigationTests: XCTestCase {
    private func makeIDs(_ count: Int) -> [UUID] {
        (0..<count).map { _ in UUID() }
    }

    func testReconciledSelectionDefaultsToFirstAndPreservesValidSelection() {
        let ids = makeIDs(3)
        XCTAssertNil(ClipboardSelectionLogic.reconciledSelection(currentID: nil, in: []))
        XCTAssertEqual(ClipboardSelectionLogic.reconciledSelection(currentID: nil, in: ids), ids[0])
        XCTAssertEqual(ClipboardSelectionLogic.reconciledSelection(currentID: ids[1], in: ids), ids[1])
        XCTAssertEqual(ClipboardSelectionLogic.reconciledSelection(currentID: UUID(), in: ids), ids[0])
    }

    func testFilterChangeResetsSelectionToFirstEntry() {
        let ids = makeIDs(4)
        XCTAssertEqual(ClipboardSelectionLogic.selectionAfterFilterChange(in: ids), ids[0])
        XCTAssertNil(ClipboardSelectionLogic.selectionAfterFilterChange(in: []))
    }

    func testMovedSelectionNavigatesAndClampsAtBoundaries() {
        let ids = makeIDs(8)

        // Down and Up movement
        XCTAssertEqual(ClipboardSelectionLogic.movedSelection(currentID: ids[0], in: ids, direction: .down), ids[1])
        XCTAssertEqual(ClipboardSelectionLogic.movedSelection(currentID: ids[1], in: ids, direction: .up), ids[0])

        // Boundary clamping at top and bottom
        XCTAssertEqual(ClipboardSelectionLogic.movedSelection(currentID: ids[0], in: ids, direction: .up), ids[0])
        XCTAssertEqual(ClipboardSelectionLogic.movedSelection(currentID: ids[7], in: ids, direction: .down), ids[7])

        // PageDown and PageUp with default step (5) and clamping
        XCTAssertEqual(ClipboardSelectionLogic.movedSelection(currentID: ids[0], in: ids, direction: .pageDown), ids[5])
        XCTAssertEqual(ClipboardSelectionLogic.movedSelection(currentID: ids[5], in: ids, direction: .pageDown), ids[7])
        XCTAssertEqual(ClipboardSelectionLogic.movedSelection(currentID: ids[7], in: ids, direction: .pageUp), ids[2])
        XCTAssertEqual(ClipboardSelectionLogic.movedSelection(currentID: ids[2], in: ids, direction: .pageUp), ids[0])

        // Custom page step
        XCTAssertEqual(ClipboardSelectionLogic.movedSelection(currentID: ids[1], in: ids, direction: .pageDown, pageStep: 3), ids[4])
        XCTAssertEqual(ClipboardSelectionLogic.movedSelection(currentID: ids[4], in: ids, direction: .pageUp, pageStep: 3), ids[1])
    }

    func testMovedSelectionHandlesEmptySingleAndStaleSelection() {
        XCTAssertNil(ClipboardSelectionLogic.movedSelection(currentID: UUID(), in: [], direction: .down))

        let single = makeIDs(1)
        XCTAssertEqual(ClipboardSelectionLogic.movedSelection(currentID: single[0], in: single, direction: .up), single[0])
        XCTAssertEqual(ClipboardSelectionLogic.movedSelection(currentID: single[0], in: single, direction: .down), single[0])
        XCTAssertEqual(ClipboardSelectionLogic.movedSelection(currentID: single[0], in: single, direction: .pageUp), single[0])
        XCTAssertEqual(ClipboardSelectionLogic.movedSelection(currentID: single[0], in: single, direction: .pageDown), single[0])

        let ids = makeIDs(3)
        XCTAssertEqual(ClipboardSelectionLogic.movedSelection(currentID: nil, in: ids, direction: .down), ids[0])
        XCTAssertEqual(ClipboardSelectionLogic.movedSelection(currentID: UUID(), in: ids, direction: .up), ids[0])
    }

    func testSelectionAfterDeletingAdvancesToAdjacentEntry() {
        let ids = makeIDs(4)

        // Deleting first selected -> moves to next (ids[1])
        XCTAssertEqual(
            ClipboardSelectionLogic.selectionAfterDeleting(deletedID: ids[0], currentID: ids[0], in: ids),
            ids[1]
        )

        // Deleting middle selected -> moves to following item (ids[2])
        XCTAssertEqual(
            ClipboardSelectionLogic.selectionAfterDeleting(deletedID: ids[1], currentID: ids[1], in: ids),
            ids[2]
        )

        // Deleting last selected -> moves to previous item (ids[2])
        XCTAssertEqual(
            ClipboardSelectionLogic.selectionAfterDeleting(deletedID: ids[3], currentID: ids[3], in: ids),
            ids[2]
        )

        // Deleting non-selected item -> preserves current selection
        XCTAssertEqual(
            ClipboardSelectionLogic.selectionAfterDeleting(deletedID: ids[2], currentID: ids[0], in: ids),
            ids[0]
        )

        // Deleting the only item -> nil
        let single = makeIDs(1)
        XCTAssertNil(
            ClipboardSelectionLogic.selectionAfterDeleting(deletedID: single[0], currentID: single[0], in: single)
        )

        // Deleting an unknown ID -> reconciles cleanly
        XCTAssertEqual(
            ClipboardSelectionLogic.selectionAfterDeleting(deletedID: UUID(), currentID: ids[1], in: ids),
            ids[1]
        )
    }

    func testQuickSelectIndicesAndShortcutBadges() {
        let ids = makeIDs(12)
        for index in 0..<9 {
            XCTAssertEqual(ClipboardSelectionLogic.entryID(atQuickSelectIndex: index, in: ids), ids[index])
            XCTAssertEqual(ClipboardSelectionLogic.shortcutBadge(forIndex: index), "⌘\(index + 1)")
        }

        XCTAssertNil(ClipboardSelectionLogic.entryID(atQuickSelectIndex: -1, in: ids))
        XCTAssertNil(ClipboardSelectionLogic.entryID(atQuickSelectIndex: 9, in: ids))
        XCTAssertNil(ClipboardSelectionLogic.shortcutBadge(forIndex: -1))
        XCTAssertNil(ClipboardSelectionLogic.shortcutBadge(forIndex: 9))

        let shortList = makeIDs(2)
        XCTAssertEqual(ClipboardSelectionLogic.entryID(atQuickSelectIndex: 1, in: shortList), shortList[1])
        XCTAssertNil(ClipboardSelectionLogic.entryID(atQuickSelectIndex: 2, in: shortList))
    }

    func testKeyboardCommandMappingCoversNavigationAndActions() {
        XCTAssertEqual(
            ClipboardKeyboardNavigation.command(for: ClipboardKeyInput(keyCode: ClipboardKeyboardNavigation.KeyCode.upArrow)),
            .move(.up)
        )
        XCTAssertEqual(
            ClipboardKeyboardNavigation.command(for: ClipboardKeyInput(keyCode: ClipboardKeyboardNavigation.KeyCode.downArrow)),
            .move(.down)
        )
        XCTAssertEqual(
            ClipboardKeyboardNavigation.command(for: ClipboardKeyInput(keyCode: ClipboardKeyboardNavigation.KeyCode.pageUp)),
            .move(.pageUp)
        )
        XCTAssertEqual(
            ClipboardKeyboardNavigation.command(for: ClipboardKeyInput(keyCode: ClipboardKeyboardNavigation.KeyCode.pageDown)),
            .move(.pageDown)
        )
        XCTAssertEqual(
            ClipboardKeyboardNavigation.command(for: ClipboardKeyInput(keyCode: ClipboardKeyboardNavigation.KeyCode.keyP, charactersIgnoringModifiers: "p", hasControl: true)),
            .move(.up)
        )
        XCTAssertEqual(
            ClipboardKeyboardNavigation.command(for: ClipboardKeyInput(keyCode: ClipboardKeyboardNavigation.KeyCode.keyN, charactersIgnoringModifiers: "n", hasControl: true)),
            .move(.down)
        )
        XCTAssertEqual(
            ClipboardKeyboardNavigation.command(for: ClipboardKeyInput(keyCode: ClipboardKeyboardNavigation.KeyCode.returnKey)),
            .copySelected
        )
        XCTAssertEqual(
            ClipboardKeyboardNavigation.command(for: ClipboardKeyInput(keyCode: ClipboardKeyboardNavigation.KeyCode.keypadEnter)),
            .copySelected
        )
        XCTAssertEqual(
            ClipboardKeyboardNavigation.command(for: ClipboardKeyInput(keyCode: ClipboardKeyboardNavigation.KeyCode.returnKey, hasOption: true)),
            .pasteSelected
        )
        XCTAssertEqual(
            ClipboardKeyboardNavigation.command(for: ClipboardKeyInput(keyCode: ClipboardKeyboardNavigation.KeyCode.keypadEnter, hasOption: true)),
            .pasteSelected
        )
        XCTAssertEqual(
            ClipboardKeyboardNavigation.command(for: ClipboardKeyInput(keyCode: ClipboardKeyboardNavigation.KeyCode.keyP, charactersIgnoringModifiers: "p", hasOption: true)),
            .togglePinSelected
        )
        XCTAssertEqual(
            ClipboardKeyboardNavigation.command(for: ClipboardKeyInput(keyCode: ClipboardKeyboardNavigation.KeyCode.keyP, charactersIgnoringModifiers: "P", hasOption: true)),
            .togglePinSelected
        )
        XCTAssertEqual(
            ClipboardKeyboardNavigation.command(for: ClipboardKeyInput(keyCode: ClipboardKeyboardNavigation.KeyCode.delete, hasOption: true)),
            .deleteSelected
        )
        XCTAssertEqual(
            ClipboardKeyboardNavigation.command(for: ClipboardKeyInput(keyCode: ClipboardKeyboardNavigation.KeyCode.forwardDelete, hasOption: true)),
            .deleteSelected
        )
        XCTAssertEqual(
            ClipboardKeyboardNavigation.command(for: ClipboardKeyInput(keyCode: ClipboardKeyboardNavigation.KeyCode.escape)),
            .escape
        )

        for digit in 1...9 {
            XCTAssertEqual(
                ClipboardKeyboardNavigation.command(for: ClipboardKeyInput(keyCode: 0, charactersIgnoringModifiers: "\(digit)", hasCommand: true)),
                .quickSelect(digit - 1)
            )
        }
    }

    func testKeyboardCommandMappingIgnoresUnsupportedShortcuts() {
        XCTAssertNil(
            ClipboardKeyboardNavigation.command(for: ClipboardKeyInput(keyCode: 0, charactersIgnoringModifiers: "0", hasCommand: true))
        )
        XCTAssertNil(
            ClipboardKeyboardNavigation.command(for: ClipboardKeyInput(keyCode: ClipboardKeyboardNavigation.KeyCode.upArrow, hasCommand: true))
        )
        XCTAssertNil(
            ClipboardKeyboardNavigation.command(for: ClipboardKeyInput(keyCode: ClipboardKeyboardNavigation.KeyCode.downArrow, hasShift: true))
        )
        XCTAssertNil(
            ClipboardKeyboardNavigation.command(for: ClipboardKeyInput(keyCode: ClipboardKeyboardNavigation.KeyCode.keyP, charactersIgnoringModifiers: "p", hasCommand: true, hasOption: true))
        )
        XCTAssertNil(
            ClipboardKeyboardNavigation.command(for: ClipboardKeyInput(keyCode: ClipboardKeyboardNavigation.KeyCode.delete))
        )
        XCTAssertNil(
            ClipboardKeyboardNavigation.command(for: ClipboardKeyInput(keyCode: 8, charactersIgnoringModifiers: "c", hasCommand: true))
        )
    }
}
