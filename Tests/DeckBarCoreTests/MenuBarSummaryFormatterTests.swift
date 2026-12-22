import XCTest

@testable import DeckBarCore

final class MenuBarSummaryFormatterTests: XCTestCase {
    func testCompactMenuBarTextUsesShortStableLabels() {
        let metrics: Set<MenuBarMetric> = [.cpu, .network, .memory, .temperature, .quota]
        let text = MenuBarSummaryFormatter.text(
            input: MenuBarSummaryInput(
                cpuFraction: 0.23,
                networkDownBytesPerSecond: 14_000,
                memoryFraction: 0.78,
                temperatureCelsius: 40,
                quotaRemainingPercent: 40
            ),
            enabledMetrics: metrics
        )
        XCTAssertEqual(text, "CPU 23% ↓14K MEM 78% 40° AI 40%")
        XCTAssertFalse(text.contains("\n"))
    }

    func testNetworkUsesCompactBoundedRate() {
        XCTAssertEqual(MenuBarSummaryFormatter.compactNetworkRate(0), "0B")
        XCTAssertEqual(MenuBarSummaryFormatter.compactNetworkRate(12_000), "12K")
        XCTAssertEqual(MenuBarSummaryFormatter.compactNetworkRate(1_200_000), "1.2M")
        XCTAssertEqual(MenuBarSummaryFormatter.compactNetworkRate(980_000_000), "980M")
        XCTAssertLessThanOrEqual(MenuBarSummaryFormatter.compactNetworkRate(999_999).count, 4)
    }

    // The legacy fixed-width variant had zero production callers (the
    // menu bar renders `compactNetworkRate`); the bounded-width
    // invariant it padded for is restated directly on the live API.
    func testCompactNetworkRateStaysBoundedToFourCharacters() {
        for bytes: UInt64 in [0, 12_000, 1_200_000, 999_999, .max] {
            XCTAssertLessThanOrEqual(MenuBarSummaryFormatter.compactNetworkRate(bytes).count, 4, "\(bytes)")
        }
    }

    func testReferenceTextCoversTheWidestAllMetricsTemplate() {
        let metrics: Set<MenuBarMetric> = [.quota, .temperature, .memory, .network, .cpu]
        XCTAssertEqual(
            MenuBarSummaryFormatter.referenceText(enabledMetrics: metrics),
            "CPU 100% ↓999M MEM 100% 999° AI 100%"
        )
        XCTAssertEqual(MenuBarSummaryFormatter.referenceText(enabledMetrics: metrics).count, 36)
    }

    func testMetricOrderIsStableRegardlessOfSetInsertionOrder() {
        let first = MenuBarSummaryFormatter.referenceText(enabledMetrics: [.quota, .cpu, .temperature])
        let second = MenuBarSummaryFormatter.referenceText(enabledMetrics: [.temperature, .quota, .cpu])
        XCTAssertEqual(first, second)
        XCTAssertEqual(first, "CPU 100% 999° AI 100%")
    }

    func testDisabledAndMissingMetricsProduceNoOrphanSeparators() {
        XCTAssertEqual(MenuBarSummaryFormatter.text(input: MenuBarSummaryInput(), enabledMetrics: [.cpu, .memory]), "")
        XCTAssertEqual(
            MenuBarSummaryFormatter.text(
                input: MenuBarSummaryInput(cpuFraction: 0.5, quotaRemainingPercent: 88),
                enabledMetrics: [.cpu, .network, .quota]
            ),
            "CPU 50% AI 88%"
        )
    }

    func testReferenceTextIsEmptyForZeroMetricsAndNonEmptyOtherwise() {
        XCTAssertEqual(MenuBarSummaryFormatter.referenceText(enabledMetrics: []), "")
        XCTAssertFalse(MenuBarSummaryFormatter.referenceText(enabledMetrics: [.cpu]).isEmpty)
    }
}
