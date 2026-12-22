import Foundation
import XCTest
@testable import DeckBarCore

final class InlineConfirmationStateTests: XCTestCase {
    func testFirstTapArmsWithoutConfirmingAndSecondTapConfirmsAndResets() {
        var state = InlineConfirmationState()
        XCTAssertFalse(state.isArmed)
        XCTAssertEqual(state.armGeneration, 0)

        let firstConfirmed = state.tap()
        XCTAssertFalse(firstConfirmed)
        XCTAssertTrue(state.isArmed)
        XCTAssertEqual(state.armGeneration, 1)

        let secondConfirmed = state.tap()
        XCTAssertTrue(secondConfirmed)
        XCTAssertFalse(state.isArmed)
        XCTAssertEqual(state.armGeneration, 1)

        // Subsequent tap must re-arm rather than immediately confirming again.
        let thirdConfirmed = state.tap()
        XCTAssertFalse(thirdConfirmed)
        XCTAssertTrue(state.isArmed)
        XCTAssertEqual(state.armGeneration, 2)
    }

    func testDisabledTapNeverArmsAndDisarmsPreviouslyArmedState() {
        var state = InlineConfirmationState()
        XCTAssertFalse(state.tap(isEnabled: false))
        XCTAssertFalse(state.isArmed)
        XCTAssertEqual(state.armGeneration, 0)

        XCTAssertFalse(state.tap(isEnabled: true))
        XCTAssertTrue(state.isArmed)

        XCTAssertFalse(state.tap(isEnabled: false))
        XCTAssertFalse(state.isArmed)
    }

    func testDisarmIfExpiredOnlyDisarmsMatchingGeneration() {
        var state = InlineConfirmationState()
        _ = state.tap()
        let firstGeneration = state.armGeneration

        state.disarm()
        XCTAssertFalse(state.isArmed)

        _ = state.tap()
        let secondGeneration = state.armGeneration
        XCTAssertNotEqual(firstGeneration, secondGeneration)

        // A stale timer firing for the earlier arm generation must not disarm the new one.
        state.disarmIfExpired(for: firstGeneration)
        XCTAssertTrue(state.isArmed)

        // When the active generation expires, it disarms cleanly.
        state.disarmIfExpired(for: secondGeneration)
        XCTAssertFalse(state.isArmed)
    }

    func testDefaultTimeoutMatchesThreeAndHalfSeconds() {
        XCTAssertEqual(InlineConfirmationState.defaultTimeout, .seconds(3.5))
    }
}
