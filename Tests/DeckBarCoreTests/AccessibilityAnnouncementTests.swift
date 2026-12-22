import Foundation
import XCTest
@testable import DeckBarCore

final class AccessibilityAnnouncementPolicyTests: XCTestCase {
    func testUpdateAnnouncementTrackerEmitsStagesAndThrottlesDownloadMilestones() {
        var tracker = UpdateAnnouncementTracker()
        let version = SemanticVersion(major: 1, minor: 2, patch: 3)
        let update = AvailableUpdate(
            version: version,
            tagName: "v1.2.3",
            releaseURL: "https://example.com/releases/v1.2.3",
            releaseNotes: "Release notes",
            zipAsset: ReleaseAsset(
                id: 1,
                name: "DeckBar.zip",
                apiURL: "https://api.example.com/asset/1",
                browserDownloadURL: "https://example.com/DeckBar.zip",
                sizeBytes: 1024
            ),
            checksumAsset: nil,
            publishedAt: nil
        )

        XCTAssertNil(tracker.announcement(for: .idle))

        let checking = tracker.announcement(for: .checking)
        XCTAssertEqual(checking?.priority, .low)
        XCTAssertNotNil(checking?.message)

        let upToDate = tracker.announcement(for: .upToDate(checkedAt: Date()))
        XCTAssertEqual(upToDate?.priority, .medium)

        let available = tracker.announcement(for: .available(update))
        XCTAssertEqual(available?.priority, .medium)
        XCTAssertTrue(available?.message.contains("v1.2.3") == true)

        // Coarse 25% download milestones: 0%, 25%, 50%, 75%, 100%.
        let dl0 = tracker.announcement(for: .downloading(version: version, progress: 0.0))
        XCTAssertEqual(dl0?.priority, .low)
        XCTAssertTrue(dl0?.message.contains("0%") == true)
        XCTAssertNil(tracker.announcement(for: .downloading(version: version, progress: 0.12)))
        XCTAssertNil(tracker.announcement(for: .downloading(version: version, progress: 0.24)))

        let dl25 = tracker.announcement(for: .downloading(version: version, progress: 0.25))
        XCTAssertEqual(dl25?.priority, .low)
        XCTAssertTrue(dl25?.message.contains("25%") == true)
        XCTAssertNil(tracker.announcement(for: .downloading(version: version, progress: 0.49)))

        let dl50 = tracker.announcement(for: .downloading(version: version, progress: 0.50))
        XCTAssertTrue(dl50?.message.contains("50%") == true)

        let dl75 = tracker.announcement(for: .downloading(version: version, progress: 0.78))
        XCTAssertTrue(dl75?.message.contains("75%") == true)

        let dl100 = tracker.announcement(for: .downloading(version: version, progress: 1.0))
        XCTAssertTrue(dl100?.message.contains("100%") == true)

        let verifying = tracker.announcement(for: .verifying(version: version))
        XCTAssertEqual(verifying?.priority, .low)

        let installing = tracker.announcement(for: .installing(version: version))
        XCTAssertEqual(installing?.priority, .low)

        let failed = tracker.announcement(for: .failed(message: "校验失败"))
        XCTAssertEqual(failed, AccessibilityAnnouncement(message: "校验失败", priority: .high))
    }

    func testStatusAnnouncementFilterDeduplicatesAndSuppressesBackgroundNoise() {
        var filter = StatusAnnouncementFilter()

        // Empty or whitespace-only messages are ignored.
        XCTAssertNil(filter.filter(message: "   ", priority: .medium, isPopoverVisible: true))

        // Background non-high messages are suppressed when popover is closed.
        XCTAssertNil(
            filter.filter(
                message: "正在检查更新…",
                priority: .low,
                isPopoverVisible: false,
                requiresVisiblePopover: true
            )
        )
        XCTAssertNil(
            filter.filter(
                message: "已是最新版本。",
                priority: .medium,
                isPopoverVisible: false,
                requiresVisiblePopover: true
            )
        )

        // Critical (.high) alerts still announce even when popover is closed.
        let critical = filter.filter(
            message: "更新失败",
            priority: .high,
            isPopoverVisible: false,
            requiresVisiblePopover: true
        )
        XCTAssertEqual(critical, AccessibilityAnnouncement(message: "更新失败", priority: .high))

        // Identical consecutive announcements are deduplicated.
        XCTAssertNil(
            filter.filter(
                message: "更新失败",
                priority: .high,
                isPopoverVisible: true,
                requiresVisiblePopover: false
            )
        )

        // Resetting deduplication allows re-announcing after explicit dismissal.
        filter.resetDeduplication()
        let repeated = filter.filter(
            message: "更新失败",
            priority: .high,
            isPopoverVisible: true,
            requiresVisiblePopover: false
        )
        XCTAssertEqual(repeated, AccessibilityAnnouncement(message: "更新失败", priority: .high))
    }

