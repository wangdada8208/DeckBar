import Foundation
import XCTest
@testable import DeckBarCore

final class PopoverClickTargetResolverTests: XCTestCase {
    private let popoverFrame = CGRect(x: 100, y: 100, width: 300, height: 400)
    private let statusFrame = CGRect(x: 500, y: 970, width: 40, height: 30)

    func testOutsideSurfacesResolveToOutsideAndDismiss() {
        let geometry = PopoverClickGeometry(popoverFrame: popoverFrame, statusItemFrame: statusFrame)
        let points: [(String, CGPoint)] = [
            ("desktop", CGPoint(x: 300, y: 700)),
            ("empty menu bar", CGPoint(x: 700, y: 985)),
            ("other screen", CGPoint(x: 1600, y: 400)),
            ("another app panel", CGPoint(x: 10, y: 10))
        ]
        for (name, point) in points {
            let target = PopoverClickTargetResolver.target(window: .none, location: point, geometry: geometry)
            XCTAssertEqual(target, .outside, name)
            XCTAssertTrue(target.dismissesPopover, name)
        }
    }

    func testKnownWindowKindsTakePrecedenceOverGeometry() {
        let geometry = PopoverClickGeometry(popoverFrame: popoverFrame, statusItemFrame: statusFrame)
        XCTAssertEqual(
            PopoverClickTargetResolver.target(window: .insidePopover, location: CGPoint(x: 0, y: 0), geometry: geometry),
            .insidePopover
        )
        XCTAssertEqual(
            PopoverClickTargetResolver.target(window: .statusItem, location: CGPoint(x: 0, y: 0), geometry: geometry),
            .statusItem
        )
        let other = PopoverClickTargetResolver.target(
            window: .other,
            location: CGPoint(x: 200, y: 200),
            geometry: geometry
        )
        XCTAssertEqual(other, .outside)
        XCTAssertTrue(other.dismissesPopover)
    }

    func testStatusItemAndInsideClicksDoNotDismiss() {
        let geometry = PopoverClickGeometry(popoverFrame: popoverFrame, statusItemFrame: statusFrame)
        let status = PopoverClickTargetResolver.target(
            window: .none,
            location: CGPoint(x: 520, y: 1000),
            geometry: geometry
        )
        XCTAssertEqual(status, .statusItem)
        XCTAssertFalse(status.dismissesPopover)

        let inside = PopoverClickTargetResolver.target(
            window: .none,
            location: CGPoint(x: 150, y: 300),
            geometry: geometry
        )
        XCTAssertEqual(inside, .insidePopover)
        XCTAssertFalse(inside.dismissesPopover)
    }

    func testGlobalClickInsidePopoverOrSubmenuStaysOpen() {
        let submenu = CGRect(x: 420, y: 200, width: 180, height: 220)
        let geometry = PopoverClickGeometry(
            popoverFrame: popoverFrame,
            statusItemFrame: statusFrame,
            interactiveFrames: [submenu]
        )
        XCTAssertEqual(
            PopoverClickTargetResolver.target(window: .none, location: CGPoint(x: 150, y: 300), geometry: geometry),
            .insidePopover
        )
        XCTAssertEqual(
            PopoverClickTargetResolver.target(window: .none, location: CGPoint(x: 500, y: 300), geometry: geometry),
            .insidePopover
        )
    }

    func testStatusItemEdgesUseTopLeftPixelConvention() {
        XCTAssertTrue(PopoverStatusItemHitTest.contains(CGPoint(x: 500, y: 985), in: statusFrame))
        XCTAssertTrue(PopoverStatusItemHitTest.contains(CGPoint(x: 520, y: 1000), in: statusFrame))
        XCTAssertFalse(PopoverStatusItemHitTest.contains(CGPoint(x: 520, y: 970), in: statusFrame))
        XCTAssertFalse(PopoverStatusItemHitTest.contains(CGPoint(x: 540, y: 985), in: statusFrame))
        XCTAssertFalse(PopoverStatusItemHitTest.contains(CGPoint(x: 500, y: 1000.1), in: statusFrame))
    }

    func testGlobalClickOnStatusItemResolvesToStatusItem() {
        let geometry = PopoverClickGeometry(popoverFrame: popoverFrame, statusItemFrame: statusFrame)
        XCTAssertEqual(
            PopoverClickTargetResolver.target(window: .none, location: CGPoint(x: 520, y: 1000), geometry: geometry),
            .statusItem
        )
        XCTAssertEqual(
            PopoverClickTargetResolver.target(window: .none, location: CGPoint(x: 540, y: 985), geometry: geometry),
            .outside
        )
    }
}
