import Foundation
import XCTest
@testable import DeckBarCore
@testable import DeckBarMacOS

final class RuntimeLightweightTests: XCTestCase, @unchecked Sendable {
    func testBoundedCostLRUCacheEnforcesEntryAndCostLimitsWithPromotion() {
        var cache = BoundedCostLRUCache<String, String>(maxEntries: 3, maxTotalCost: 10)
        cache.insert("a", forKey: "k1", cost: 4)
        cache.insert("b", forKey: "k2", cost: 4)
        XCTAssertEqual(cache.count, 2)
        XCTAssertEqual(cache.totalCost, 8)

        XCTAssertEqual(cache.value(forKey: "k1"), "a")
        cache.insert("c", forKey: "k3", cost: 4)
        XCTAssertEqual(cache.totalCost, 8)
        XCTAssertEqual(cache.count, 2)
        XCTAssertNil(cache.value(forKey: "k2"))
        XCTAssertEqual(cache.value(forKey: "k1"), "a")
        XCTAssertEqual(cache.value(forKey: "k3"), "c")

        cache.insert("too-big", forKey: "k4", cost: 11)
        XCTAssertNil(cache.value(forKey: "k4"))
        XCTAssertEqual(cache.count, 2)
        XCTAssertEqual(cache.totalCost, 8)

        cache.insert("tiny1", forKey: "t1", cost: 1)
        cache.insert("tiny2", forKey: "t2", cost: 1)
        XCTAssertLessThanOrEqual(cache.count, 3)
        XCTAssertLessThanOrEqual(cache.totalCost, 10)

        cache.prune(retaining: ["t2"])
        XCTAssertEqual(cache.count, 1)
        XCTAssertEqual(cache.totalCost, 1)

        cache.removeAll()
        XCTAssertTrue(cache.isEmpty)
        XCTAssertEqual(cache.totalCost, 0)
    }

    func testClipboardHistoryStorePreservesLargeTextEntriesWithinEntryLimitAcrossPersistence() throws {
        var store = ClipboardHistoryStore()
        let base = Date(timeIntervalSince1970: 1000)
        let rows = String(repeating: "row,1234567890\n", count: 8000)
        var expectedByID: [UUID: String] = [:]
        var firstID: UUID?

        for index in 0..<20 {
            let text = "log-\(index)\n" + rows
            XCTAssertLessThanOrEqual(text.utf8.count, ClipboardHistoryStore.maxTextByteCount)
            let result = store.ingest(ClipboardSnapshotInput(
                content: .text(text),
                copiedAt: base.addingTimeInterval(Double(index))
            ))
            let id = try XCTUnwrap(result.affectedEntry?.id)
            expectedByID[id] = text
            if index == 0 { firstID = id }
        }

        XCTAssertEqual(store.entries.count, 20)
        let encoded = try JSONEncoder().encode(store.entries)
        let decoded = try ClipboardHistoryPersistence.decodeEntries(from: encoded)
        let reloaded = ClipboardHistoryStore(entries: decoded)

        XCTAssertEqual(reloaded.entries.count, 20)
        XCTAssertEqual(Set(reloaded.entries.map(\.id)), Set(expectedByID.keys))
        for entry in reloaded.entries {
            XCTAssertEqual(entry.content.textValue, expectedByID[entry.id])
        }

        let earliestID = try XCTUnwrap(firstID)
        let earliestHits = reloaded.filtered(query: "log-0")
        XCTAssertEqual(earliestHits.count, 1)
        XCTAssertEqual(earliestHits.first?.id, earliestID)
        XCTAssertEqual(earliestHits.first?.content.textValue, expectedByID[earliestID])

        var upgraded = ClipboardHistoryStore(entries: decoded)
        let shortResult = upgraded.ingest(ClipboardSnapshotInput(
            content: .text("ok"),
            copiedAt: base.addingTimeInterval(21)
        ))
        let shortID = try XCTUnwrap(shortResult.affectedEntry?.id)
        let encodedAfterShort = try JSONEncoder().encode(upgraded.entries)
        let decodedAfterShort = try ClipboardHistoryPersistence.decodeEntries(from: encodedAfterShort)
        let reloadedAfterShort = ClipboardHistoryStore(entries: decodedAfterShort)

        XCTAssertEqual(reloadedAfterShort.entries.count, 21)
        XCTAssertTrue(Set(expectedByID.keys).isSubset(of: Set(reloadedAfterShort.entries.map(\.id))))
        XCTAssertTrue(reloadedAfterShort.entries.contains { $0.id == shortID })
        for (id, text) in expectedByID {
            XCTAssertEqual(reloadedAfterShort.entries.first { $0.id == id }?.content.textValue, text)
        }
        let earliestAfterShort = reloadedAfterShort.filtered(query: "log-0")
        XCTAssertEqual(earliestAfterShort.count, 1)
        XCTAssertEqual(earliestAfterShort.first?.content.textValue, expectedByID[earliestID])
        let shortHits = reloadedAfterShort.filtered(query: "ok")
        XCTAssertEqual(shortHits.count, 1)
        XCTAssertEqual(shortHits.first?.id, shortID)
        XCTAssertEqual(shortHits.first?.content.textValue, "ok")
    }

