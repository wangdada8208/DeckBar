import XCTest
@testable import DeckBarCore

final class DisplaySleepSequenceTests: XCTestCase {
    func testPointerReleaseSettlingDelayIsConfigured() {
        XCTAssertEqual(DisplaySleepSequencePlanner.pointerReleaseSettlingNanoseconds, 350_000_000)
    }

    func testPmsetIsAlwaysAttemptedBeforeDisplayWranglerFallback() {
        XCTAssertEqual(DisplaySleepSequencePlanner.hardwareMethodOrder, [
            .pmsetDisplaySleepNow,
            .ioDisplayWranglerIdleFallback
        ])
    }
}
