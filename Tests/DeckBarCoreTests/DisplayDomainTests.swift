import XCTest

@testable import DeckBarCore

final class DisplayDomainTests: XCTestCase {
    private func display(
        id: UInt32,
        builtIn: Bool = false,
        online: Bool = true,
        mode: DisplayControlMode = .ddcHardware,
        brightness: Double = 0.5
    ) -> DisplayItem {
        DisplayItem(
            id: DisplayID(id),
            name: "Display \(id)",
            isBuiltIn: builtIn,
            isOnline: online,
            controlMode: mode,
            brightness: NormalizedLevel(brightness),
            volume: NormalizedLevel(0.5)
        )
    }

    func testNormalizedLevelClampsAboveOne() {
        XCTAssertEqual(NormalizedLevel(1.7), .one)
    }

    func testNormalizedLevelClampsBelowZeroAndNonFiniteInput() {
        XCTAssertEqual(NormalizedLevel(-0.2), .zero)
        XCTAssertEqual(NormalizedLevel(.nan), .zero)
    }

    func testSteppingClampsAtBothEnds() {
        XCTAssertEqual(NormalizedLevel(0.95).stepped(by: 2), .one)
        XCTAssertEqual(NormalizedLevel(0.05).stepped(by: -2), .zero)
        XCTAssertEqual(NormalizedLevel(0.5).stepped(by: 1).percent, 55)
    }

    func testSyncPlanAssignsTargetToEveryOnlineDisplay() {
        let displays = [display(id: 1), display(id: 2), display(id: 3, online: false)]
        let plan = DisplaySyncPlanner.synchronizedBrightnessPlan(displays: displays, target: NormalizedLevel(0.8))
        XCTAssertEqual(plan, [DisplayID(1): NormalizedLevel(0.8), DisplayID(2): NormalizedLevel(0.8)])
    }

    func testPreferredSyncTargetUsesFirstExternalDisplay() {
        let displays = [display(id: 1, builtIn: true, brightness: 0.2), display(id: 2, brightness: 0.7)]
        XCTAssertEqual(DisplaySyncPlanner.preferredSyncTarget(displays: displays), NormalizedLevel(0.7))
    }

    func testBuiltInPanelCanBeSuppressedWhenExternalDisplayIsOnline() {
        let decision = BuiltInPanelPolicy.decision(
            externalOnlyModeRequested: true,
            displays: [display(id: 1, builtIn: true), display(id: 2)],
            currentSuppression: .none
        )
        XCTAssertEqual(decision, .suppress)
    }

    func testBuiltInPanelNeverSuppressedWithoutExternalDisplay() {
        let decision = BuiltInPanelPolicy.decision(
            externalOnlyModeRequested: true,
            displays: [display(id: 1, builtIn: true)],
            currentSuppression: .none
        )
        XCTAssertEqual(decision, .none)
    }

    func testBuiltInPanelNeverSuppressedWithOfflineBuiltInPanel() {
        let decision = BuiltInPanelPolicy.decision(
            externalOnlyModeRequested: true,
            displays: [display(id: 1, builtIn: true, online: false), display(id: 2)],
            currentSuppression: .none
        )
        XCTAssertEqual(decision, .none)
    }

    func testBuiltInPanelRestoresWhenExternalDisplayDisappears() {
        let decision = BuiltInPanelPolicy.decision(
            externalOnlyModeRequested: true,
            displays: [display(id: 1, builtIn: true)],
            currentSuppression: .softwareBlackout
        )
        XCTAssertEqual(decision, .restore)
    }

    func testBuiltInPanelRestoresWhenUserDisablesExternalOnlyMode() {
        let decision = BuiltInPanelPolicy.decision(
            externalOnlyModeRequested: false,
            displays: [display(id: 1, builtIn: true), display(id: 2)],
            currentSuppression: .softwareBlackout
        )
        XCTAssertEqual(decision, .restore)
    }

    func testHardwareDDCSupportFollowsControlMode() {
        XCTAssertTrue(display(id: 1, mode: .ddcHardware).supportsHardwareDDC)
        XCTAssertFalse(display(id: 2, mode: .softwareDimming).supportsHardwareDDC)
    }
}