    func testMenuBarVisualSnapshotDeduplicatesSubunitJitterAndDisabledMetrics() {
        let base = SystemSnapshot(
            timestamp: Date(timeIntervalSince1970: 10),
            cpuTotal: 0.251,
            cpuPerformanceCores: nil,
            cpuEfficiencyCores: nil,
            memoryUsedBytes: 500,
            memoryTotalBytes: 1000,
            memoryPressure: .normal,
            diskFreeBytes: 0,
            diskReadBytesPerSec: 0,
            diskWriteBytesPerSec: 0,
            cpuTempCelsius: 55.1,
            fanRpm: [],
            systemPowerWatts: nil,
            netDownBytesPerSec: 1510,
            netUpBytesPerSec: 0
        )
        let jitter = SystemSnapshot(
            timestamp: Date(timeIntervalSince1970: 11),
            cpuTotal: 0.254,
            cpuPerformanceCores: nil,
            cpuEfficiencyCores: nil,
            memoryUsedBytes: 504,
            memoryTotalBytes: 1000,
            memoryPressure: .normal,
            diskFreeBytes: 0,
            diskReadBytesPerSec: 999_999,
            diskWriteBytesPerSec: 999_999,
            cpuTempCelsius: 55.4,
            fanRpm: [3000],
            systemPowerWatts: 18,
            netDownBytesPerSec: 1540,
            netUpBytesPerSec: 0
        )
        let changed = SystemSnapshot(
            timestamp: Date(timeIntervalSince1970: 12),
            cpuTotal: 0.264,
            cpuPerformanceCores: nil,
            cpuEfficiencyCores: nil,
            memoryUsedBytes: 504,
            memoryTotalBytes: 1000,
            memoryPressure: .normal,
            diskFreeBytes: 0,
            diskReadBytesPerSec: 0,
            diskWriteBytesPerSec: 0,
            cpuTempCelsius: 55.4,
            fanRpm: [],
            systemPowerWatts: nil,
            netDownBytesPerSec: 1540,
            netUpBytesPerSec: 0
        )

        let metrics: Set<MenuBarMetric> = [.cpu, .network, .memory, .temperature]
        let first = MenuBarVisualSnapshot(metrics: metrics, telemetry: base, quotaRemaining: 80)
        let second = MenuBarVisualSnapshot(metrics: metrics, telemetry: jitter, quotaRemaining: 40)
        let third = MenuBarVisualSnapshot(metrics: metrics, telemetry: changed, quotaRemaining: 40)

        XCTAssertEqual(first, second)
        XCTAssertNotEqual(second, third)
    }

