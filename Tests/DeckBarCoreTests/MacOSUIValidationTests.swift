#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import DeckBarCore
@testable import DeckBarMacOS

private struct UITestQuotaNotifier: QuotaAlertSending {
    func send(_ alert: QuotaAlert) async -> Bool { false }
}

@MainActor
private func makeUIModel() -> DeckBarAppModel {
    let quotaHub = AgentQuotaHub(providers: [])
    let sample = SystemSnapshot(
        timestamp: Date(),
        cpuTotal: 1,
        cpuPerformanceCores: nil,
        cpuEfficiencyCores: nil,
        memoryUsedBytes: 1,
        memoryTotalBytes: 1,
        memoryPressure: .normal,
        diskFreeBytes: 0,
        diskReadBytesPerSec: 0,
        diskWriteBytesPerSec: 0,
        cpuTempCelsius: 99,
        fanRpm: [],
        systemPowerWatts: nil,
        netDownBytesPerSec: 999_000_000,
        netUpBytesPerSec: 0
    )
    return DeckBarAppModel(
        coordinator: DeckBarCoordinator(
            displayBackend: MockDisplayBackend(displays: []),
            telemetryBackend: MockTelemetryBackend(snapshot: sample),
            powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
            agentQuotaHub: quotaHub
        ),
        agentQuotaHub: quotaHub,
        quotaNotifier: UITestQuotaNotifier()
    )
}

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

    @MainActor
    func testFiveMetricsFitOnSingleLineOfRealStatusBarButton() async throws {
        _ = NSApplication.shared
        let model = makeUIModel()
        model.showsMenuBarSummary = true
        model.menuBarShowsCPU = true
        model.menuBarShowsNetwork = true
        model.menuBarShowsMemory = true
        model.menuBarShowsTemperature = true
        model.menuBarShowsQuota = true

        let controller = MenuBarController(model: model)
        let item = controller.statusItem
        defer { NSStatusBar.system.removeStatusItem(item) }
        let button = try XCTUnwrap(item.button)
        let cell = try XCTUnwrap(button.cell)
        let image = try XCTUnwrap(button.image)
        let reference = MenuBarSummaryFormatter.referenceText(enabledMetrics: model.enabledMenuBarMetrics)
        button.attributedTitle = NSAttributedString(string: reference, attributes: MenuBarWidthMeasurement.titleAttributes())

        XCTAssertTrue(cell.usesSingleLineMode)
        XCTAssertFalse(cell.wraps)
        XCTAssertEqual(cell.lineBreakMode, .byClipping)
        XCTAssertEqual(button.imagePosition, .imageLeft)
        XCTAssertEqual(model.enabledMenuBarMetrics.count, 5)
        let requiredWidth = button.attributedTitle.size().width
            + image.size.width
            + MenuBarWidthMeasurement.imageTitleSpacing
            + MenuBarWidthMeasurement.horizontalPadding
        print("Five-metric status item: required=\(requiredWidth) pt, allocated=\(item.length) pt")
        XCTAssertLessThanOrEqual(requiredWidth, item.length)
        XCTAssertLessThan(item.length, 320)

        let shown = Notification(name: NSPopover.willShowNotification)
        let closed = Notification(name: NSPopover.didCloseNotification)
        let originalLength = item.length
        controller.popoverWillShow(shown)
        model.menuBarShowsCPU = false
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(item.length, originalLength)
        controller.popoverDidClose(closed)
        XCTAssertLessThan(item.length, originalLength)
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

final class PopoverFittingSizeTests: XCTestCase {
    @MainActor
    func testDarkAquaPopoverFitsEachPage() async throws {
        try await assertPopoverFitsEachPage(appearance: .darkAqua, colorScheme: .dark)
    }

    @MainActor
    func testAquaPopoverFitsEachPage() async throws {
        try await assertPopoverFitsEachPage(appearance: .aqua, colorScheme: .light)
    }

    @MainActor
    private func assertPopoverFitsEachPage(appearance: NSAppearance.Name, colorScheme: ColorScheme) async throws {
        _ = NSApplication.shared
        let model = makeUIModel()
        let pages: [(DeckBarPopoverSurfaceKind, DeckBarPopoverTabKind, ClosedRange<CGFloat>)] = [
            (.main, .display, 420...475),
            (.main, .system, 270...325),
            (.main, .ports, 410...465),
            (.main, .quota, 350...415),
            (.settings, .display, 520...520)
        ]

        for (surface, tab, heightRange) in pages {
            var preferredHeight: CGFloat = 0
            var measuredHeights: [PopoverHeightRegion: CGFloat] = [:]
            let root = DeckBarPopoverView(model: model, initialSurface: surface, initialTab: tab) {
                preferredHeight = $0
            }
            .environment(\.colorScheme, colorScheme)
            .onPreferenceChange(PopoverRegionHeightKey.self) { measuredHeights = $0 }
            let hosting = NSHostingView(rootView: root)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: DeckBarTheme.windowWidth, height: DeckBarTheme.defaultWindowHeight),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.appearance = try XCTUnwrap(NSAppearance(named: appearance))
            window.contentView = hosting
            defer { window.close() }

            // Wait for SwiftUI to deliver the intrinsic heights and lay out the resized root.
            for _ in 0..<50 {
                hosting.layoutSubtreeIfNeeded()
                let size = hosting.fittingSize
                if heightRange.contains(size.height), abs(size.height - preferredHeight) <= 1, measuredHeights.count == 2 {
                    break
                }
                try await Task.sleep(for: .milliseconds(20))
            }

            let size = hosting.fittingSize
            let page = "\(appearance.rawValue) \(surface)/\(tab)"
            print("Popover fitting size \(page): \(size.width) × \(size.height) pt (preferred \(preferredHeight) pt)")
            XCTAssertEqual(size.width, DeckBarTheme.windowWidth, accuracy: 1, page)
            XCTAssertTrue(heightRange.contains(size.height), "\(page) height \(size.height) outside \(heightRange)")
            XCTAssertEqual(size.height, preferredHeight, accuracy: 1, page)
            let chrome = try XCTUnwrap(measuredHeights[.chrome], page)
            let content = try XCTUnwrap(measuredHeights[.content], page)
            let naturalHeight = chrome + content + DeckBarTheme.cardSpacing + 2 * DeckBarTheme.outerPadding
            XCTAssertEqual(size.height, min(520, naturalHeight.rounded(.up)), accuracy: 1, page)
            if surface == .settings {
                XCTAssertGreaterThan(naturalHeight, size.height, page)
            }
        }
    }
}
#endif
