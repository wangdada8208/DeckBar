#if os(macOS)
import AppKit
import DeckBarCore
@testable import DeckBarMacOS
import SwiftUI
import XCTest

final class MacPresentationPropertyTests: XCTestCase, @unchecked Sendable {
    @MainActor
    func testFirstRunSetupStripVisibilityAndPermissionPresentations() {
        XCTAssertTrue(FirstRunSetupStrip.shouldDisplay(
            hasCompletedOnboarding: false,
            activeQuickPanel: .none,
            shouldShowUpdateBanner: false
        ))
        XCTAssertFalse(FirstRunSetupStrip.shouldDisplay(
            hasCompletedOnboarding: true,
            activeQuickPanel: .none,
            shouldShowUpdateBanner: false
        ))
        XCTAssertFalse(FirstRunSetupStrip.shouldDisplay(
            hasCompletedOnboarding: false,
            activeQuickPanel: .keepAwake,
            shouldShowUpdateBanner: false
        ))
        XCTAssertFalse(FirstRunSetupStrip.shouldDisplay(
            hasCompletedOnboarding: false,
            activeQuickPanel: .clamshell,
            shouldShowUpdateBanner: false
        ))
        XCTAssertFalse(FirstRunSetupStrip.shouldDisplay(
            hasCompletedOnboarding: false,
            activeQuickPanel: .none,
            shouldShowUpdateBanner: true
        ))

        let untrusted = FirstRunSetupStrip.accessibilityPresentation(isTrusted: false)
        XCTAssertFalse(untrusted.isSatisfied)
        XCTAssertEqual(untrusted.title, "辅助功能 · 前往授权")

        let trusted = FirstRunSetupStrip.accessibilityPresentation(isTrusted: true)
        XCTAssertTrue(trusted.isSatisfied)
        XCTAssertEqual(trusted.title, "辅助功能 · 已授权")

        let notInstalled = FirstRunSetupStrip.clamshellPresentation(status: .notInstalled)
        XCTAssertEqual(notInstalled.action, .installHelper)
        XCTAssertEqual(notInstalled.presentation.title, "合盖助手 · 安装助手")

        let needsApproval = FirstRunSetupStrip.clamshellPresentation(status: .needsApproval)
        XCTAssertEqual(needsApproval.action, .openLoginItems)
        XCTAssertEqual(needsApproval.presentation.title, "合盖助手 · 前往批准")

        let ready = FirstRunSetupStrip.clamshellPresentation(status: .ready)
        XCTAssertEqual(ready.action, .openLoginItems)
        XCTAssertTrue(ready.presentation.isSatisfied)
        XCTAssertEqual(ready.presentation.title, "合盖助手 · 已就绪")
    }

    // v0.4.0 b76ba0b and v0.8.0 e78f97e: symbols must resolve through the actual AppKit catalog.
    @MainActor
    func testGeneratedSymbolGroupsResolveUniquely() async {
        let names = DeckBarSymbols.all
        XCTAssertFalse(names.isEmpty)
        guard !names.isEmpty else { return }
        var resolution: [String: Bool] = [:]
        assertProperty(generator: { $0.array(1...10) { $0.int(0...(names.count - 1)) } },
                       shrink: PropertyShrink.array) { indices in
            let unique = Set(indices)
            let selected = unique.sorted().map { names[$0] }
            return Set(selected).count == unique.count
                && selected.allSatisfy { name in
                    if let exists = resolution[name] { return exists }
                    let exists = NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
                    resolution[name] = exists
                    return exists
                }
        }
    }