    func testRuntimeSuspensionStateSeparatesDisplayInactivityFromSystemSleep() {
        var state = RuntimeSuspensionState()
        XCTAssertFalse(state.isDisplayInactive)
        XCTAssertTrue(state.allowsNonSafetyBackgroundWork)
        XCTAssertTrue(state.allowsSafetyMonitoring)

        state.isScreenLocked = true
        XCTAssertTrue(state.isDisplayInactive)
        XCTAssertFalse(state.allowsNonSafetyBackgroundWork)
        XCTAssertTrue(state.allowsSafetyMonitoring)

        state.isScreenLocked = false
        state.isScreenSleeping = true
        XCTAssertTrue(state.isDisplayInactive)
        XCTAssertFalse(state.allowsNonSafetyBackgroundWork)
        XCTAssertTrue(state.allowsSafetyMonitoring)

        state.isSystemSleeping = true
        XCTAssertFalse(state.allowsSafetyMonitoring)

        state.clearAllForUserInteraction()
        XCTAssertFalse(state.isDisplayInactive)
        XCTAssertTrue(state.allowsNonSafetyBackgroundWork)
        XCTAssertTrue(state.allowsSafetyMonitoring)
    }

    @MainActor
    func testPollingSchedulerAppliesDefaultToleranceAndReturnsIdleOnCancel() async throws {
        let scheduler = MacPollingScheduler()
        var fired = 0
        scheduler.schedule(.telemetry, every: .milliseconds(30), tolerance: .zero) {
            fired += 1
        }

        let tolerance = try XCTUnwrap(scheduler.tolerance(for: .telemetry))
        XCTAssertGreaterThan(tolerance, .zero)
        XCTAssertEqual(scheduler.scheduledJobs, [.telemetry])

        for _ in 0..<40 where fired == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertGreaterThanOrEqual(fired, 1)

        scheduler.cancel(.telemetry)
        XCTAssertTrue(scheduler.isIdle)

        let countAfterCancel = fired
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(fired, countAfterCancel)

        scheduler.schedule(.power, every: .seconds(10), tolerance: .zero) {}
        scheduler.stop()
        XCTAssertTrue(scheduler.isIdle)
    }
}

#if os(macOS)
import AppKit
import CoreGraphics
import ImageIO
import SwiftUI

private struct LightweightTestQuotaNotifier: QuotaAlertSending {
    func send(_ alert: QuotaAlert) async -> Bool { false }
}

private actor CountingProcessInspector: ProcessInspecting {
    private let entries: [ProcessUsageEntry]

    init(entries: [ProcessUsageEntry]) {
        self.entries = entries
    }

    func sample(includeNetwork: Bool) async -> ProcessResourceSnapshot {
        ProcessResourceSnapshot(
            timestamp: Date(),
            entries: entries,
            hasRateBaseline: true,
            networkStatus: .idle,
            isPartialVisibility: false,
            logicalCPUCount: 8
        )
    }

    func resetBaseline() async {}
    func cancelInFlightWork() async {}
    func terminateProcess(entry: ProcessUsageEntry) async -> ProcessTerminationResult {
        .terminated(processName: entry.name)
    }
}

