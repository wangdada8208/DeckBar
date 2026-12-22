#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import DeckBarCore
@testable import DeckBarMacOS

private struct UITestQuotaNotifier: QuotaAlertSending {
    func send(_ alert: QuotaAlert) async -> Bool { false }
}

private let uiTestTelemetry = SystemSnapshot(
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

@MainActor
private func makeUIModel(isGateEnforced: Bool = false) -> DeckBarAppModel {
    let quotaHub = AgentQuotaHub(providers: [])
    let tempStore = LicenseKeyFileStore(
        fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("DeckBarUITest-\(UUID().uuidString)/license.key")
    )
    let licenseController = MacLicenseController(store: tempStore, isGateEnforced: isGateEnforced)
    return DeckBarAppModel(
        coordinator: DeckBarCoordinator(
            displayBackend: MockDisplayBackend(displays: []),
            telemetryBackend: MockTelemetryBackend(snapshot: uiTestTelemetry),
            powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
            agentQuotaHub: quotaHub
        ),
        agentQuotaHub: quotaHub,
        quotaNotifier: UITestQuotaNotifier(),
        licenseController: licenseController
    )
}

final class SFSymbolValidationTests: XCTestCase {
    func testAirPodsSymbolIsIncludedInValidation() {
        XCTAssertTrue(DeckBarSymbols.all.contains(DeckBarSymbols.airpodsPro))
    }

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

    func testSystemMetricCategorySymbolsAreIncludedInValidation() {
        for category in SystemMetricCategory.allCases {
            XCTAssertTrue(DeckBarSymbols.all.contains(category.symbolName), "Missing category symbol \(category.symbolName)")
            XCTAssertNotNil(NSImage(systemSymbolName: category.symbolName, accessibilityDescription: nil))
        }
    }

    @MainActor
    func testDiskImageSymbolRendersVisiblePixels() throws {
        let symbol = try XCTUnwrap(NSImage(systemSymbolName: DeckBarSymbols.diskImage, accessibilityDescription: nil))
        let rendered = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
            symbol.draw(in: rect)
            return true
        }
        let data = try XCTUnwrap(rendered.tiffRepresentation)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: data))
        let hasVisiblePixel = (0..<bitmap.pixelsHigh).contains { y in
            (0..<bitmap.pixelsWide).contains { x in
                (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0
            }
        }
        XCTAssertTrue(hasVisiblePixel)
    }
}

final class AppModelLifecycleTests: XCTestCase {
    @MainActor
    func testPublishStateAppliesNewRevisionAndTracksIt() async throws {
        // B8: `stateRevision` only advances on `state.didSet`; a fresh
        // coordinator with empty initial state sits at revision 0 and
        // the async `start()` display load races publishState, making
        // the >0 assertion flaky-by-construction. Seed deterministically
        // BEFORE start (seedDisplays assigns state -> didSet -> rev 1).
        // `model.coordinator` is private, so build the coordinator here.
        let quotaHub = AgentQuotaHub(providers: [])
        let coordinator = DeckBarCoordinator(
            displayBackend: MockDisplayBackend(displays: []),
            telemetryBackend: MockTelemetryBackend(snapshot: uiTestTelemetry),
            powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
            agentQuotaHub: quotaHub
        )
        await coordinator.seedDisplays([
            DisplayItem(id: DisplayID(7), name: "Built-in", isBuiltIn: true, isOnline: true,
                        controlMode: .appleNative, brightness: NormalizedLevel(0.3), volume: nil)
        ])
        let model = DeckBarAppModel(
            coordinator: coordinator,
            agentQuotaHub: quotaHub,
            quotaNotifier: UITestQuotaNotifier()
        )
        model.start()
        defer { model.stop() }
        await model.publishState()
        let applied = model.lastAppliedRevision
        XCTAssertGreaterThan(applied, 0)
        // Publishing again without an intervening mutation is a no-op for the
        // revision counter (still monotonic, never rolls back).
        await model.publishState()
        XCTAssertGreaterThanOrEqual(model.lastAppliedRevision, applied)
    }

    @MainActor
    func testStartStopIsIdempotentAndPublishIsGuardedAfterStop() async {
        let model = makeUIModel()
        model.start()
        model.start()
        model.stop()
        model.stop()
        let applied = model.lastAppliedRevision
        await model.publishState()
        XCTAssertEqual(model.lastAppliedRevision, applied)
    }

    @MainActor
    func testPrepareForTerminationCompletesCleanup() async {
        let model = makeUIModel()
        model.start()
        let cleaned = await model.prepareForTermination()
        XCTAssertTrue(cleaned)
        // After termination prep the model is stopped: publishes are no-ops.
        let applied = model.lastAppliedRevision
        await model.publishState()
        XCTAssertEqual(model.lastAppliedRevision, applied)
    }
}

final class MacAppVersionInfoTests: XCTestCase {
    func testSwiftPackageVersionFallbackMatchesRelease() {
        XCTAssertEqual(MacAppVersionInfo.shortVersion, "0.12.0")
        XCTAssertEqual(MacAppVersionInfo.buildNumber, "13")
        XCTAssertEqual(MacAppVersionInfo.semanticVersion, SemanticVersion(major: 0, minor: 12, patch: 0))
    }
}

