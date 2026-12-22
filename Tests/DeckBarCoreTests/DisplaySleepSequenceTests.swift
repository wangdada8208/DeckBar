import XCTest

@testable import DeckBarCore

final class DisplaySleepSequenceTests: XCTestCase {
    func testUserInterfacePreambleClosesPopoverBeforeWaitingForMouseRelease() {
        XCTAssertEqual(
            DisplaySleepSequencePlanner.userInterfacePreamble,
            [
                .closePopover,
                .waitForPointerRelease
            ])
        XCTAssertEqual(DisplaySleepSequencePlanner.pointerReleaseSettlingNanoseconds, 350_000_000)
    }

    func testPmsetIsAlwaysAttemptedBeforeDisplayWranglerFallback() {
        XCTAssertEqual(
            DisplaySleepSequencePlanner.hardwareMethodOrder,
            [
                .pmsetDisplaySleepNow,
                .ioDisplayWranglerIdleFallback
            ])
    }
}