    // v0.2.0 4c9c7c5, v0.4.0 b76ba0b/1c28959, v0.6.0 a062ea9/540b56d/2fca1ac:
    // variable text cannot change pinned geometry, and equal frames should not mark the view for drawing.
    @MainActor
    func testStatusModulesKeepGeometryAndSkipEqualRedraws() async {
        _ = NSApplication.shared
        assertProperty(generator: { ($0.int(0...31), $0.bool(), $0.edgeDouble(-1e100...1e100), $0.next()) }, shrink: { input in
            PropertyShrink.int(input.0).map { ($0, input.1, input.2, input.3) }
                + PropertyShrink.double(input.2).map { (input.0, input.1, $0, input.3) }
        }) { mask, icon, quota, bytes in
            let metrics = Set(MenuBarMetric.allCases.enumerated().compactMap { index, metric in
                mask & (1 << index) == 0 ? nil : metric
            })
            let status = MenuBarStatusView(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
            let before = MenuBarVisualSnapshot(metrics: metrics, telemetry: nil, quotaRemaining: nil, showsIcon: icon)
            let sample = SystemSnapshot(timestamp: Date(timeIntervalSince1970: 0), cpuTotal: 0,
                                        cpuPerformanceCores: nil, cpuEfficiencyCores: nil,
                                        memoryUsedBytes: bytes, memoryTotalBytes: bytes, memoryPressure: .normal,
                                        diskFreeBytes: 0, diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0,
                                        cpuTempCelsius: quota, fanRpm: [], systemPowerWatts: nil,
                                        netDownBytesPerSec: bytes, netUpBytesPerSec: bytes)
            let after = MenuBarVisualSnapshot(metrics: metrics, telemetry: sample, quotaRemaining: quota, showsIcon: icon)
            guard status.apply(before) else { return false }
            let width = status.preferredWidth
            let frames = status.moduleFrames.map(\.rect)
            _ = status.apply(after)
            status.needsDisplay = false
            let unchanged = !status.apply(after) && !status.needsDisplay
            let visible = NSRect(x: 0, y: 0, width: width, height: 24)
            return unchanged && width <= 240 && width == status.preferredWidth
                && status.moduleFrames.map(\.metric) == MenuBarMetric.allCases.filter(metrics.contains)
                && frames == status.moduleFrames.map(\.rect) && frames.allSatisfy { visible.contains($0) }
        }
    }

    // v0.4.0 4b4f0ac/3376bb7/f7fa93d and v0.6.0 a062ea9:
    // glass rendering and page transitions must preserve the main popover footprint in either appearance.
    @MainActor
    func testMainPopoverPagesKeepFixedSizeInBothAppearances() async {
        _ = NSApplication.shared
        let tabs = DeckBarPopoverTabKind.allCases
        let hub = AgentQuotaHub(providers: [])
        let model = DeckBarAppModel(
            coordinator: DeckBarCoordinator(
                displayBackend: MockDisplayBackend(displays: []),
                telemetryBackend: MockTelemetryBackend(snapshot: SystemSnapshot(
                    timestamp: Date(timeIntervalSince1970: 0), cpuTotal: 0, cpuPerformanceCores: nil, cpuEfficiencyCores: nil,
                    memoryUsedBytes: 0, memoryTotalBytes: 0, memoryPressure: .normal, diskFreeBytes: 0, diskReadBytesPerSec: 0,
                    diskWriteBytesPerSec: 0, cpuTempCelsius: nil, fanRpm: [], systemPowerWatts: nil,
                    netDownBytesPerSec: 0, netUpBytesPerSec: 0
                )), powerBackend: MockPowerBackend(battery: .init(percentage: nil, isCharging: false, isOnACPower: true)),
                agentQuotaHub: hub
            ),
            agentQuotaHub: hub,
            quotaNotifier: PropertyQuotaNotifier()
        )
        var measurements: [Int: NSSize] = [:]
        assertProperty(generator: { $0.array(1...8) { $0.int(0...(tabs.count * 2 - 1)) } },
                       shrink: PropertyShrink.array) { pages in
            try pages.allSatisfy { page in
                let tab = tabs[page / 2]
                let dark = page.isMultiple(of: 2)
                if measurements[page] == nil {
                    let root = DeckBarPopoverView(model: model, initialSurface: .main, initialTab: tab, initialQuickPanel: .none) { _ in }
                        .environment(\.colorScheme, dark ? .dark : .light)
                    let view = NSHostingView(rootView: root)
                    view.appearance = try XCTUnwrap(NSAppearance(named: dark ? .darkAqua : .aqua))
                    view.layoutSubtreeIfNeeded()
                    measurements[page] = view.fittingSize
                }
                return measurements[page] == NSSize(width: 396, height: 452)
                    && !tab.title.unicodeScalars.contains { $0.properties.isEmojiPresentation }
                    && NSImage(systemSymbolName: tab.systemImage, accessibilityDescription: nil) != nil
            }
        }
    }
}

private struct PropertyQuotaNotifier: QuotaAlertSending {
    func send(_ alert: QuotaAlert) async -> Bool { false }
}
#endif