    func testBannerAutoDismissPolicyRespectsSettingVoiceOverAndInteraction() {
        XCTAssertTrue(
            BannerAutoDismissPolicy(
                autoDismissEnabled: true,
                isVoiceOverEnabled: false,
                isInteracting: false
            ).shouldAutoDismiss
        )
        XCTAssertFalse(
            BannerAutoDismissPolicy(
                autoDismissEnabled: false,
                isVoiceOverEnabled: false,
                isInteracting: false
            ).shouldAutoDismiss
        )
        XCTAssertFalse(
            BannerAutoDismissPolicy(
                autoDismissEnabled: true,
                isVoiceOverEnabled: true,
                isInteracting: false
            ).shouldAutoDismiss
        )
        XCTAssertFalse(
            BannerAutoDismissPolicy(
                autoDismissEnabled: true,
                isVoiceOverEnabled: false,
                isInteracting: true
            ).shouldAutoDismiss
        )

        XCTAssertTrue(
            BannerAutoDismissPolicy.shouldAutoDisarmTermination(
                autoDismissEnabled: true,
                isVoiceOverEnabled: false,
                isRowFocusedOrHovered: false
            )
        )
        XCTAssertFalse(
            BannerAutoDismissPolicy.shouldAutoDisarmTermination(
                autoDismissEnabled: true,
                isVoiceOverEnabled: true,
                isRowFocusedOrHovered: false
            )
        )
        XCTAssertFalse(
            BannerAutoDismissPolicy.shouldAutoDisarmTermination(
                autoDismissEnabled: true,
                isVoiceOverEnabled: false,
                isRowFocusedOrHovered: true
            )
        )
        XCTAssertFalse(
            BannerAutoDismissPolicy.shouldAutoDisarmTermination(
                autoDismissEnabled: false,
                isVoiceOverEnabled: false,
                isRowFocusedOrHovered: false
            )
        )
    }
}

#if os(macOS)
@testable import DeckBarMacOS

@MainActor
private final class MockAnnouncementDispatcher: AccessibilityAnnouncementDispatcher {
    private(set) var announcements: [AccessibilityAnnouncement] = []

    func announce(_ message: String, priority: AccessibilityAnnouncementPriority) {
        announcements.append(AccessibilityAnnouncement(message: message, priority: priority))
    }

    func reset() {
        announcements.removeAll()
    }
}

private struct DummyQuotaNotifier: QuotaAlertSending {
    func send(_ alert: QuotaAlert) async -> Bool { false }
}

private actor StubProcessInspector: ProcessInspecting {
    func sample(includeNetwork: Bool) async -> ProcessResourceSnapshot { .empty }
    func resetBaseline() async {}
    func cancelInFlightWork() async {}
    func terminateProcess(entry: ProcessUsageEntry) async -> ProcessTerminationResult {
        .terminated(processName: entry.name)
    }
}