@MainActor
private func withSavedDefaults(_ keys: [String], body: @MainActor () async throws -> Void) async rethrows {
    let defaults = UserDefaults.standard
    let saved = Dictionary(uniqueKeysWithValues: keys.map { ($0, defaults.object(forKey: $0)) })
    defer {
        for (key, value) in saved {
            if let value {
                defaults.set(value, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
    }
    try await body()
}

private struct StubClamshellBackend: ClamshellBackend {
    func helperStatus() -> ClamshellHelperStatus { .notInstalled }
    func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?) { (false, nil) }
    func disarmSafely() async -> Bool { true }
}

final class MacRuntimeLightweightTests: XCTestCase {
    @MainActor
    func testMenuBarControllerDelaysPopoverUnloadCancelsOnReopenAndPreservesState() async throws {
        _ = NSApplication.shared
        let quotaHub = AgentQuotaHub(providers: [])
        let sampleEntry = ProcessUsageEntry(
            pid: 9401,
            name: "unload_worker",
            startAbsTime: 777,
            cpuPercent: 55,
            memoryBytes: 200_000_000,
            isCurrentUserOwned: true
        )
        let model = DeckBarAppModel(
            coordinator: DeckBarCoordinator(
                displayBackend: MockDisplayBackend(displays: []),
                telemetryBackend: MockTelemetryBackend(snapshot: makeSnapshot(cpu: 0.2, netDown: 1000)),
                powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: BatteryPercentage(clamping: 80), isCharging: false, isOnACPower: true)),
                clamshellBackend: StubClamshellBackend(),
                agentQuotaHub: quotaHub
            ),
            agentQuotaHub: quotaHub,
            quotaNotifier: LightweightTestQuotaNotifier(),
            processInspector: CountingProcessInspector(entries: [sampleEntry]),
            licenseController: MacLicenseController(
                store: LicenseKeyFileStore(
                    fileURL: FileManager.default.temporaryDirectory
                        .appendingPathComponent("DeckBarPhase2-\(UUID().uuidString)/license.key")
                ),
                isGateEnforced: false
            )
        )
        model.start()
        defer { model.stop() }

        let controller = MenuBarController(model: model, popoverUnloadDelay: .milliseconds(80))
        defer { NSStatusBar.system.removeStatusItem(controller.statusItem) }

        XCTAssertFalse(controller.isPopoverContentLoaded)

        let shown = Notification(name: NSPopover.willShowNotification)
        let closed = Notification(name: NSPopover.didCloseNotification)
        controller.popoverWillShow(shown)
        XCTAssertTrue(controller.isPopoverContentLoaded)
        let firstControllerID = try XCTUnwrap(controller.popoverContentControllerIdentifier)

        model.setPopoverSurface(.main)
        model.setPopoverSelectedTab(.clipboard)
        model.activeQuickPanel = .keepAwake
        model.clipboardSearchText = "receipt"
        model.onboardingStep = 2
        model.errorMessage = "transient"
        model.showAirPodsHighStereoOptions = true

        controller.popoverDidClose(closed)
        XCTAssertTrue(controller.hasPendingPopoverUnload)
        XCTAssertTrue(controller.isPopoverContentLoaded)

        try await Task.sleep(for: .milliseconds(25))
        controller.popoverWillShow(shown)
        XCTAssertFalse(controller.hasPendingPopoverUnload)
        XCTAssertEqual(controller.popoverContentControllerIdentifier, firstControllerID)

        model.setPopoverSurface(.processDrilldown(.cpu))
        for _ in 0..<40 where model.processDrilldown.cachedMetadataCount == 0 {
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertGreaterThan(model.processDrilldown.cachedMetadataCount, 0)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeckBarPhase2Thumb-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let thumbPath = tempDir.appendingPathComponent("sample.png").path
        try makePNGData(width: 256, height: 256).write(to: URL(fileURLWithPath: thumbPath))
        XCTAssertNotNil(model.clipboardThumbnailCache.thumbnail(forPath: thumbPath))
        XCTAssertEqual(model.clipboardThumbnailCache.count, 1)

        controller.popoverDidClose(closed)
        try await Task.sleep(for: .milliseconds(160))
        XCTAssertFalse(controller.isPopoverContentLoaded)
        XCTAssertFalse(controller.hasPendingPopoverUnload)
        XCTAssertEqual(model.clipboardThumbnailCache.count, 0)
        XCTAssertEqual(model.processDrilldown.cachedMetadataCount, 0)

        controller.popoverWillShow(shown)
        XCTAssertTrue(controller.isPopoverContentLoaded)
        XCTAssertNotEqual(controller.popoverContentControllerIdentifier, firstControllerID)
        XCTAssertEqual(model.popoverSurface, .processDrilldown(.cpu))
        XCTAssertEqual(model.popoverSelectedTab, .clipboard)
        XCTAssertEqual(model.activeQuickPanel, .keepAwake)
        XCTAssertEqual(model.clipboardSearchText, "receipt")
        XCTAssertEqual(model.onboardingStep, 2)
        XCTAssertEqual(model.errorMessage, "transient")
        XCTAssertTrue(model.showAirPodsHighStereoOptions)
        let card = AirPodsHighStereoCard(
            controller: model.airPodsHighStereo,
            isOptionsExpanded: Binding(
                get: { model.showAirPodsHighStereoOptions },
                set: { model.showAirPodsHighStereoOptions = $0 }
            )
        )
        XCTAssertEqual(card.isOptionsExpanded?.wrappedValue, true)
        card.isOptionsExpanded?.wrappedValue = false
        XCTAssertFalse(model.showAirPodsHighStereoOptions)

        controller.popoverDidClose(closed)
        try await Task.sleep(for: .milliseconds(160))
        XCTAssertFalse(controller.isPopoverContentLoaded)

        model.handleClipboardHotKeyTriggered()
        XCTAssertEqual(model.popoverSurface, .main)
        XCTAssertEqual(model.popoverSelectedTab, .clipboard)
    }

    @MainActor
    func testAppModelSuspendsPollingOnLockScreenSleepAndSystemSleepThenResumes() async throws {
        let keys = ["menuBar.showsSummary", "updates.autoCheckEnabled"] + MenuBarMetric.allCases.map(\.defaultsKey)
        try await withSavedDefaults(keys) {
            let quotaHub = AgentQuotaHub(providers: [])
            let coordinator = DeckBarCoordinator(
                displayBackend: MockDisplayBackend(displays: []),
                telemetryBackend: MockTelemetryBackend(snapshot: makeSnapshot(cpu: 0.2, netDown: 0)),
                powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: BatteryPercentage(clamping: 80), isCharging: false, isOnACPower: true)),
                agentQuotaHub: quotaHub
            )
            let model = DeckBarAppModel(
                coordinator: coordinator,
                agentQuotaHub: quotaHub,
                quotaNotifier: LightweightTestQuotaNotifier(),
                powerScheduleInterval: .seconds(60)
            )
            model.showsMenuBarSummary = false
            model.enabledMenuBarMetrics = []
            model.setAutoCheckUpdates(false)
            model.start()
            defer { model.stop() }

            XCTAssertTrue(model.activePollingJobs.isEmpty)

            model.setShowsMenuBarSummary(true)
            model.setMenuBarItem(.cpu, enabled: true)
            model.setMenuBarItem(.network, enabled: true)
            model.setAutoCheckUpdates(true)
            XCTAssertEqual(model.activePollingJobs, [.telemetry, .updates])
            XCTAssertGreaterThan(try XCTUnwrap(model.pollingTolerance(for: .telemetry)), .zero)
            XCTAssertGreaterThan(try XCTUnwrap(model.pollingTolerance(for: .updates)), .zero)

            DistributedNotificationCenter.default().postNotificationName(
                Notification.Name("com.apple.screenIsLocked"),
                object: nil,
                userInfo: nil,
                deliverImmediately: true
            )
            for _ in 0..<30 where !model.isSamplingSuspended {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertTrue(model.isSamplingSuspended)
            XCTAssertTrue(model.activePollingJobs.isEmpty)

            DistributedNotificationCenter.default().postNotificationName(
                Notification.Name("com.apple.screenIsUnlocked"),
                object: nil,
                userInfo: nil,
                deliverImmediately: true
            )
            for _ in 0..<30 where model.isSamplingSuspended {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertFalse(model.isSamplingSuspended)
            XCTAssertEqual(model.activePollingJobs, [.telemetry, .updates])

            try await coordinator.setSleepKeepMode(.indefinite)
            await model.publishState()
            XCTAssertTrue(model.activePollingJobs.contains(.power))
            XCTAssertTrue(model.activePollingJobs.contains(.telemetry))

            model.handleScreensDidSleep()
            XCTAssertTrue(model.isSamplingSuspended)
            XCTAssertFalse(model.activePollingJobs.contains(.updates))
            XCTAssertTrue(model.activePollingJobs.contains(.power))
            XCTAssertTrue(model.activePollingJobs.contains(.telemetry))

            model.handleSystemWillSleep()
            XCTAssertTrue(model.activePollingJobs.isEmpty)

            model.handleSystemDidWake()
            XCTAssertTrue(model.activePollingJobs.contains(.power))
            XCTAssertTrue(model.activePollingJobs.contains(.telemetry))
            XCTAssertFalse(model.activePollingJobs.contains(.updates))

            model.handleScreensDidWake()
            XCTAssertFalse(model.isSamplingSuspended)
            XCTAssertTrue(model.activePollingJobs.contains(.updates))
        }
    }

    @MainActor
    func testAppModelAndStatusViewSkipRedrawsForUnchangedFormattedValues() async throws {
        _ = NSApplication.shared
        let quotaHub = AgentQuotaHub(providers: [])
        let telemetry = MockTelemetryBackend(snapshot: makeSnapshot(cpu: 0.251, netDown: 1510))
        let coordinator = DeckBarCoordinator(
            displayBackend: MockDisplayBackend(displays: []),
            telemetryBackend: telemetry,
            powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: BatteryPercentage(clamping: 80), isCharging: false, isOnACPower: true)),
            agentQuotaHub: quotaHub
        )
        let model = DeckBarAppModel(
            coordinator: coordinator,
            agentQuotaHub: quotaHub,
            quotaNotifier: LightweightTestQuotaNotifier()
        )
        model.showsMenuBarSummary = true
        model.enabledMenuBarMetrics = [.cpu, .network]

        let statusView = MenuBarStatusView(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        var menuBarChanges = 0
        var applyResults: [Bool] = []
        model.onMenuBarChange = {
            menuBarChanges += 1
            applyResults.append(statusView.apply(model.menuBarVisualSnapshot(for: model.effectiveEnabledMenuBarMetrics, showsIcon: false)))
        }
        model.start()
        defer { model.stop() }

        await coordinator.refreshTelemetry()
        await model.publishState()
        XCTAssertEqual(menuBarChanges, 1)
        XCTAssertEqual(applyResults, [true])
        statusView.needsDisplay = false

        await telemetry.setSnapshot(makeSnapshot(cpu: 0.254, netDown: 1540))
        await coordinator.refreshTelemetry()
        await model.publishState()
        XCTAssertEqual(menuBarChanges, 1)
        XCTAssertEqual(applyResults, [true])
        XCTAssertFalse(statusView.needsDisplay)

        await telemetry.setSnapshot(makeSnapshot(cpu: 0.264, netDown: 1540))
        await coordinator.refreshTelemetry()
        await model.publishState()
        XCTAssertEqual(menuBarChanges, 2)
        XCTAssertEqual(applyResults, [true, true])

        statusView.needsDisplay = false
        XCTAssertFalse(statusView.apply(model.menuBarVisualSnapshot(for: model.effectiveEnabledMenuBarMetrics, showsIcon: false)))
        XCTAssertFalse(statusView.needsDisplay)
    }

    @MainActor
    func testClipboardThumbnailCacheDownsamplesAndBoundsMemory() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeckBarThumbCache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cache = MacClipboardThumbnailCache(maxEntries: 2, maxTotalCostBytes: 80_000, maxPixelSize: 96)
        var paths: [String] = []
        for index in 0..<3 {
            let path = tempDir.appendingPathComponent("img-\(index).png").path
            try makePNGData(width: 512, height: 512).write(to: URL(fileURLWithPath: path))
            paths.append(path)
        }

        let first = try XCTUnwrap(cache.thumbnail(forPath: paths[0]))
        XCTAssertLessThanOrEqual(max(first.size.width, first.size.height), 96)
        XCTAssertEqual(cache.count, 1)
        XCTAssertGreaterThan(cache.totalCostBytes, 0)
        XCTAssertLessThanOrEqual(cache.totalCostBytes, 80_000)

        _ = try XCTUnwrap(cache.thumbnail(forPath: paths[1]))
        _ = try XCTUnwrap(cache.thumbnail(forPath: paths[2]))
        XCTAssertLessThanOrEqual(cache.count, 2)
        XCTAssertLessThanOrEqual(cache.totalCostBytes, 80_000)

        cache.removeAll()
        XCTAssertEqual(cache.count, 0)
        XCTAssertEqual(cache.totalCostBytes, 0)
    }

    private func makeSnapshot(cpu: Double, netDown: UInt64) -> SystemSnapshot {
        SystemSnapshot(
            timestamp: Date(),
            cpuTotal: cpu,
            cpuPerformanceCores: nil,
            cpuEfficiencyCores: nil,
            memoryUsedBytes: 4,
            memoryTotalBytes: 8,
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

    private func makePNGData(width: Int, height: Int) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw XCTSkip("Could not create CGContext")
        }
        context.setFillColor(red: 0.15, green: 0.55, blue: 0.85, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let cgImage = context.makeImage() else {
            throw XCTSkip("Could not create CGImage")
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, "public.png" as CFString, 1, nil) else {
            throw XCTSkip("Could not create PNG destination")
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw XCTSkip("Could not finalize PNG destination")
        }
        return data as Data
    }
}
#endif