final class MenuBarStatusViewTests: XCTestCase {
    @MainActor
    func testRealStatusItemPinsModuleWidthsWhilePopoverIsOpen() async throws {
        _ = NSApplication.shared
        let model = makeUIModel()
        model.showsMenuBarSummary = true
        model.enabledMenuBarMetrics = Set(MenuBarMetric.allCases)

        let controller = MenuBarController(model: model)
        let item = controller.statusItem
        defer { NSStatusBar.system.removeStatusItem(item) }
        let button = try XCTUnwrap(item.button)
        let status = try XCTUnwrap(button.subviews.compactMap { $0 as? MenuBarStatusView }.first)
        XCTAssertEqual(status.moduleFrames.count, 5)
        XCTAssertEqual(item.length, status.preferredWidth)
        XCTAssertLessThanOrEqual(item.length, 240)

        let shown = Notification(name: NSPopover.willShowNotification)
        let closed = Notification(name: NSPopover.didCloseNotification)
        let originalLength = item.length
        // Regression: pinning happens before `show`, so a metric change in
        // the same click dispatch (before willShow) must not resize the item.
        controller.pinModulesBeforeShow()
        model.setMenuBarItem(.cpu, enabled: false)
        XCTAssertEqual(item.length, originalLength)
        // Restore the metric, then exercise the delegate path as before.
        model.setMenuBarItem(.cpu, enabled: true)
        XCTAssertEqual(item.length, originalLength)
        controller.popoverWillShow(shown)
        model.setMenuBarItem(.cpu, enabled: false)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(item.length, originalLength)
        controller.popoverDidClose(closed)
        XCTAssertLessThan(item.length, originalLength)
    }

    @MainActor
    func testRetinaModulesFitAndRenderInAquaAndDarkAqua() throws {
        _ = NSApplication.shared
        let cases: [Set<MenuBarMetric>] = [[.cpu], [.cpu, .network, .quota], Set(MenuBarMetric.allCases)]
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            for metrics in cases {
                let sample = MenuBarVisualSnapshot(
                    metrics: metrics, telemetry: uiTestTelemetry, quotaRemaining: 100, showsIcon: metrics.count == 5
                )
                let view = MenuBarStatusView(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
                view.appearance = try XCTUnwrap(NSAppearance(named: appearance))
                XCTAssertTrue(view.apply(sample))
                view.setFrameSize(NSSize(width: view.preferredWidth, height: 24))
                XCTAssertLessThanOrEqual(view.preferredWidth, 240)
                XCTAssertEqual(view.moduleFrames.count, metrics.count)
                for (_, frame) in view.moduleFrames {
                    XCTAssertTrue(view.bounds.contains(frame))
                }
                view.needsDisplay = false
                XCTAssertFalse(view.apply(sample))
                XCTAssertFalse(view.needsDisplay)
                let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                let alphas = (0..<bitmap.pixelsHigh).contains { y in
                    (0..<bitmap.pixelsWide).contains { x in
                        (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0
                    }
                }
                XCTAssertTrue(alphas, "Empty render in \(appearance.rawValue) for \(metrics)")
                print("Status view \(appearance.rawValue): \(metrics.count) modules, \(view.preferredWidth) pt")
            }
        }
    }
}

final class PopoverFittingSizeTests: XCTestCase {
    @MainActor
    func testRoutingCardFitsAllModesAndPersistsWithoutStartingHAL() throws {
        let suite = "DeckBar.routing.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = MacAirPodsHighStereoController(defaults: defaults)
        XCTAssertEqual(controller.routingMode, .followSystem)
        for scheme in [ColorScheme.light, .dark] {
            var baseline: CGFloat?
            for mode in MicrophoneInputRoutingMode.allCases {
                controller.setRoutingMode(mode)
                let restored = MacAirPodsHighStereoController(defaults: defaults)
                XCTAssertEqual(restored.routingMode, mode)
                XCTAssertEqual(restored.microphonePermission, .inactive)
                let card = AirPodsHighStereoCard(controller: restored)
                    .environment(\.colorScheme, scheme)
                    .fixedSize(horizontal: true, vertical: true)
                let size = NSHostingView(rootView: card).fittingSize
                XCTAssertLessThanOrEqual(size.width, DeckBarTheme.windowWidth - 32)
                XCTAssertGreaterThan(size.height, 0)
                XCTAssertEqual(size.height, baseline ?? size.height, accuracy: 0.5)
                baseline = size.height
            }
        }
    }

    @MainActor
    func testDarkAquaPopoverFitsEachPage() async throws {
        try await assertPopoverFitsEachPage(appearance: .darkAqua, colorScheme: .dark, isGateEnforced: false)
    }

    @MainActor
    func testAquaPopoverFitsEachPage() async throws {
        try await assertPopoverFitsEachPage(appearance: .aqua, colorScheme: .light, isGateEnforced: false)
    }