final class DeckBarAccessibilityIntegrationTests: XCTestCase {
    @MainActor
    private func makeModel(
        dispatcher: MockAnnouncementDispatcher,
        voiceOverEnabled: VoiceOverStatusProvider? = nil,
        userDefaults: UserDefaults,
        volumeDuration: Duration = .milliseconds(80),
        clipboardDuration: Duration = .milliseconds(80),
        processDuration: Duration = .milliseconds(80),
        processInspector: any ProcessInspecting = StubProcessInspector()
    ) -> DeckBarAppModel {
        let quotaHub = AgentQuotaHub(providers: [])
        let tempStore = LicenseKeyFileStore(
            fileURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("DeckBarA11yTest-\(UUID().uuidString)/license.key")
        )
        let licenseController = MacLicenseController(store: tempStore, isGateEnforced: true)
        let resolvedVoiceOver: VoiceOverStatusProvider = voiceOverEnabled ?? { false }
        return DeckBarAppModel(
            coordinator: DeckBarCoordinator(
                displayBackend: MockDisplayBackend(displays: []),
                telemetryBackend: MockTelemetryBackend(snapshot: SystemSnapshot(
                    timestamp: Date(),
                    cpuTotal: 0.2,
                    cpuPerformanceCores: nil,
                    cpuEfficiencyCores: nil,
                    memoryUsedBytes: 1_000,
                    memoryTotalBytes: 2_000,
                    memoryPressure: .normal,
                    diskFreeBytes: 10_000,
                    diskReadBytesPerSec: 0,
                    diskWriteBytesPerSec: 0,
                    cpuTempCelsius: 45,
                    fanRpm: [],
                    systemPowerWatts: nil,
                    netDownBytesPerSec: 0,
                    netUpBytesPerSec: 0
                )),
                powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
                agentQuotaHub: quotaHub
            ),
            agentQuotaHub: quotaHub,
            quotaNotifier: DummyQuotaNotifier(),
            processInspector: processInspector,
            licenseController: licenseController,
            announcementDispatcher: dispatcher,
            isVoiceOverEnabled: resolvedVoiceOver,
            userDefaults: userDefaults,
            volumeFeedbackDuration: volumeDuration,
            clipboardFeedbackDuration: clipboardDuration,
            processFeedbackDuration: processDuration
        )
    }

    @MainActor
    func testAllStatusChannelsAnnounceWithExpectedPrioritiesAndDeduplication() async throws {
        let suite = "DeckBar.a11y.channels.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let dispatcher = MockAnnouncementDispatcher()
        let model = makeModel(dispatcher: dispatcher, userDefaults: defaults)
        defer { model.stop() }

        // 1. errorMessage posts high-priority announcement and deduplicates identical consecutive errors.
        model.errorMessage = "亮度调节失败"
        model.errorMessage = "亮度调节失败"
        XCTAssertEqual(dispatcher.announcements, [
            AccessibilityAnnouncement(message: "亮度调节失败", priority: .high)
        ])
        model.clearError()
        model.errorMessage = "亮度调节失败"
        XCTAssertEqual(dispatcher.announcements.count, 2)

        // 2. volumeFeedback posts medium for success and high for failure.
        dispatcher.reset()
        model.showVolumeFeedback(message: "已推出 Backup", isError: false)
        model.showVolumeFeedback(message: "无法推出 Backup", isError: true)
        XCTAssertEqual(dispatcher.announcements, [
            AccessibilityAnnouncement(message: "已推出 Backup", priority: .medium),
            AccessibilityAnnouncement(message: "无法推出 Backup", priority: .high)
        ])

        // 3. clipboardCopiedFeedback posts medium announcement.
        dispatcher.reset()
        model.showClipboardCopiedFeedback("已复制")
        XCTAssertEqual(dispatcher.announcements, [
            AccessibilityAnnouncement(message: "已复制", priority: .medium)
        ])

        // 4. licenseController.activationError posts high-priority announcement.
        dispatcher.reset()
        let activated = model.activateProLicense("INVALID-KEY")
        XCTAssertFalse(activated)
        XCTAssertNotNil(model.licenseController.activationError)
        XCTAssertEqual(dispatcher.announcements.last?.priority, .high)
        XCTAssertEqual(dispatcher.announcements.last?.message, model.licenseController.activationError)

        // 5. updateState suppresses background non-high noise when popover is closed,
        //    still announces .failed at .high, and announces stages + 25% milestones when open.
        dispatcher.reset()
        model.setPopoverVisible(false)
        model.applyUpdateState(.checking)
        XCTAssertTrue(dispatcher.announcements.isEmpty)

        model.applyUpdateState(.failed(message: "网络不可用"))
        XCTAssertEqual(dispatcher.announcements, [
            AccessibilityAnnouncement(message: "网络不可用", priority: .high)
        ])

        dispatcher.reset()
        model.setPopoverVisible(true)
        let version = SemanticVersion(major: 2, minor: 0, patch: 0)
        model.applyUpdateState(.checking)
        model.applyUpdateState(.downloading(version: version, progress: 0.0))
        model.applyUpdateState(.downloading(version: version, progress: 0.15))
        model.applyUpdateState(.downloading(version: version, progress: 0.25))
        model.applyUpdateState(.verifying(version: version))
        model.applyUpdateState(.installing(version: version))
        XCTAssertEqual(dispatcher.announcements.map(\.priority), [.low, .low, .low, .low, .low])
        XCTAssertTrue(dispatcher.announcements[1].message.contains("0%"))
        XCTAssertTrue(dispatcher.announcements[2].message.contains("25%"))

        // 6. processDrilldown.feedbackBanner announces protected failure (.high) and termination result (.medium).
        dispatcher.reset()
        let protectedEntry = ProcessUsageEntry(
            pid: 500,
            name: "Finder",
            bundleIdentifier: "com.apple.finder",
            cpuPercent: 5,
            memoryBytes: 100_000,
            isCurrentUserOwned: true
        )
        let userEntry = ProcessUsageEntry(
            pid: 9999,
            name: "Worker",
            bundleIdentifier: nil,
            cpuPercent: 10,
            memoryBytes: 200_000,
            isCurrentUserOwned: true
        )
        model.processDrilldown.terminate(protectedEntry)
        XCTAssertEqual(dispatcher.announcements.count, 1)
        XCTAssertEqual(dispatcher.announcements[0].priority, .high)

        model.processDrilldown.terminate(userEntry)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(dispatcher.announcements.count, 2)
        XCTAssertEqual(dispatcher.announcements[1].priority, .medium)
    }

