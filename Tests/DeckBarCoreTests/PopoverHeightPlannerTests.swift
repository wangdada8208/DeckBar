import XCTest
@testable import DeckBarCore

final class PopoverHeightPlannerTests: XCTestCase {
    func testMainDisplayPageIsCompactWithoutDeadSpace() {
        let height = DeckBarPopoverHeightPlanner.preferredHeight(for: DeckBarPopoverLayoutInput(
            displayCount: 1,
            displayVolumeControlCount: 0
        ))
        XCTAssertEqual(height, 432)
        XCTAssertGreaterThanOrEqual(height, DeckBarPopoverHeightPlanner.minimumHeight)
        XCTAssertLessThanOrEqual(height, DeckBarPopoverHeightPlanner.maximumHeight)
    }

    func testQuickPanelsIncreaseHeightAndKeepAwakeIsSmallerThanClamshellHelp() {
        let base = DeckBarPopoverHeightPlanner.preferredHeight(for: DeckBarPopoverLayoutInput())
        let keepAwake = DeckBarPopoverHeightPlanner.preferredHeight(for: DeckBarPopoverLayoutInput(quickPanel: .keepAwake))
        let clamshell = DeckBarPopoverHeightPlanner.preferredHeight(for: DeckBarPopoverLayoutInput(quickPanel: .clamshell))
        XCTAssertGreaterThan(keepAwake, base)
        XCTAssertGreaterThan(clamshell, keepAwake)
    }

    func testVolumeControlAddsOnlyTheNeededSliderHeight() {
        let withoutVolume = DeckBarPopoverHeightPlanner.preferredHeight(for: DeckBarPopoverLayoutInput(
            displayCount: 1,
            displayVolumeControlCount: 0
        ))
        let withVolume = DeckBarPopoverHeightPlanner.preferredHeight(for: DeckBarPopoverLayoutInput(
            displayCount: 1,
            displayVolumeControlCount: 1
        ))
        XCTAssertEqual(withVolume - withoutVolume, 38)
    }

    func testEveryPageStaysInsideTheAdaptiveBounds() {
        for tab in DeckBarPopoverTabKind.allCases {
            let input = DeckBarPopoverLayoutInput(
                selectedTab: tab,
                showsUpdateBanner: true,
                quickPanel: .clamshell,
                displayCount: 6,
                displayVolumeControlCount: 6,
                hasDisplayError: true,
                telemetryIsAvailable: true,
                hasTelemetryError: true,
                usbCPortCount: 8,
                usbCIsRefreshing: true,
                hasUSBError: true,
                quotaSnapshotCount: 8,
                hasQuotaError: true
            )
            let height = DeckBarPopoverHeightPlanner.preferredHeight(for: input)
            XCTAssertGreaterThanOrEqual(height, DeckBarPopoverHeightPlanner.minimumHeight, "tab \(tab)")
            XCTAssertLessThanOrEqual(height, DeckBarPopoverHeightPlanner.maximumHeight, "tab \(tab)")
        }
    }

    func testSettingsAndOnboardingUseCompactHeights() {
        XCTAssertEqual(DeckBarPopoverHeightPlanner.preferredHeight(for: DeckBarPopoverLayoutInput(surface: .settings)), 500)
        XCTAssertEqual(DeckBarPopoverHeightPlanner.preferredHeight(for: DeckBarPopoverLayoutInput(surface: .onboarding)), 500)
    }
}