    @MainActor
    func testFreeTierDarkAquaPopoverFitsEachPage() async throws {
        try await assertPopoverFitsEachPage(appearance: .darkAqua, colorScheme: .dark, isGateEnforced: true)
    }

    @MainActor
    func testFreeTierAquaPopoverFitsEachPage() async throws {
        try await assertPopoverFitsEachPage(appearance: .aqua, colorScheme: .light, isGateEnforced: true)
    }

    @MainActor
    private func assertPopoverFitsEachPage(appearance: NSAppearance.Name, colorScheme: ColorScheme, isGateEnforced: Bool) async throws {
        _ = NSApplication.shared
        let model = makeUIModel(isGateEnforced: isGateEnforced)
        let sampleEntries: [ProcessUsageEntry] = (1...12).map { (index: Int) -> ProcessUsageEntry in
            let descending = Double(13 - index)
            return ProcessUsageEntry(
                pid: Int32(2000 + index),
                name: "VeryLongProcessApplicationNameExample Helper (Renderer) #\(index)",
                bundleIdentifier: "com.example.app\(index)",
                cpuPercent: Double(80 - index * 4),
                memoryBytes: UInt64(13 - index) * 250_000_000,
                diskReadBytesPerSec: descending * 2_400_000,
                diskWriteBytesPerSec: descending * 650_000,
                networkDownBytesPerSec: descending * 85_000,
                networkUpBytesPerSec: descending * 14_000,
                isCurrentUserOwned: index > 2
            )
        }
        model.processDrilldown.seedForTesting(
            snapshot: ProcessResourceSnapshot(
                timestamp: Date(),
                entries: sampleEntries,
                hasRateBaseline: true,
                networkStatus: .ready,
                isPartialVisibility: true,
                logicalCPUCount: 8
            )
        )
        let pages: [(DeckBarPopoverSurfaceKind, DeckBarPopoverTabKind, DeckBarQuickPanelKind, ClosedRange<CGFloat>)] =
            DeckBarPopoverTabKind.allCases.map { (.main, $0, .none, 452...452) }
            + SystemMetricCategory.allCases.map { (.processDrilldown($0), .system, .none, 452...452) }
            + [
                (.main, .display, .keepAwake, 453...520),
                (.main, .quota, .clamshell, 453...520),
                (.settings, .display, .none, 520...520),
                (.onboarding, .display, .none, 500...500)
            ]

        for (surface, tab, panel, heightRange) in pages {
            var preferredHeight: CGFloat = 0
            let root = DeckBarPopoverView(model: model, initialSurface: surface, initialTab: tab, initialQuickPanel: panel) {
                preferredHeight = $0
            }
            .environment(\.colorScheme, colorScheme)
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

            for _ in 0..<50 {
                hosting.layoutSubtreeIfNeeded()
                let size = hosting.fittingSize
                if heightRange.contains(size.height), abs(size.height - preferredHeight) <= 0.5 { break }
                try await Task.sleep(for: .milliseconds(20))
            }

            let size = hosting.fittingSize
            let page = "\(appearance.rawValue) \(surface)/\(tab)/\(panel)"
            print("Popover fitting size \(page): \(size.width) × \(size.height) pt (preferred \(preferredHeight) pt)")
            XCTAssertEqual(size.width, DeckBarTheme.windowWidth, accuracy: 0.5, page)
            XCTAssertTrue(heightRange.contains(size.height), "\(page) height \(size.height) outside \(heightRange)")
            XCTAssertEqual(size.height, preferredHeight, accuracy: 0.5, page)
        }
    }
}

private actor UITestUpdateNetworkBackend: UpdateNetworkBackend {
    private(set) var downloadCount = 0
    private let releaseData: Data
    private let archiveURL: URL

    init(version: String = "9.9.9") {
        let sha = String(repeating: "a", count: 64)
        self.archiveURL = FileManager.default.temporaryDirectory.appendingPathComponent("uitest-update.zip")
        let payload: [String: Any] = [
            "version": version,
            "build": 99,
            "publishedAt": "2026-12-19T00:00:00Z",
            "releaseNotes": "Test update",
            "arm64": [
                "zipUrl": "https://example.com/DeckBar-v\(version)-arm64.zip",
                "sha256": sha,
                "size": 1024
            ],
            "x86_64": [
                "zipUrl": "https://example.com/DeckBar-v\(version)-x86_64.zip",
                "sha256": sha,
                "size": 1024
            ]
        ]
        self.releaseData = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
    }

    func fetchLatestRelease(config: AppUpdateConfig, authentication: UpdateAuthentication) async throws -> UpdateHTTPResponse {
        UpdateHTTPResponse(statusCode: 200, data: releaseData)
    }

    func downloadAssetData(_ asset: ReleaseAsset, authentication: UpdateAuthentication) async throws -> Data {
        Data()
    }

    func downloadAssetToFile(
        _ asset: ReleaseAsset,
        authentication: UpdateAuthentication,
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws -> URL {
        downloadCount += 1
        throw UpdateFailure.downloadFailed
    }
}

private actor UITestUpdateInstallerBackend: UpdateInstallerBackend {
    func verifyAndStage(update: AvailableUpdate, archiveURL: URL, expectedSHA256: String) async throws -> UpdateStagedInstallation {
        UpdateStagedInstallation(
            version: update.version,
            archiveURL: archiveURL,
            stagingDirectoryURL: archiveURL.deletingLastPathComponent(),
            stagedAppURL: archiveURL.deletingLastPathComponent().appendingPathComponent("DeckBar.app")
        )
    }

    func scheduleInstallation(of stagedInstallation: UpdateStagedInstallation) async throws {}
}

private actor UITestUpdateAuthProvider: UpdateAuthProvider {
    var shouldFailSave = false
    private var auth = UpdateAuthentication.none

    func setShouldFailSave(_ value: Bool) {
        shouldFailSave = value
    }

    func authentication() async -> UpdateAuthentication { auth }

    func saveToken(_ token: String) async throws {
        if shouldFailSave {
            throw UpdateFailure.tokenFileSaveFailed
        }
        auth = UpdateAuthentication(token: token, source: .fileToken)
    }

    func clearToken() async throws {
        auth = .none
    }
}

final class AppModelUpdateBannerTests: XCTestCase {
    @MainActor
    func testSaveGitHubTokenReturnsFalseOnFailureAndTrueOnSuccess() async {
        let auth = UITestUpdateAuthProvider()
        await auth.setShouldFailSave(true)
        let service = AppUpdaterService(
            currentVersion: SemanticVersion(major: 0, minor: 1, patch: 0),
            architecture: "arm64",
            networkBackend: UITestUpdateNetworkBackend(),
            installerBackend: UITestUpdateInstallerBackend(),
            authProvider: auth
        )
        let quotaHub = AgentQuotaHub(providers: [])
        let model = DeckBarAppModel(
            coordinator: DeckBarCoordinator(
                displayBackend: MockDisplayBackend(displays: []),
                telemetryBackend: MockTelemetryBackend(snapshot: uiTestTelemetry),
                powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
                agentQuotaHub: quotaHub
            ),
            agentQuotaHub: quotaHub,
            quotaNotifier: UITestQuotaNotifier(),
            updateService: service
        )

        let failedSave = await model.saveGitHubToken("ghp_secret_123")
        XCTAssertFalse(failedSave)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.errorMessage?.contains("ghp_secret_123") ?? false)

        await auth.setShouldFailSave(false)
        let succeededSave = await model.saveGitHubToken("ghp_secret_123")
        XCTAssertTrue(succeededSave)
        XCTAssertEqual(model.updateAuthSource, .fileToken)
    }

    @MainActor
    func testFailedUpdateBannerStaysVisibleUntilDismissedAndCanRetry() async throws {
        let network = UITestUpdateNetworkBackend()
        let service = AppUpdaterService(
            currentVersion: SemanticVersion(major: 0, minor: 1, patch: 0),
            architecture: "arm64",
            networkBackend: network,
            installerBackend: UITestUpdateInstallerBackend(),
            authProvider: UITestUpdateAuthProvider()
        )
        let quotaHub = AgentQuotaHub(providers: [])
        let model = DeckBarAppModel(
            coordinator: DeckBarCoordinator(
                displayBackend: MockDisplayBackend(displays: []),
                telemetryBackend: MockTelemetryBackend(snapshot: uiTestTelemetry),
                powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
                agentQuotaHub: quotaHub
            ),
            agentQuotaHub: quotaHub,
            quotaNotifier: UITestQuotaNotifier(),
            updateService: service
        )
        model.start()
        defer { model.stop() }

        model.checkForUpdates(manual: true)
        for _ in 0..<40 {
            if case .available = model.updateState { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        guard case .available = model.updateState else {
            XCTFail("Expected available update state, got \(model.updateState)")
            return
        }

        model.installAvailableUpdate()
        if case .preparing = model.updateState {
            XCTAssertTrue(model.shouldShowUpdateBanner)
        } else {
            XCTFail("Expected immediate .preparing state on installAvailableUpdate()")
        }

        for _ in 0..<40 {
            if case .failed = model.updateState { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        guard case .failed = model.updateState else {
            XCTFail("Expected failed update state, got \(model.updateState)")
            return
        }
        XCTAssertTrue(model.shouldShowUpdateBanner)

        model.dismissUpdateBanner()
        XCTAssertFalse(model.shouldShowUpdateBanner)

        model.retryLastUpdate()
        XCTAssertTrue(model.shouldShowUpdateBanner)
        if case .preparing = model.updateState {
            // Immediate transition to .preparing verified
        } else {
            XCTFail("Expected immediate .preparing state on retryLastUpdate()")
        }

        for _ in 0..<40 {
            if await network.downloadCount >= 2, case .failed = model.updateState { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let retries = await network.downloadCount
        XCTAssertEqual(retries, 2)
        XCTAssertTrue(model.shouldShowUpdateBanner)
    }
}

@MainActor
private final class TabBodyTracker {
    private(set) var counts: [DeckBarPopoverTabKind: Int] = [:]

    func record(_ tab: DeckBarPopoverTabKind) {
        counts[tab, default: 0] += 1
    }

    func count(for tab: DeckBarPopoverTabKind) -> Int {
        counts[tab, default: 0]
    }
}

private struct ObservedTabProbeView: View {
    let tab: DeckBarPopoverTabKind
    let model: DeckBarAppModel
    let tracker: TabBodyTracker

    var body: some View {
        let _ = observeTabDependencies()
        Color.clear
    }

    private func observeTabDependencies() {
        tracker.record(tab)
        switch tab {
        case .display:
            _ = model.displays.cards
        case .peripherals:
            _ = model.externalVolumes
        case .clipboard:
            _ = model.visibleClipboardEntries
            _ = model.clipboardSearchText
        case .system:
            _ = model.telemetry.snapshot
            _ = model.telemetry.cpuHistory
            _ = model.telemetry.networkDownHistory
        case .quota:
            _ = model.agentQuotaSnapshots
            _ = model.showUninstalledAgentQuotas
        }
    }
}

final class PopoverActiveTabMountingTests: XCTestCase {
    @MainActor
    func testHiddenPopoverTabsDoNotMountOrInvalidateWhileClosedAndInactive() async throws {
        _ = NSApplication.shared
        let quotaHub = AgentQuotaHub(providers: [])
        let telemetryBackend = MockTelemetryBackend(snapshot: makeTelemetrySample(index: 1, cpu: 0.25, netDown: 100))
        let coordinator = DeckBarCoordinator(
            displayBackend: MockDisplayBackend(displays: []),
            telemetryBackend: telemetryBackend,
            powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
            agentQuotaHub: quotaHub
        )
        let model = DeckBarAppModel(
            coordinator: coordinator,
            agentQuotaHub: quotaHub,
            quotaNotifier: UITestQuotaNotifier()
        )
        model.showsMenuBarSummary = false
        model.start()
        defer { model.stop() }

        let tracker = TabBodyTracker()
        let root = DeckBarPopoverView(
            model: model,
            initialSurface: .main,
            initialTab: .display,
            tabContentBuilder: { tab in
                AnyView(ObservedTabProbeView(tab: tab, model: model, tracker: tracker))
            }
        )
        let hosting = NSHostingView(rootView: root)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: DeckBarTheme.windowWidth, height: DeckBarTheme.defaultWindowHeight),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer { window.close() }

        func pumpLayout(until condition: () -> Bool = { false }) async throws {
            for _ in 0..<20 {
                hosting.layoutSubtreeIfNeeded()
                if condition() { break }
                try await Task.sleep(for: .milliseconds(20))
            }
        }

        // 1. Popover closed: telemetry updates accumulate history without mounting any tab views.
        await coordinator.refreshTelemetry()
        await model.publishState()
        await telemetryBackend.setSnapshot(makeTelemetrySample(index: 2, cpu: 0.45, netDown: 200))
        await coordinator.refreshTelemetry()
        await model.publishState()
        try await pumpLayout()

        for tab in DeckBarPopoverTabKind.allCases {
            XCTAssertEqual(tracker.count(for: tab), 0, "Tab \(tab) must not evaluate while popover is closed")
        }
        XCTAssertEqual(model.telemetry.cpuHistory.count, 2)
        XCTAssertEqual(model.telemetry.networkDownHistory.count, 2)

        // 2. Popover open on Display: only Display mounts; telemetry ticks do not evaluate System.
        model.setPopoverVisible(true)
        try await pumpLayout { tracker.count(for: .display) > 0 }
        XCTAssertGreaterThan(tracker.count(for: .display), 0)
        for tab in DeckBarPopoverTabKind.allCases where tab != .display {
            XCTAssertEqual(tracker.count(for: tab), 0, "Inactive tab \(tab) must not evaluate while Display is selected")
        }

        await telemetryBackend.setSnapshot(makeTelemetrySample(index: 3, cpu: 0.65, netDown: 300))
        await coordinator.refreshTelemetry()
        await model.publishState()
        try await pumpLayout()
        XCTAssertEqual(tracker.count(for: .system), 0, "System tab must not evaluate while Display is active")
        XCTAssertEqual(model.telemetry.cpuHistory.count, 3)

        // 3. Hotkey switches to Clipboard: only Clipboard mounts next; other tabs remain unmounted.
        model.handleClipboardHotKeyTriggered()
        try await pumpLayout { tracker.count(for: .clipboard) > 0 }
        XCTAssertGreaterThan(tracker.count(for: .clipboard), 0)
        for tab in [DeckBarPopoverTabKind.peripherals, .system, .quota] {
            XCTAssertEqual(tracker.count(for: tab), 0, "Unselected tab \(tab) must remain unmounted")
        }

        // 4. Popover closes again: active tab unmounts and subsequent telemetry causes zero evaluations.
        model.setPopoverVisible(false)
        try await pumpLayout()
        let countsAfterClose = tracker.counts

        await telemetryBackend.setSnapshot(makeTelemetrySample(index: 4, cpu: 0.85, netDown: 400))
        await coordinator.refreshTelemetry()
        await model.publishState()
        try await pumpLayout()

        for tab in DeckBarPopoverTabKind.allCases {
            XCTAssertEqual(
                tracker.count(for: tab),
                countsAfterClose[tab, default: 0],
                "Tab \(tab) must not evaluate after popover closes"
            )
        }
        XCTAssertEqual(model.telemetry.cpuHistory.count, 4)
    }

    @MainActor
    func testClipboardHotKeyFocusRequestIsConsumedOnce() {
        let model = makeUIModel()
        var didRequestOpen = false
        model.onRequestOpenPopover = { didRequestOpen = true }

        XCTAssertFalse(model.consumeClipboardSearchFocusRequest())

        model.handleClipboardHotKeyTriggered()
        XCTAssertTrue(didRequestOpen)
        XCTAssertEqual(model.requestedTab, .clipboard)
        XCTAssertTrue(model.consumeClipboardSearchFocusRequest())
        XCTAssertFalse(model.consumeClipboardSearchFocusRequest())

        model.handleClipboardHotKeyTriggered()
        XCTAssertTrue(model.consumeClipboardSearchFocusRequest())
        XCTAssertFalse(model.consumeClipboardSearchFocusRequest())
    }

    @MainActor
    func testHoistedTabStatePersistsAcrossPopoverCloseAndReopen() {
        let model = makeUIModel()
        model.setPopoverVisible(true)
        model.clipboardSearchText = "invoice"
        model.showUninstalledAgentQuotas = true

        model.setPopoverVisible(false)
        XCTAssertFalse(model.isPopoverOpen)

        model.setPopoverVisible(true)
        XCTAssertTrue(model.isPopoverOpen)
        XCTAssertEqual(model.clipboardSearchText, "invoice")
        XCTAssertTrue(model.showUninstalledAgentQuotas)
    }

    private func makeTelemetrySample(index: Int, cpu: Double, netDown: UInt64) -> SystemSnapshot {
        SystemSnapshot(
            timestamp: Date(timeIntervalSince1970: Double(index)),
            cpuTotal: cpu,
            cpuPerformanceCores: nil,
            cpuEfficiencyCores: nil,
            memoryUsedBytes: 1,
            memoryTotalBytes: 1,
            memoryPressure: .normal,
            diskFreeBytes: 0,
            diskReadBytesPerSec: 0,
            diskWriteBytesPerSec: 0,
            cpuTempCelsius: 50,
            fanRpm: [],
            systemPowerWatts: nil,
            netDownBytesPerSec: netDown,
            netUpBytesPerSec: 0
        )
    }
}

private actor QuotaFetchProbe {
    private var count = 0

    func record() {
        count += 1
    }

    func fetchCount() -> Int {
        count
    }
}

private struct FreeTierCountingQuotaProvider: AgentQuotaProvider {
    let providerID = "counting-test"
    let displayName = "Counting Test"
    let probe: QuotaFetchProbe

    func isInstalledLocally() -> Bool { true }

    func fetchQuota() async -> AgentQuotaSnapshot {
        await probe.record()
        return AgentQuotaSnapshot(
            id: providerID,
            displayName: displayName,
            status: .warning,
            remainingPercent: 10,
            usageSummary: "低额测试",
            resetsAt: nil,
            updatedAt: Date(),
            windows: []
        )
    }
}

private actor RecordingQuotaNotifier: QuotaAlertSending {
    private var sentCount = 0

    func send(_ alert: QuotaAlert) async -> Bool {
        sentCount += 1
        return true
    }

    func count() -> Int {
        sentCount
    }
}

final class FreeTierQuotaGatingTests: XCTestCase {
    private let officialVectorKey =
        "DECKBAR-PRO-eyJlbWFpbCI6InZlY3RvckBkZWNrYmFyLnRlc3QiLCJpZCI6InRlc3QtdmVjdG9yLTAwMSIsImlzc3VlZEF0IjoxNzY2MTMxMjAwLCJ0aWVyIjoicHJvIiwidiI6MX0.8TQVzL9ARZgYiJ6cEDrlNtLlel1fvEHzBgI-AspTe3Bqp4LjN9j_iAuFVVFP-qk-wMkW0bLFpselj8DalIFADg"

    func testVisibleTabsExcludeQuotaWhenLockedAndIncludeQuotaWhenUnlocked() {
        XCTAssertEqual(
            DeckBarPopoverTabKind.visibleTabs(isAgentQuotaUnlocked: false),
            [.display, .peripherals, .clipboard, .system]
        )
        XCTAssertEqual(
            DeckBarPopoverTabKind.visibleTabs(isAgentQuotaUnlocked: true),
            [.display, .peripherals, .clipboard, .system, .quota]
        )
    }

    @MainActor
    func testFreeTierDefaultMetricsExcludeQuotaAndDropMenuBarWidthBy49pt() {
        let defaults = UserDefaults.standard
        let savedValues = Dictionary(uniqueKeysWithValues: MenuBarMetric.allCases.map {
            ($0.defaultsKey, defaults.object(forKey: $0.defaultsKey))
        })
        defer {
            for (key, value) in savedValues {
                if let value {
                    defaults.set(value, forKey: key)
                } else {
                    defaults.removeObject(forKey: key)
                }
            }
        }
        for metric in MenuBarMetric.allCases {
            defaults.removeObject(forKey: metric.defaultsKey)
        }

        let freeModel = makeUIModel(isGateEnforced: true)
        XCTAssertEqual(freeModel.enabledMenuBarMetrics, [.cpu, .network])
        XCTAssertEqual(freeModel.effectiveEnabledMenuBarMetrics, [.cpu, .network])

        let proModel = makeUIModel(isGateEnforced: false)
        XCTAssertEqual(proModel.enabledMenuBarMetrics, [.cpu, .network, .quota])

        let freeView = MenuBarStatusView(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        _ = freeView.apply(freeModel.menuBarVisualSnapshot(for: [.cpu, .network, .quota], showsIcon: false))

        let proView = MenuBarStatusView(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        _ = proView.apply(proModel.menuBarVisualSnapshot(for: [.cpu, .network, .quota], showsIcon: false))

        XCTAssertEqual(freeView.moduleFrames.map(\.metric), [.cpu, .network])
        XCTAssertEqual(proView.moduleFrames.map(\.metric), [.cpu, .network, .quota])
        XCTAssertEqual(proView.preferredWidth - freeView.preferredWidth, 49, accuracy: 0.5)
    }

    @MainActor
    func testFreeTierBlocksQuotaRefreshAlertsAndSyncsOnLicenseToggle() async throws {
        let probe = QuotaFetchProbe()
        let notifier = RecordingQuotaNotifier()
        let quotaHub = AgentQuotaHub(providers: [FreeTierCountingQuotaProvider(probe: probe)])
        let tempStore = LicenseKeyFileStore(
            fileURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("DeckBarQuotaGateTest-\(UUID().uuidString)/license.key")
        )
        let licenseController = MacLicenseController(store: tempStore, isGateEnforced: true)
        let model = DeckBarAppModel(
            coordinator: DeckBarCoordinator(
                displayBackend: MockDisplayBackend(displays: []),
                telemetryBackend: MockTelemetryBackend(snapshot: uiTestTelemetry),
                powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
                agentQuotaHub: quotaHub
            ),
            agentQuotaHub: quotaHub,
            quotaNotifier: notifier,
            licenseController: licenseController
        )

        var menuBarChangeCount = 0
        model.onMenuBarChange = { menuBarChangeCount += 1 }
        model.showsMenuBarSummary = true
        model.enabledMenuBarMetrics = [.cpu, .network, .quota]

        // Locked: effective metrics exclude .quota, enabling .quota is ignored, and zero refreshes/alerts run.
        XCTAssertEqual(model.effectiveEnabledMenuBarMetrics, [.cpu, .network])
        XCTAssertFalse(model.menuBarVisualSnapshot(for: model.enabledMenuBarMetrics, showsIcon: false).metrics.contains(.quota))

        model.enabledMenuBarMetrics = [.cpu, .network]
        model.setMenuBarItem(.quota, enabled: true)
        XCTAssertFalse(model.enabledMenuBarMetrics.contains(.quota))

        // Restore persisted .quota preference and verify zero polling/alerts while Free.
        model.enabledMenuBarMetrics = [.cpu, .network, .quota]
        model.start()
        defer { model.stop() }
        model.setPopoverVisible(true)
        model.setDisplayedTab(.quota)
        model.refreshAgentQuota()
        try await Task.sleep(for: .milliseconds(100))

        let lockedFetches = await probe.fetchCount()
        let lockedAlerts = await notifier.count()
        XCTAssertEqual(lockedFetches, 0)
        XCTAssertEqual(lockedAlerts, 0)

        // Activate Pro: triggers onMenuBarChange, restores .quota effective metric, and permits refresh.
        let beforeActivateChanges = menuBarChangeCount
        XCTAssertTrue(model.activateProLicense(officialVectorKey))
        XCTAssertGreaterThan(menuBarChangeCount, beforeActivateChanges)
        XCTAssertTrue(model.effectiveEnabledMenuBarMetrics.contains(.quota))
        XCTAssertTrue(model.menuBarVisualSnapshot(for: model.enabledMenuBarMetrics, showsIcon: false).metrics.contains(.quota))

        model.refreshAgentQuota()
        for _ in 0..<20 {
            if await probe.fetchCount() > 0 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let unlockedFetches = await probe.fetchCount()
        XCTAssertGreaterThan(unlockedFetches, 0)

        // Deactivate Pro: triggers onMenuBarChange, hides .quota again while preserving enabledMenuBarMetrics.
        let beforeDeactivateChanges = menuBarChangeCount
        model.deactivateProLicense()
        XCTAssertGreaterThan(menuBarChangeCount, beforeDeactivateChanges)
        XCTAssertTrue(model.enabledMenuBarMetrics.contains(.quota))
        XCTAssertFalse(model.effectiveEnabledMenuBarMetrics.contains(.quota))
        XCTAssertFalse(model.menuBarVisualSnapshot(for: model.enabledMenuBarMetrics, showsIcon: false).metrics.contains(.quota))
    }
}

final class ProPromptGatingTests: XCTestCase {
    private let officialVectorKey =
        "DECKBAR-PRO-eyJlbWFpbCI6InZlY3RvckBkZWNrYmFyLnRlc3QiLCJpZCI6InRlc3QtdmVjdG9yLTAwMSIsImlzc3VlZEF0IjoxNzY2MTMxMjAwLCJ0aWVyIjoicHJvIiwidiI6MX0.8TQVzL9ARZgYiJ6cEDrlNtLlel1fvEHzBgI-AspTe3Bqp4LjN9j_iAuFVVFP-qk-wMkW0bLFpselj8DalIFADg"

    @MainActor
    func testLockedProActionsOpenContextualPromptInsteadOfSettings() {
        let model = makeUIModel(isGateEnforced: true)
        let initialSettingsRequests = model.openSettingsRequestID

        model.toggleClamshell(enabled: true)
        XCTAssertEqual(model.promptedProFeature, .clamshellKeepAwake)
        XCTAssertEqual(model.openSettingsRequestID, initialSettingsRequests)

        model.dismissProPrompt()
        XCTAssertNil(model.promptedProFeature)

        model.setSmoothMouseScrollEnabled(true)
        XCTAssertEqual(model.promptedProFeature, .smoothMouseScroll)
        XCTAssertFalse(model.mouseScrollSettings.smoothMouseScrollEnabled)
        XCTAssertEqual(model.openSettingsRequestID, initialSettingsRequests)

        model.dismissProPrompt()
        model.setClipboardPasteOnSelectEnabled(true)
        XCTAssertEqual(model.promptedProFeature, .clipboardProFeatures)
        XCTAssertFalse(model.clipboardSettings.pasteOnSelectEnabled)
        XCTAssertEqual(model.openSettingsRequestID, initialSettingsRequests)

        model.dismissProPrompt()
        model.toggleClipboardPin(id: UUID())
        XCTAssertEqual(model.promptedProFeature, .clipboardProFeatures)
        XCTAssertEqual(model.openSettingsRequestID, initialSettingsRequests)
    }

    @MainActor
    func testActivatingValidLicenseDismissesProPromptAndUnlocksFeatures() {
        let model = makeUIModel(isGateEnforced: true)
        model.presentProPrompt(for: .processDrilldown)
        XCTAssertEqual(model.promptedProFeature, .processDrilldown)

        XCTAssertTrue(model.activateProLicense(officialVectorKey))
        XCTAssertNil(model.promptedProFeature)
        XCTAssertTrue(model.isProUnlocked)
        XCTAssertTrue(model.isFeatureUnlocked(.processDrilldown))
        XCTAssertTrue(model.isFeatureUnlocked(.clamshellKeepAwake))

        model.presentProPrompt(for: .clamshellKeepAwake)
        XCTAssertNil(model.promptedProFeature)
    }

    @MainActor
    func testPopoverWithContextualUnlockSheetFitsBoundsOnMainAndSettings() async throws {
        _ = NSApplication.shared
        let model = makeUIModel(isGateEnforced: true)
        let cases: [(DeckBarPopoverSurfaceKind, DeckBarPopoverTabKind, DeckBarFeature, CGFloat)] = [
            (.main, .system, .processDrilldown, DeckBarTheme.defaultWindowHeight),
            (.settings, .display, .clipboardProFeatures, DeckBarTheme.maximumWindowHeight)
        ]

        for (surface, tab, feature, expectedHeight) in cases {
            model.presentProPrompt(for: feature)
            var preferredHeight: CGFloat = 0
            let root = DeckBarPopoverView(model: model, initialSurface: surface, initialTab: tab) {
                preferredHeight = $0
            }
            .environment(\.colorScheme, .dark)
            let hosting = NSHostingView(rootView: root)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: DeckBarTheme.windowWidth, height: expectedHeight),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.appearance = try XCTUnwrap(NSAppearance(named: .darkAqua))
            window.contentView = hosting
            defer { window.close() }

            for _ in 0..<25 {
                hosting.layoutSubtreeIfNeeded()
                let size = hosting.fittingSize
                if abs(size.height - expectedHeight) <= 0.5, abs(preferredHeight - expectedHeight) <= 0.5 { break }
                try await Task.sleep(for: .milliseconds(20))
            }

            let size = hosting.fittingSize
            XCTAssertEqual(size.width, DeckBarTheme.windowWidth, accuracy: 0.5)
            XCTAssertEqual(size.height, expectedHeight, accuracy: 0.5)
            XCTAssertLessThanOrEqual(size.height, DeckBarTheme.maximumWindowHeight)
        }
    }
}
#endif
