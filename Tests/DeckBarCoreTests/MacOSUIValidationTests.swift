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

private final class OnboardingAccessibilityProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var trusted = false
    private var promptCalls: [Bool] = []

    func setTrusted(_ value: Bool) {
        lock.lock()
        trusted = value
        lock.unlock()
    }

    func check(prompt: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        promptCalls.append(prompt)
        return trusted
    }

    func recordedPrompts() -> [Bool] {
        lock.lock()
        defer { lock.unlock() }
        return promptCalls
    }
}

private actor OnboardingMockQuotaNotifier: QuotaAlertSending {
    private var state: NotificationAuthorizationState
    private(set) var requestCount = 0

    init(state: NotificationAuthorizationState = .notDetermined) {
        self.state = state
    }

    func send(_ alert: QuotaAlert) async -> Bool {
        state == .authorized
    }

    func authorizationState() async -> NotificationAuthorizationState {
        state
    }

    func requestAuthorizationIfNeeded() async -> Bool {
        requestCount += 1
        if state == .notDetermined {
            state = .authorized
            return true
        }
        return state == .authorized
    }
}

private final class OnboardingMockClamshellBackend: ClamshellBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var status: ClamshellHelperStatus

    init(status: ClamshellHelperStatus = .notInstalled) {
        self.status = status
    }

    func setStatus(_ newStatus: ClamshellHelperStatus) {
        lock.lock()
        status = newStatus
        lock.unlock()
    }

    func helperStatus() -> ClamshellHelperStatus {
        lock.lock()
        defer { lock.unlock() }
        return status
    }

    func installHelper() -> ClamshellHelperStatus {
        lock.lock()
        defer { lock.unlock() }
        status = .needsApproval
        return status
    }

    func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?) {
        (false, nil)
    }

    func disarmSafely() async -> Bool {
        true
    }
}

final class OnboardingPermissionChecklistTests: XCTestCase {
    @MainActor
    func testAccessibilityPromptAndDistributedObserverLifecycle() async throws {
        let probe = OnboardingAccessibilityProbe()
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
            accessibilityTrustChecker: { probe.check(prompt: $0) }
        )

        XCTAssertFalse(model.isAccessibilityTrusted)
        XCTAssertFalse(model.requestAccessibilityPermission())
        XCTAssertEqual(probe.recordedPrompts(), [true])

        model.setOnboardingPermissionsActive(true)
        defer { model.setOnboardingPermissionsActive(false) }

        probe.setTrusted(true)
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("com.apple.accessibility.api"),
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
        for _ in 0..<40 where !model.isAccessibilityTrusted {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(model.isAccessibilityTrusted)

        model.setOnboardingPermissionsActive(false)
        probe.setTrusted(false)
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("com.apple.accessibility.api"),
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(model.isAccessibilityTrusted)
    }

    @MainActor
    func testNotificationPermissionRefreshAndExplicitRequest() async throws {
        let notifier = OnboardingMockQuotaNotifier(state: .notDetermined)
        let quotaHub = AgentQuotaHub(providers: [])
        let model = DeckBarAppModel(
            coordinator: DeckBarCoordinator(
                displayBackend: MockDisplayBackend(displays: []),
                telemetryBackend: MockTelemetryBackend(snapshot: uiTestTelemetry),
                powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
                agentQuotaHub: quotaHub
            ),
            agentQuotaHub: quotaHub,
            quotaNotifier: notifier
        )

        model.refreshNotificationAuthorizationStatus()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(model.notificationAuthorizationStatus, .notDetermined)
        let requestsBeforePrompt = await notifier.requestCount
        XCTAssertEqual(requestsBeforePrompt, 0)

        model.requestNotificationAuthorization()
        for _ in 0..<40 where model.notificationAuthorizationStatus != .authorized {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(model.notificationAuthorizationStatus, .authorized)
        let requestsAfterPrompt = await notifier.requestCount
        XCTAssertEqual(requestsAfterPrompt, 1)
    }

    @MainActor
    func testClamshellHelperInstallAndRetryUpdateStatusLive() async throws {
        let clamshell = OnboardingMockClamshellBackend(status: .notInstalled)
        let quotaHub = AgentQuotaHub(providers: [])
        let model = DeckBarAppModel(
            coordinator: DeckBarCoordinator(
                displayBackend: MockDisplayBackend(displays: []),
                telemetryBackend: MockTelemetryBackend(snapshot: uiTestTelemetry),
                powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
                clamshellBackend: clamshell,
                agentQuotaHub: quotaHub
            ),
            agentQuotaHub: quotaHub,
            quotaNotifier: UITestQuotaNotifier()
        )
        model.start()
        defer { model.stop() }

        model.retryClamshellHelperDetection()
        for _ in 0..<40 where model.clamshellHelperStatus != .notInstalled {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(model.clamshellHelperStatus, .notInstalled)

        model.installClamshellHelper()
        for _ in 0..<40 where model.clamshellHelperStatus != .needsApproval {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(model.clamshellHelperStatus, .needsApproval)

        clamshell.setStatus(.ready)
        model.retryClamshellHelperDetection()
        for _ in 0..<40 where model.clamshellHelperStatus != .ready {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(model.clamshellHelperStatus, .ready)
    }

    @MainActor
    func testOnboardingPermissionStepFitsWithinPopoverWidth() throws {
        _ = NSApplication.shared
        let model = makeUIModel()
        defer { model.setOnboardingPermissionsActive(false) }
        for (appearance, scheme) in [(NSAppearance.Name.aqua, ColorScheme.light), (.darkAqua, .dark)] {
            let root = OnboardingView(model: model, initialStep: 2, onFinished: {})
                .padding(DeckBarTheme.outerPadding)
                .frame(width: DeckBarTheme.windowWidth, height: 500)
                .environment(\.colorScheme, scheme)
            let hosting = NSHostingView(rootView: root)
            hosting.appearance = try XCTUnwrap(NSAppearance(named: appearance))
            hosting.layoutSubtreeIfNeeded()
            let size = hosting.fittingSize
            XCTAssertEqual(size.width, DeckBarTheme.windowWidth, accuracy: 0.5)
            XCTAssertEqual(size.height, 500, accuracy: 0.5)
        }
    }
}
#endif
