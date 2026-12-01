import XCTest
@testable import DeckBarCore

final class MenuBarSummaryFormatterTests: XCTestCase {
    func testCPUUsesFixedWidthPercentField() {
        let metrics: Set<MenuBarMetric> = [.cpu]
        XCTAssertEqual(MenuBarSummaryFormatter.text(
            input: MenuBarSummaryInput(cpuFraction: 0.09),
            enabledMetrics: metrics
        ), "CPU  9%")
        XCTAssertEqual(MenuBarSummaryFormatter.text(
            input: MenuBarSummaryInput(cpuFraction: 0.98),
            enabledMetrics: metrics
        ), "CPU 98%")
        XCTAssertEqual(MenuBarSummaryFormatter.text(
            input: MenuBarSummaryInput(cpuFraction: 1),
            enabledMetrics: metrics
        ), "CPU100%")
    }

    func testNetworkUsesFixedWidthCompactRate() {
        XCTAssertEqual(MenuBarSummaryFormatter.fixedWidthNetworkRate(0), "  0B")
        XCTAssertEqual(MenuBarSummaryFormatter.fixedWidthNetworkRate(12_000), " 12K")
        XCTAssertEqual(MenuBarSummaryFormatter.fixedWidthNetworkRate(1_200_000), "1.2M")
        XCTAssertEqual(MenuBarSummaryFormatter.fixedWidthNetworkRate(999_999).count, 4)
    }

    func testFixedCharacterWidthDependsOnlyOnEnabledMetrics() {
        XCTAssertEqual(MenuBarSummaryFormatter.fixedCharacterWidth(enabledMetrics: [.cpu]), 7)
        XCTAssertEqual(MenuBarSummaryFormatter.fixedCharacterWidth(enabledMetrics: [.cpu, .network]), 13)
        XCTAssertEqual(MenuBarSummaryFormatter.fixedCharacterWidth(enabledMetrics: [.cpu, .network, .memory, .temperature, .quota]), 36)
    }

    func testRenderedTextWidthIsStableAcrossChangingValues() {
        let metrics: Set<MenuBarMetric> = [.cpu, .network, .memory, .temperature, .quota]
        let low = MenuBarSummaryFormatter.text(
            input: MenuBarSummaryInput(
                cpuFraction: 0.09,
                networkDownBytesPerSecond: 12_000,
                memoryFraction: 0.08,
                temperatureCelsius: 42,
                quotaRemainingPercent: 8
            ),
            enabledMetrics: metrics
        )
        let high = MenuBarSummaryFormatter.text(
            input: MenuBarSummaryInput(
                cpuFraction: 1,
                networkDownBytesPerSecond: 980_000_000,
                memoryFraction: 0.98,
                temperatureCelsius: 99,
                quotaRemainingPercent: 100
            ),
            enabledMetrics: metrics
        )
        XCTAssertEqual(low.count, MenuBarSummaryFormatter.fixedCharacterWidth(enabledMetrics: metrics))
        XCTAssertEqual(high.count, MenuBarSummaryFormatter.fixedCharacterWidth(enabledMetrics: metrics))
        XCTAssertEqual(low.count, high.count)
    }

    func testMetricOrderIsStableRegardlessOfSetInsertionOrder() {
        let first = MenuBarSummaryFormatter.referenceText(enabledMetrics: [.quota, .cpu, .temperature])
        let second = MenuBarSummaryFormatter.referenceText(enabledMetrics: [.temperature, .quota, .cpu])
        XCTAssertEqual(first, second)
        XCTAssertEqual(first, "CPU100% TMP100°C 🤖100%")
    }

    func testFixedPointWidthIsZeroMetricsSafeAndPositiveForMetrics() {
        XCTAssertEqual(MenuBarSummaryFormatter.fixedPointWidth(enabledMetrics: []), 34)
        XCTAssertGreaterThan(MenuBarSummaryFormatter.fixedPointWidth(enabledMetrics: [.cpu]), 34)
    }
}
