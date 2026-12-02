#if os(macOS)
import AppKit
import XCTest
@testable import DeckBarCore
@testable import DeckBarMacOS

final class SFSymbolValidationTests: XCTestCase {
    func testEveryDeckBarSymbolExistsOnMacOS() {
        XCTAssertFalse(DeckBarSymbols.all.isEmpty)
        for symbol in DeckBarSymbols.all {
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            XCTAssertNotNil(image, "SF Symbol missing or unavailable: \(symbol)")
        }
    }

    func testSymbolCatalogHasNoDuplicateNames() {
        XCTAssertEqual(Set(DeckBarSymbols.all).count, DeckBarSymbols.all.count)
    }
}

final class MenuBarWidthMeasurementTests: XCTestCase {
    func testFiveMetricRenderedTextNeverExceedsMeasuredReferenceWidth() {
        let metrics = Set(MenuBarMetric.allCases)
        let font = MenuBarWidthMeasurement.font
        let reference = MenuBarSummaryFormatter.referenceText(enabledMetrics: metrics)
        let referenceWidth = MenuBarWidthMeasurement.width(of: reference, font: font)

        let widestActual = MenuBarSummaryFormatter.text(
            input: MenuBarSummaryInput(
                cpuFraction: 1,
                networkDownBytesPerSecond: 999_000_000,
                memoryFraction: 1,
                temperatureCelsius: 999,
                quotaRemainingPercent: 100
            ),
            enabledMetrics: metrics
        )
        let actualWidth = MenuBarWidthMeasurement.width(of: widestActual, font: font)

        XCTAssertLessThanOrEqual(actualWidth, referenceWidth + 0.5)
        XCTAssertFalse(widestActual.contains("\n"))
    }

    func testFiveMetricStatusItemLengthContainsMeasuredReferenceText() {
        let metrics = Set(MenuBarMetric.allCases)
        let font = MenuBarWidthMeasurement.font
        let reference = MenuBarSummaryFormatter.referenceText(enabledMetrics: metrics)
        let referenceWidth = MenuBarWidthMeasurement.width(of: reference, font: font)
        let length = MenuBarWidthMeasurement.statusItemLength(referenceText: reference, font: font, imageWidth: 18)

        XCTAssertGreaterThanOrEqual(length, (referenceWidth + 18 + MenuBarWidthMeasurement.imageTitleSpacing + MenuBarWidthMeasurement.horizontalPadding).rounded(.up))
        XCTAssertLessThan(length, 320)
    }

    func testAttributedTitleUsesClippingSingleLineParagraph() {
        let attributes = MenuBarWidthMeasurement.titleAttributes()
        guard let paragraph = attributes[.paragraphStyle] as? NSParagraphStyle else {
            XCTFail("missing paragraph style")
            return
        }
        XCTAssertEqual(paragraph.lineBreakMode, .byClipping)
        XCTAssertNotNil(attributes[.font] as? NSFont)
    }
}
#endif