    @MainActor
    func testFeedbackTimersRespectVoiceOverSettingAndHoverFocusPause() async throws {
        let suite = "DeckBar.a11y.timers.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var voiceOverEnabled = false
        let dispatcher = MockAnnouncementDispatcher()
        let model = makeModel(
            dispatcher: dispatcher,
            voiceOverEnabled: { voiceOverEnabled },
            userDefaults: defaults,
            volumeDuration: .milliseconds(60),
            clipboardDuration: .milliseconds(60),
            processDuration: .milliseconds(60)
        )
        defer { model.stop() }

        // Default: auto-dismisses after duration.
        model.showClipboardCopiedFeedback("已复制")
        XCTAssertEqual(model.clipboardCopiedFeedback, "已复制")
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertNil(model.clipboardCopiedFeedback)

        // Paused by hover/focus: remains visible until unpaused.
        model.showVolumeFeedback(message: "已推出磁盘", isError: false)
        model.setVolumeFeedbackPaused(true)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertNotNil(model.volumeFeedback)

        model.setVolumeFeedbackPaused(false)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertNil(model.volumeFeedback)

        // VoiceOver active: banners stay open indefinitely until dismissed.
        voiceOverEnabled = true
        model.showClipboardCopiedFeedback("已复制")
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(model.clipboardCopiedFeedback, "已复制")
        model.clearClipboardCopiedFeedback()
        XCTAssertNil(model.clipboardCopiedFeedback)
        voiceOverEnabled = false

        // User turns off auto-dismissal in Settings: persists and keeps all banners open.
        model.setAutoDismissBanners(false)
        XCTAssertFalse(defaults.bool(forKey: "accessibility.autoDismissBanners"))
        model.showVolumeFeedback(message: "持续提示", isError: false)
        let userEntry = ProcessUsageEntry(
            pid: 8888,
            name: "Worker",
            bundleIdentifier: nil,
            cpuPercent: 10,
            memoryBytes: 200_000,
            isCurrentUserOwned: true
        )
        model.processDrilldown.terminate(userEntry)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertNotNil(model.volumeFeedback)
        XCTAssertNotNil(model.processDrilldown.feedbackBanner)

        // Re-enabling auto-dismissal schedules dismissal for active banners.
        model.setAutoDismissBanners(true)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertNil(model.volumeFeedback)
        XCTAssertNil(model.processDrilldown.feedbackBanner)

        // Process feedback banner also pauses while hovered/focused.
        model.processDrilldown.terminate(userEntry)
        try await Task.sleep(for: .milliseconds(25))
        XCTAssertNotNil(model.processDrilldown.feedbackBanner)
        model.processDrilldown.setFeedbackPaused(true)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertNotNil(model.processDrilldown.feedbackBanner)

        model.processDrilldown.setFeedbackPaused(false)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertNil(model.processDrilldown.feedbackBanner)
    }
}
#endif
