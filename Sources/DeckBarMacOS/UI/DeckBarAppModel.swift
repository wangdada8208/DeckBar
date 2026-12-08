#if os(macOS)
import AppKit
import Observation
import DeckBarCore
import Foundation
import Network
import ServiceManagement

@MainActor @Observable
final class DeckBarAppModel {
    struct TelemetryPresentation: Equatable {
        var snapshot: SystemSnapshot?
        var error: String?
        var cpuHistory: [Double] = []
        var networkDownHistory: [Double] = []
    }

    struct VolumeFeedbackBanner: Equatable {
        let message: String
        let isError: Bool
    }

    let displays = DisplayPresentationList()
    private(set) var telemetry = TelemetryPresentation()
    private(set) var displayError: String?
    private(set) var externalOnlyModeRequested = false
    private(set) var batteryStatus: BatteryStatus?
    private(set) var powerKeep = PowerKeepState()
    private(set) var clamshellArmed = false
    private(set) var clamshellRequested = false
    private(set) var clamshellHelperStatus: ClamshellHelperStatus?
    private(set) var clamshellSafetyExplanation: String?
    private(set) var usbCPorts: [UsbCPortStatus] = []
    private(set) var externalVolumes: [ExternalVolumeInfo] = []
    private(set) var isRefreshingVolumes = false
    private(set) var volumeFeedback: VolumeFeedbackBanner?
    private(set) var bluetoothPeripherals: [BluetoothPeripheralBattery] = []
    private(set) var isRefreshingBluetooth = false
    private(set) var bluetoothLastUpdatedAt: Date?
    private(set) var mouseScrollSettings: MouseScrollSettings
    private(set) var mouseScrollTapStatus: MouseScrollTapStatus = .disabled
    private(set) var isAccessibilityTrusted = false
    private(set) var clipboardEntries: [ClipboardEntry] = []
    private(set) var clipboardSettings: ClipboardSettings
    private(set) var clipboardCopiedFeedback: String?
    private(set) var requestedTab: DeckBarPopoverTabKind = .display
    private(set) var navigationRequestID = 0
    private(set) var clipboardSearchFocusRequestID = 0
    private(set) var agentQuotaSnapshots: [AgentQuotaSnapshot] = []
    private(set) var agentQuotaError: String?
    @ObservationIgnored private var latestState = DeckBarState()
    @ObservationIgnored var onMenuBarChange: (() -> Void)?

    var launchAtLogin: Bool
    var showsMenuBarSummary: Bool
    private(set) var menuBarShowsIcon: Bool
    var enabledMenuBarMetrics: Set<MenuBarMetric>
    var errorMessage: String?
    private(set) var isRefreshingUsbC = false
    private(set) var usbCLastUpdatedAt: Date?
    private(set) var usbCError: String?
    private(set) var updateState: UpdateState = .idle
    private(set) var updateAuthSource: UpdateAuthSource = .none
    private(set) var autoCheckUpdates: Bool
    private(set) var dismissedUpdateTagName: String?
    var hasCompletedOnboarding: Bool {
        didSet {
            UserDefaults.standard.set(hasCompletedOnboarding, forKey: "app.hasCompletedOnboarding")
        }
    }

    var onRequestClosePopover: (() -> Void)?
    var onRequestOpenPopover: (() -> Void)?

    let agentQuotaHub: AgentQuotaHub
    let quotaNotifier: any QuotaAlertSending
    private let coordinator: DeckBarCoordinator
    private let startupDisplayBackend: MacDisplayBackend?
    private let updateService: AppUpdaterService
    private let enablesLiveHardwareMonitors: Bool
    private let polling = MacPollingScheduler()
    private var powerSourceMonitor: MacPowerSourceMonitor?
    private var lifecycleObservers: [(NotificationCenter, NSObjectProtocol)] = []
    private var isRunning = false
    private var systemSleeping = false
    private var screenSleeping = false
    private var sessionInactive = false
    private var samplingSuspended: Bool { systemSleeping || screenSleeping }
    private var reducedSampling: Bool {
        let process = ProcessInfo.processInfo
        return process.isLowPowerModeEnabled || process.thermalState == .serious || process.thermalState == .critical
    }
    private var volumeFeedbackClearTask: Task<Void, Never>?
    private var clipboardFeedbackClearTask: Task<Void, Never>?
    private var nextUpdateCheck: ContinuousClock.Instant?
    private var networkMonitor: NWPathMonitor?
    private var updateConfigurationTask: Task<Void, Never>?
    private var volumeMonitor: MacVolumeMountMonitor?
    private var mouseScrollController: MacMouseScrollController?
    private var clipboardMonitor: MacClipboardMonitor?
    private var hotKeyManager: MacGlobalHotKeyManager?
    @ObservationIgnored private var isPopoverOpen = false
    @ObservationIgnored private var displayedTab: DeckBarPopoverTabKind? = .display
    @ObservationIgnored private var volumesHaveLoaded = false
    @ObservationIgnored private var quotaLastUpdatedAt: Date?
    @ObservationIgnored private var quotaRefreshInProgress = false
    @ObservationIgnored private var needsForcedQuotaRefresh = false
    @ObservationIgnored private var initialLoadTask: Task<Void, Never>?
    @ObservationIgnored private var telemetrySchedule: TelemetrySchedule?

    private struct TelemetrySchedule: Equatable {
        let profile: TelemetryRateProfile
        let demand: TelemetryDemand
        let interval: Duration
    }
    @ObservationIgnored private var optimisticLevels: [LiveControl: NormalizedLevel] = [:]
    private let displayWriter = LatestValueWriter<LiveControl, NormalizedLevel>()

    let airPodsHighStereo: MacAirPodsHighStereoController
    let processDrilldown: SystemProcessDrilldownController

    private enum LiveControl: Hashable, Sendable {
        case brightness(DisplayID)
        case volume(DisplayID)

        var displayID: DisplayID {
            switch self {
            case .brightness(let id), .volume(let id): id
            }
        }
    }

    convenience init() {
        let quotaHub = AgentQuotaHub(providers: MacAgentQuotaProviderFactory.makeDefaultProviders())
        let notifier = MacQuotaNotifier()
        let displayBackend = MacDisplayBackend()
        self.init(
            coordinator: DeckBarCoordinator(
                displayBackend: displayBackend,
                telemetryBackend: MacTelemetryBackend(),
                powerBackend: MacPowerBackend(),
                usbCInspector: UsbCInspectorService(backend: MacUsbCBackend()),
                clamshellBackend: MacClamshellBackend(),
                agentQuotaHub: quotaHub,
                externalVolumeBackend: MacExternalVolumeBackend(),
                bluetoothBatteryBackend: MacBluetoothBatteryBackend()
            ),
            agentQuotaHub: quotaHub,
            quotaNotifier: notifier,
            updateService: Self.makeDefaultUpdateService(),
            startupDisplayBackend: displayBackend,
            enablesLiveHardwareMonitors: true
        )
    }

    init(
        coordinator: DeckBarCoordinator,
        agentQuotaHub: AgentQuotaHub,
        quotaNotifier: any QuotaAlertSending,
        updateService: AppUpdaterService? = nil,
        startupDisplayBackend: MacDisplayBackend? = nil,
        enablesLiveHardwareMonitors: Bool = false,
        processInspector: (any ProcessInspecting)? = nil
    ) {
        self.coordinator = coordinator
        self.startupDisplayBackend = startupDisplayBackend
        self.agentQuotaHub = agentQuotaHub
        self.quotaNotifier = quotaNotifier
        self.updateService = updateService ?? Self.makeDefaultUpdateService()
        self.enablesLiveHardwareMonitors = enablesLiveHardwareMonitors
        airPodsHighStereo = MacAirPodsHighStereoController(defaults: enablesLiveHardwareMonitors ? .standard : nil)
        let resolvedInspector = processInspector ?? (enablesLiveHardwareMonitors ? MacProcessInspector() : NoopProcessInspector())
        processDrilldown = SystemProcessDrilldownController(inspector: resolvedInspector)
        let defaults = UserDefaults.standard
        launchAtLogin = SMAppService.mainApp.status == .enabled
        showsMenuBarSummary = defaults.object(forKey: "menuBar.showsSummary") as? Bool ?? true
        menuBarShowsIcon = defaults.bool(forKey: "menuBar.showsIcon")
        let defaultMetrics: Set<MenuBarMetric> = [.cpu, .network, .quota]
        enabledMenuBarMetrics = Set(MenuBarMetric.allCases.filter { metric in
            defaults.object(forKey: metric.defaultsKey) as? Bool ?? defaultMetrics.contains(metric)
        })
        hasCompletedOnboarding = defaults.object(forKey: "app.hasCompletedOnboarding") as? Bool ?? false
        autoCheckUpdates = defaults.object(forKey: "updates.autoCheckEnabled") as? Bool ?? true
        dismissedUpdateTagName = defaults.string(forKey: "updates.dismissedTagName")

        let reverseScroll = defaults.object(forKey: "mouseScroll.reverseExternal") as? Bool ?? false
        let smoothScroll = defaults.object(forKey: "mouseScroll.smoothEnabled") as? Bool ?? false
        let smoothStrength = defaults.object(forKey: "mouseScroll.smoothStrength") as? Double ?? MouseScrollSettings.defaultStrength
        mouseScrollSettings = MouseScrollSettings(
            reverseExternalMouseScroll: reverseScroll,
            smoothMouseScrollEnabled: smoothScroll,
            smoothScrollStrength: smoothStrength
        )

        let clipboardRecording = defaults.object(forKey: "clipboard.recordingEnabled") as? Bool ?? true
        let clipboardHotKey = defaults.object(forKey: "clipboard.hotKeyEnabled") as? Bool ?? true
        let pasteOnSelect = defaults.object(forKey: "clipboard.pasteOnSelectEnabled") as? Bool ?? false
        clipboardSettings = ClipboardSettings(
            isRecordingEnabled: clipboardRecording,
            hotKeyEnabled: clipboardHotKey,
            pasteOnSelectEnabled: pasteOnSelect
        )
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        installLifecycleObservers()
        if enablesLiveHardwareMonitors {
            startLiveMonitors()
            airPodsHighStereo.start()
        }
        updateConfigurationTask = Task { [weak self] in
            await self?.configureUpdateService()
        }
        updateAutoCheckSchedule()
        initialLoadTask = Task { [weak self] in
            await self?.initialLoad()
        }
        updateTelemetrySchedule()
        updateQuotaSchedule()
        updatePowerSchedule()
        refreshPowerSafety()
    }

    func stop() {
        isRunning = false
        lifecycleObservers.forEach { $0.0.removeObserver($0.1) }
        lifecycleObservers.removeAll()
        powerSourceMonitor?.stop()
        powerSourceMonitor = nil
        polling.stop()
        networkMonitor?.cancel()
        networkMonitor = nil
        systemSleeping = false
        screenSleeping = false
        sessionInactive = false
        airPodsHighStereo.stop()
        processDrilldown.stop()
        initialLoadTask?.cancel()
        volumeFeedbackClearTask?.cancel()
        clipboardFeedbackClearTask?.cancel()
        telemetrySchedule = nil
        volumeFeedbackClearTask = nil
        clipboardFeedbackClearTask = nil
        volumeMonitor?.stop()
        mouseScrollController?.stop()
        clipboardMonitor?.stop()
        hotKeyManager?.stop()
    }

    func prepareForTermination() async {
        stop()
        await displayWriter.waitUntilIdle()
        await coordinator.prepareForTermination()
    }

    func setPopoverVisible(_ visible: Bool) {
        isPopoverOpen = visible
        processDrilldown.setPopoverVisible(visible && !samplingSuspended)
        updateQuotaSchedule()
        updateTelemetrySchedule()
        updateBluetoothSchedule()
        refreshVisibleTab()
    }

    func setProcessCategory(_ category: SystemMetricCategory?) {
        processDrilldown.setActiveCategory(category)
        updateTelemetrySchedule()
    }

    func setDisplayedTab(_ tab: DeckBarPopoverTabKind?) {
        guard displayedTab != tab else { return }
        displayedTab = tab
        updateQuotaSchedule()
        updateTelemetrySchedule()
        updateBluetoothSchedule()
        refreshVisibleTab()
    }

    private func refreshVisibleTab() {
        guard isPopoverOpen, !samplingSuspended else { return }
        switch displayedTab {
        case .peripherals:
            airPodsHighStereo.refreshMicrophonePermission()
            if !volumesHaveLoaded {
                refreshExternalVolumes()
            }
            if usbCLastUpdatedAt.map({ Date().timeIntervalSince($0) >= 60 }) ?? true {
                refreshUsbCPorts()
            }
            if bluetoothLastUpdatedAt.map({ Date().timeIntervalSince($0) >= 30 }) ?? true {
                refreshBluetoothPeripherals(allowAudioFallback: true)
            }
            refreshAccessibilityStatus()
        case .clipboard:
            if clipboardSettings.pasteOnSelectEnabled {
                refreshAccessibilityStatus()
            }
        case .quota where isQuotaStale:
            Task { await performQuotaRefresh(force: false) }
        default:
            break
        }
    }

    private func runCoordinatorAction(_ action: @escaping () async throws -> Void) {
        Task {
            do {
                try await action()
            } catch {
                errorMessage = error.localizedDescription
            }
            await publishState()
        }
    }

    func refreshDisplays() {
        Task {
            await coordinator.handleDisplayConfigurationChanged()
            await publishState()
        }
    }

    func setBrightness(displayID: DisplayID, value: Double) {
        submitLevel(value, for: .brightness(displayID))
    }

    func setVolume(displayID: DisplayID, value: Double) {
        submitLevel(value, for: .volume(displayID))
    }

    func setMuted(displayID: DisplayID, muted: Bool) {
        runCoordinatorAction {
            try await self.coordinator.setMuted(muted, for: displayID)
        }
    }

    func synchronizeBrightness() {
        runCoordinatorAction {
            _ = try await self.coordinator.synchronizeBrightness()
        }
    }

    func setExternalOnlyMode(enabled: Bool) {
        runCoordinatorAction {
            try await self.coordinator.setExternalOnlyMode(enabled: enabled)
        }
    }

    func sleepDisplaysKeepingSystemAwake() {
        onRequestClosePopover?()
        Task {
            try? await Task.sleep(nanoseconds: DisplaySleepSequencePlanner.pointerReleaseSettlingNanoseconds)
            do {
                try await coordinator.sleepDisplaysKeepingSystemAwake()
            } catch {
                errorMessage = error.localizedDescription
            }
            await publishState()
        }
    }

    func setKeepAwakeOff() {
        setSleepMode(.off)
    }

    func setKeepAwakeIndefinite() {
        setSleepMode(.indefinite)
    }

    func setKeepAwakeMinutes(_ minutes: Int) {
        setSleepMode(.timed(until: Date().addingTimeInterval(TimeInterval(minutes * 60))))
    }

    func setKeepAwakeUntilBatteryBelow(_ percent: Int) {
        setSleepMode(.untilBatteryBelow(percent: BatteryPercentage(clamping: percent)))
    }

    func toggleClamshell(enabled: Bool) {
        Task {
            await coordinator.setClamshellEnabled(enabled)
            await publishState()
        }
    }

    func retryClamshellHelperDetection() {
        Task {
            _ = await coordinator.evaluateClamshellSafety()
            await publishState()
        }
    }

    func installClamshellHelper() {
        Task {
            let result = await coordinator.installClamshellHelper()
            await publishState()
            if case .unavailable(let message) = result {
                errorMessage = message
            }
        }
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    func refreshUsbCPorts() {
        Task {
            await performUsbCRefresh()
        }
    }

    func refreshPeripheralsTab() {
        refreshExternalVolumes()
        refreshBluetoothPeripherals(allowAudioFallback: true)
        refreshUsbCPorts()
        refreshAccessibilityStatus()
    }

    func refreshExternalVolumes() {
        Task {
            await performExternalVolumesRefresh()
        }
    }

    func ejectExternalVolume(id: String) {
        Task {
            let result = await coordinator.ejectExternalVolume(id: id)
            await publishState()
            if let result {
                showVolumeFeedback(message: result.message, isError: !result.succeeded)
            }
        }
    }

    func ejectAllExternalVolumes() {
        Task {
            let results = await coordinator.ejectAllExternalVolumes()
            await publishState()
            guard !results.isEmpty else { return }
            let failures = results.filter { !$0.succeeded }
            if failures.isEmpty {
                showVolumeFeedback(message: "已安全推出全部 \(results.count) 个卷", isError: false)
            } else if let firstFailure = failures.first {
                showVolumeFeedback(message: firstFailure.message, isError: true)
            }
        }
    }

    func clearVolumeFeedback() {
        volumeFeedbackClearTask?.cancel()
        volumeFeedbackClearTask = nil
        volumeFeedback = nil
    }

    func refreshBluetoothPeripherals(allowAudioFallback: Bool = true) {
        Task {
            await performBluetoothRefresh(allowAudioFallback: allowAudioFallback)
        }
    }

    func setReverseExternalMouseScroll(_ enabled: Bool) {
        guard mouseScrollSettings.reverseExternalMouseScroll != enabled else { return }
        mouseScrollSettings.reverseExternalMouseScroll = enabled
        UserDefaults.standard.set(enabled, forKey: "mouseScroll.reverseExternal")
        applyMouseScrollConfiguration()
    }

    func setSmoothMouseScrollEnabled(_ enabled: Bool) {
        guard mouseScrollSettings.smoothMouseScrollEnabled != enabled else { return }
        mouseScrollSettings.smoothMouseScrollEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "mouseScroll.smoothEnabled")
        applyMouseScrollConfiguration()
    }

    func setSmoothScrollStrength(_ strength: Double) {
        let clamped = MouseScrollSettings.clampStrength(strength)
        guard abs(mouseScrollSettings.smoothScrollStrength - clamped) > 0.001 else { return }
        mouseScrollSettings.smoothScrollStrength = clamped
        UserDefaults.standard.set(clamped, forKey: "mouseScroll.smoothStrength")
        applyMouseScrollConfiguration()
    }

    func refreshAccessibilityStatus() {
        guard enablesLiveHardwareMonitors else { return }
        let trusted = MacAccessibilityPermission.isTrusted()
        if isAccessibilityTrusted != trusted {
            isAccessibilityTrusted = trusted
        }
        applyMouseScrollConfiguration()
    }

    func openAccessibilitySettings() {
        MacAccessibilityPermission.openSystemSettings()
    }

    func setClipboardRecordingEnabled(_ enabled: Bool) {
        guard clipboardSettings.isRecordingEnabled != enabled else { return }
        clipboardSettings.isRecordingEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "clipboard.recordingEnabled")
        clipboardMonitor?.setRecordingEnabled(enabled)
    }

    func setClipboardHotKeyEnabled(_ enabled: Bool) {
        guard clipboardSettings.hotKeyEnabled != enabled else { return }
        clipboardSettings.hotKeyEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "clipboard.hotKeyEnabled")
        hotKeyManager?.setEnabled(enabled)
    }

    func setClipboardPasteOnSelectEnabled(_ enabled: Bool) {
        guard clipboardSettings.pasteOnSelectEnabled != enabled else { return }
        clipboardSettings.pasteOnSelectEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "clipboard.pasteOnSelectEnabled")
        if enabled {
            refreshAccessibilityStatus()
        }
    }

    func selectClipboardEntry(_ entry: ClipboardEntry) {
        clipboardMonitor?.copyEntryToPasteboard(entry)
        showClipboardCopiedFeedback("已复制")
        if clipboardSettings.pasteOnSelectEnabled, enablesLiveHardwareMonitors, MacAccessibilityPermission.isTrusted() {
            onRequestClosePopover?()
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(100))
                _ = self?.clipboardMonitor?.performDirectPasteIfTrusted()
            }
        }
    }

    func toggleClipboardPin(id: UUID) {
        clipboardMonitor?.togglePin(id: id)
    }

    func deleteClipboardEntry(id: UUID) {
        clipboardMonitor?.delete(id: id)
    }

    func clearUnpinnedClipboardEntries() {
        clipboardMonitor?.clearUnpinned()
    }

    func refreshAgentQuota() {
        Task { await performQuotaRefresh(force: true) }
    }

    private var isQuotaStale: Bool {
        guard let quotaLastUpdatedAt else { return true }
        return Date().timeIntervalSince(quotaLastUpdatedAt) >= AgentQuotaHub.defaultRefreshInterval
    }

    private func performQuotaRefresh(force: Bool) async {
        guard !quotaRefreshInProgress else {
            if force { needsForcedQuotaRefresh = true }
            return
        }
        quotaRefreshInProgress = true
        defer { quotaRefreshInProgress = false }
        var force = force
        repeat {
            needsForcedQuotaRefresh = false
            let beforeCount = latestState.quotaAlerts.count
            _ = await coordinator.refreshAgentQuota(force: force)
            quotaLastUpdatedAt = Date()
            await publishState()
            for alert in latestState.quotaAlerts.dropFirst(beforeCount) {
                _ = await quotaNotifier.send(alert)
            }
            force = needsForcedQuotaRefresh
        } while force && !Task.isCancelled
    }

    func toggleLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func setShowsMenuBarSummary(_ enabled: Bool) {
        guard showsMenuBarSummary != enabled else { return }
        showsMenuBarSummary = enabled
        updateQuotaSchedule()
        UserDefaults.standard.set(enabled, forKey: "menuBar.showsSummary")
        onMenuBarChange?()
        updateTelemetrySchedule()
    }

    func setMenuBarShowsIcon(_ enabled: Bool) {
        guard menuBarShowsIcon != enabled else { return }
        menuBarShowsIcon = enabled
        UserDefaults.standard.set(enabled, forKey: "menuBar.showsIcon")
        onMenuBarChange?()
    }

    func setMenuBarItem(_ item: MenuBarMetric, enabled: Bool) {
        guard enabledMenuBarMetrics.contains(item) != enabled else { return }
        if enabled {
            enabledMenuBarMetrics.insert(item)
        } else {
            enabledMenuBarMetrics.remove(item)
        }
        UserDefaults.standard.set(enabled, forKey: item.defaultsKey)
        updateQuotaSchedule()
        onMenuBarChange?()
        updateTelemetrySchedule()
    }

    func completeOnboarding() {
        hasCompletedOnboarding = true
    }

    func resetOnboarding() {
        hasCompletedOnboarding = false
    }

    func clearError() {
        errorMessage = nil
    }

    func checkForUpdates(manual: Bool) {
        Task {
            await performUpdateCheck(manual: manual)
        }
    }

    func installAvailableUpdate() {
        Task {
            _ = await updateService.installAvailableUpdate()
            updateAuthSource = await updateService.authenticationSource
        }
    }

    func refreshUpdateAuthenticationStatus() {
        Task {
            let authentication = await updateService.refreshAuthentication()
            updateAuthSource = authentication.source
        }
    }

    func setAutoCheckUpdates(_ enabled: Bool) {
        autoCheckUpdates = enabled
        updateAutoCheckSchedule()
        UserDefaults.standard.set(enabled, forKey: "updates.autoCheckEnabled")
        Task {
            await updateService.setAutoCheckEnabled(enabled)
        }
    }

    func saveGitHubToken(_ token: String) {
        Task {
            do {
                try await updateService.saveToken(token)
                updateAuthSource = .keychainToken
            } catch {
                errorMessage = UpdateUserMessage.message(for: error)
            }
        }
    }

    func clearGitHubToken() {
        Task {
            do {
                try await updateService.clearToken()
                updateAuthSource = await updateService.authenticationSource
            } catch {
                errorMessage = UpdateUserMessage.message(for: error)
            }
        }
    }

    func dismissUpdateBanner() {
        guard case .available(let update) = updateState else { return }
        dismissedUpdateTagName = update.tagName
        UserDefaults.standard.set(update.tagName, forKey: "updates.dismissedTagName")
    }

    var shouldShowUpdateBanner: Bool {
        switch updateState {
        case .available(let update):
            return update.tagName != dismissedUpdateTagName
        case .downloading, .verifying, .installing:
            return true
        case .idle, .checking, .upToDate, .failed:
            return false
        }
    }

    var currentVersionDisplay: String {
        MacAppVersionInfo.displayVersion
    }

    var keepAwakeDescription: String {
        switch powerKeep.preventIdleSleep {
        case .off:
            return "关闭"
        case .indefinite:
            return "永久"
        case .timed(let until):
            let minutes = max(0, Int(until.timeIntervalSinceNow / 60))
            return "\(minutes) 分钟"
        case .untilBatteryBelow(let percent):
            return "电量高于 \(percent.value)%"
        }
    }

    func menuBarVisualSnapshot(for metrics: Set<MenuBarMetric>, showsIcon: Bool) -> MenuBarVisualSnapshot {
        MenuBarVisualSnapshot(
            metrics: metrics,
            telemetry: latestState.telemetry,
            quotaRemaining: latestState.agentQuotaMenuSummary?.lowestRemainingPercent,
            showsIcon: showsIcon
        )
    }

    func menuBarSummaryText(for metrics: Set<MenuBarMetric>, tracksTelemetry: Bool = false) -> String {
        let snapshot = tracksTelemetry ? telemetry.snapshot : latestState.telemetry
        guard !metrics.isEmpty, let telemetry = snapshot else { return "" }
        let memoryFraction: Double? = telemetry.memoryTotalBytes > 0
            ? Double(telemetry.memoryUsedBytes) / Double(telemetry.memoryTotalBytes)
            : nil
        return MenuBarSummaryFormatter.text(
            input: MenuBarSummaryInput(
                cpuFraction: telemetry.cpuTotal,
                networkDownBytesPerSecond: telemetry.netDownBytesPerSec,
                memoryFraction: memoryFraction,
                temperatureCelsius: telemetry.cpuTempCelsius,
                quotaRemainingPercent: latestState.agentQuotaMenuSummary?.lowestRemainingPercent
            ),
            enabledMetrics: metrics
        )
    }


    private static func makeDefaultUpdateService() -> AppUpdaterService {
        AppUpdaterService(
            currentVersion: MacAppVersionInfo.semanticVersion,
            networkBackend: MacUpdateNetworkBackend(),
            installerBackend: MacUpdateInstallerBackend(),
            authProvider: MacUpdateAuthProvider()
        )
    }

    private func configureUpdateService() async {
        await updateService.setAutoCheckEnabled(autoCheckUpdates)
        await updateService.setStateObserver { [weak self] newState in
            Task { @MainActor in
                self?.updateState = newState
            }
        }
        await updateService.setFinishInstallationHandler { [weak self] in
            guard let self else { return }
            await self.prepareForTermination()
            await MainActor.run {
                NSApp.terminate(nil)
            }
        }
        let authentication = await updateService.refreshAuthentication()
        updateAuthSource = authentication.source
    }

    private func performUpdateCheck(manual: Bool) async {
        _ = await updateService.checkForUpdates(manual: manual)
        updateAuthSource = await updateService.authenticationSource
    }

    private func setSleepMode(_ mode: SleepKeepMode) {
        Task {
            do {
                try await coordinator.setSleepKeepMode(mode)
            } catch {
                errorMessage = error.localizedDescription
            }
            await publishState()
        }
    }

    private func submitLevel(_ value: Double, for control: LiveControl) {
        guard let card = displays.cards.first(where: { $0.id == control.displayID }) else { return }
        let level = NormalizedLevel(value)
        if optimisticLevels[control] == level { return }
        optimisticLevels[control] = level
        card.apply(withOptimisticLevels(card.item))
        displayWriter.submit(level, for: control) { [weak self] control, level in
            guard let self else { return false }
            do {
                switch control {
                case .brightness(let id): try await coordinator.setBrightness(level, for: id)
                case .volume(let id): try await coordinator.setVolume(level, for: id)
                }
                await publishState()
                return true
            } catch {
                errorMessage = error.localizedDescription
                await publishState()
                return false
            }
        } didDrain: { [weak self] control in
            guard let self else { return }
            optimisticLevels[control] = nil
            if let item = latestState.displays.first(where: { $0.id == control.displayID }),
               let card = displays.cards.first(where: { $0.id == control.displayID }) {
                card.apply(withOptimisticLevels(item))
            }
        }
    }

    private func withOptimisticLevels(_ item: DisplayItem) -> DisplayItem {
        var item = item
        if let level = optimisticLevels[.brightness(item.id)] { item.brightness = level }
        if let level = optimisticLevels[.volume(item.id)], item.supportsVolume { item.volume = level }
        return item
    }

    private func performUsbCRefresh() async {
        guard !isRefreshingUsbC else { return }
        isRefreshingUsbC = true
        defer { isRefreshingUsbC = false }
        _ = await coordinator.refreshUsbCPorts()
        usbCLastUpdatedAt = Date()
        await publishState()
    }

    private func performExternalVolumesRefresh() async {
        guard !isRefreshingVolumes else { return }
        isRefreshingVolumes = true
        defer { isRefreshingVolumes = false }
        _ = await coordinator.refreshExternalVolumes()
        volumesHaveLoaded = true
        await publishState()
    }

    private func performBluetoothRefresh(allowAudioFallback: Bool) async {
        guard !isRefreshingBluetooth else { return }
        isRefreshingBluetooth = true
        defer { isRefreshingBluetooth = false }
        _ = await coordinator.refreshBluetoothPeripherals(allowAudioFallback: allowAudioFallback)
        bluetoothLastUpdatedAt = Date()
        await publishState()
    }

    private func initialLoad() async {
        await loadDisplays()
    }

    private func startLiveMonitors() {
        if volumeMonitor == nil {
            volumeMonitor = MacVolumeMountMonitor { [weak self] in
                self?.refreshExternalVolumes()
            }
        }
        volumeMonitor?.start()

        if mouseScrollController == nil {
            mouseScrollController = MacMouseScrollController()
        }
        isAccessibilityTrusted = MacAccessibilityPermission.isTrusted()
        applyMouseScrollConfiguration()

        if clipboardMonitor == nil {
            clipboardMonitor = MacClipboardMonitor { [weak self] entries in
                self?.updateClipboardEntries(entries)
            }
        }
        clipboardMonitor?.setRecordingEnabled(clipboardSettings.isRecordingEnabled)

        if hotKeyManager == nil {
            hotKeyManager = MacGlobalHotKeyManager { [weak self] in
                self?.handleClipboardHotKeyTriggered()
            }
        }
        hotKeyManager?.setEnabled(clipboardSettings.hotKeyEnabled)
    }

    private func applyMouseScrollConfiguration() {
        guard enablesLiveHardwareMonitors, let mouseScrollController else {
            let expected: MouseScrollTapStatus = mouseScrollSettings.requiresEventTap
                ? (isAccessibilityTrusted ? .active : .needsAccessibilityPermission)
                : .disabled
            if mouseScrollTapStatus != expected {
                mouseScrollTapStatus = expected
            }
            return
        }
        let status = mouseScrollController.configure(settings: mouseScrollSettings)
        if mouseScrollTapStatus != status {
            mouseScrollTapStatus = status
        }
        let trusted = MacAccessibilityPermission.isTrusted()
        if isAccessibilityTrusted != trusted {
            isAccessibilityTrusted = trusted
        }
    }

    private func updateClipboardEntries(_ entries: [ClipboardEntry]) {
        if clipboardEntries != entries {
            clipboardEntries = entries
        }
    }

    private func handleClipboardHotKeyTriggered() {
        requestedTab = .clipboard
        navigationRequestID &+= 1
        clipboardSearchFocusRequestID &+= 1
        onRequestOpenPopover?()
    }

    private func showVolumeFeedback(message: String, isError: Bool) {
        volumeFeedbackClearTask?.cancel()
        volumeFeedback = VolumeFeedbackBanner(message: message, isError: isError)
        volumeFeedbackClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.volumeFeedback = nil
        }
    }

    private func showClipboardCopiedFeedback(_ message: String) {
        clipboardFeedbackClearTask?.cancel()
        clipboardCopiedFeedback = message
        clipboardFeedbackClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.clipboardCopiedFeedback = nil
        }
    }

    private func updateBluetoothSchedule() {
        guard isRunning, enablesLiveHardwareMonitors, !samplingSuspended, isPopoverOpen, displayedTab == .peripherals else {
            polling.cancel(.bluetooth)
            return
        }
        polling.schedule(.bluetooth, every: .seconds(45), tolerance: .seconds(12), firstDelay: .seconds(45)) { [weak self] in
            await self?.performBluetoothRefresh(allowAudioFallback: true)
        }
    }

    private func loadDisplays() async {
        if let startupDisplayBackend {
            let builtInDisplays = await startupDisplayBackend.loadBuiltInDisplays()
            await coordinator.seedDisplays(builtInDisplays)
            await publishState()
        }
        _ = await coordinator.refreshDisplays()
        await publishState()
    }

    private func updateTelemetrySchedule() {
        let safetyNeedsTemperature = latestState.clamshellRequested || latestState.clamshellArmed
            || latestState.powerKeep.preventIdleSleep != .off
        let isSystemVisible = isPopoverOpen && displayedTab == .system && !samplingSuspended
        let metrics: Set<MenuBarMetric> = showsMenuBarSummary && !samplingSuspended ? enabledMenuBarMetrics : []
        var demand = TelemetryDemand.menuBar(metrics)
        if isSystemVisible {
            switch processDrilldown.activeCategory {
            case .cpu: demand.insert(.cpu)
            case .memory: demand.insert(.memory)
            case .network: demand.insert(.network)
            case .disk: demand.insert(.disk)
            case nil: demand.formUnion(.system)
            }
        }
        if safetyNeedsTemperature && !systemSleeping { demand.insert(.temperature) }
        updateNetworkMonitor(needed: isRunning && demand.contains(.network))
        guard isRunning, !demand.isEmpty else {
            polling.cancel(.telemetry)
            telemetrySchedule = nil
            return
        }

        let context = TelemetryPresentationContext(
            isPopoverOpen: isSystemVisible,
            showsMenuBarSummary: !metrics.isEmpty,
            needsTemperature: demand.contains(.temperature)
        )
        let profile = TelemetryRatePolicy.profile(for: context)
        let lowPriority = !safetyNeedsTemperature && !isSystemVisible && reducedSampling
        let interval = Duration.seconds(profile.interval * (lowPriority ? 2 : 1))
        let schedule = TelemetrySchedule(profile: profile, demand: demand, interval: interval)
        guard telemetrySchedule != schedule else { return }
        var reset = schedule.demand.subtracting(telemetrySchedule?.demand ?? [])
        telemetrySchedule = schedule
        let tolerance = interval * (isSystemVisible ? 0.2 : 0.35)
        polling.schedule(.telemetry, every: interval, tolerance: tolerance, replacing: true) { [weak self] in
            guard let self else { return }
            if !reset.isEmpty {
                await coordinator.invalidateRateBaselines(for: reset)
                reset = []
            }
            await coordinator.refreshTelemetry(demand: demand, presentation: context)
            guard !Task.isCancelled else { return }
            await publishState()
        }
    }

    private func updateNetworkMonitor(needed: Bool) {
        guard enablesLiveHardwareMonitors, needed else {
            networkMonitor?.cancel()
            networkMonitor = nil
            return
        }
        guard networkMonitor == nil else { return }
        let monitor = NWPathMonitor()
        let coordinator = self.coordinator
        monitor.pathUpdateHandler = { _ in
            Task { await coordinator.invalidateRateBaselines(for: .network) }
        }
        networkMonitor = monitor
        monitor.start(queue: DispatchQueue.global(qos: .utility))
    }

    private func updateAutoCheckSchedule() {
        guard isRunning, autoCheckUpdates, !samplingSuspended else {
            polling.cancel(.updates)
            return
        }
        let now = ContinuousClock.now
        let delay = nextUpdateCheck.map { max(.zero, now.duration(to: $0)) } ?? .seconds(5)
        polling.schedule(.updates, every: .seconds(21_600), tolerance: .seconds(900), firstDelay: delay) { [weak self] in
            guard let self else { return }
            await self.performUpdateCheck(manual: false)
            self.nextUpdateCheck = ContinuousClock.now + .seconds(21_600)
        }
    }

    private func updateQuotaSchedule() {
        let visible = isPopoverOpen && displayedTab == .quota
        let menu = showsMenuBarSummary && enabledMenuBarMetrics.contains(.quota)
        guard isRunning, !samplingSuspended, visible || menu else {
            polling.cancel(.quota)
            return
        }
        let interval = AgentQuotaHub.defaultRefreshInterval
        let elapsed = quotaLastUpdatedAt.map { Date().timeIntervalSince($0) } ?? interval
        polling.schedule(.quota, every: .seconds(interval), tolerance: .seconds(30),
                         firstDelay: .seconds(max(0, interval - elapsed))) { [weak self] in
            guard let self, self.isQuotaStale else { return }
            await self.performQuotaRefresh(force: false)
        }
    }

    private func updatePowerSchedule() {
        let needsSafety = latestState.clamshellRequested || latestState.clamshellArmed
            || latestState.powerKeep.preventIdleSleep != .off
        guard isRunning, needsSafety, !systemSleeping else {
            polling.cancel(.power)
            return
        }
        polling.schedule(.power, every: .seconds(10), tolerance: .seconds(2)) { [weak self] in
            await self?.checkPowerSafety()
        }
    }

    private func checkPowerSafety() async {
        _ = await coordinator.evaluatePowerSafety()
        await publishState()
    }

    private func refreshPowerSafety() {
        guard isRunning, !systemSleeping else { return }
        Task { [weak self] in await self?.checkPowerSafety() }
    }

    private func installLifecycleObservers() {
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.willSleepNotification) { model in
            model.systemSleeping = true
            model.updateSampling()
        }
        observe(workspace, NSWorkspace.didWakeNotification) { model in
            model.systemSleeping = false
            model.updateSampling()
        }
        observe(workspace, NSWorkspace.screensDidSleepNotification) { model in
            model.screenSleeping = true
            model.updateSampling()
        }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { model in
            model.screenSleeping = false
            model.updateSampling()
        }
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification) { model in
            model.sessionInactive = true
            model.updateSampling()
        }
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { model in
            model.sessionInactive = false
            model.updateSampling()
        }
        let distributed = DistributedNotificationCenter.default()
        observe(distributed, Notification.Name("com.apple.screenIsLocked")) { model in
            model.sessionInactive = true
            model.updateSampling()
        }
        observe(distributed, Notification.Name("com.apple.screenIsUnlocked")) { model in
            model.sessionInactive = false
            model.updateSampling()
        }
        observe(.default, .NSProcessInfoPowerStateDidChange) { $0.updateSampling() }
        observe(.default, ProcessInfo.thermalStateDidChangeNotification) { $0.updateSampling() }

        if enablesLiveHardwareMonitors {
            let monitor = MacPowerSourceMonitor { [weak self] in self?.refreshPowerSafety() }
            powerSourceMonitor = monitor
            monitor.start()
        }
    }

    private func observe(
        _ center: NotificationCenter, _ name: Notification.Name,
        action: @escaping @MainActor @Sendable (DeckBarAppModel) -> Void
    ) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isRunning else { return }
                action(self)
            }
        }
        lifecycleObservers.append((center, token))
    }

    private func updateSampling() {
        clipboardMonitor?.setPollingState(suspended: samplingSuspended, sessionInactive: sessionInactive)
        processDrilldown.setPopoverVisible(isPopoverOpen && !samplingSuspended)
        updateTelemetrySchedule()
        updatePowerSchedule()
        updateQuotaSchedule()
        updateBluetoothSchedule()
        updateAutoCheckSchedule()
        refreshVisibleTab()
        if !samplingSuspended { refreshPowerSafety() }
    }

    private func publishState() async {
        let newState = await coordinator.state
        let oldState = latestState
        latestState = newState
        if oldState.displays != newState.displays { displays.apply(newState.displays.map(withOptimisticLevels)) }
        if displayError != newState.displayError { displayError = newState.displayError }
        if externalOnlyModeRequested != newState.externalOnlyModeRequested { externalOnlyModeRequested = newState.externalOnlyModeRequested }
        if batteryStatus != newState.batteryStatus { batteryStatus = newState.batteryStatus }
        if powerKeep != newState.powerKeep { powerKeep = newState.powerKeep }
        if clamshellArmed != newState.clamshellArmed { clamshellArmed = newState.clamshellArmed }
        if clamshellRequested != newState.clamshellRequested { clamshellRequested = newState.clamshellRequested }
        if clamshellHelperStatus != newState.clamshellHelperStatus { clamshellHelperStatus = newState.clamshellHelperStatus }
        if clamshellSafetyExplanation != newState.clamshellSafetyExplanation { clamshellSafetyExplanation = newState.clamshellSafetyExplanation }
        if usbCPorts != newState.usbCPorts { usbCPorts = newState.usbCPorts }
        if usbCError != newState.usbCError { usbCError = newState.usbCError }
        if externalVolumes != newState.externalVolumes { externalVolumes = newState.externalVolumes }
        if bluetoothPeripherals != newState.bluetoothPeripherals { bluetoothPeripherals = newState.bluetoothPeripherals }
        if agentQuotaSnapshots != newState.agentQuotaSnapshots { agentQuotaSnapshots = newState.agentQuotaSnapshots }
        if agentQuotaError != newState.agentQuotaError { agentQuotaError = newState.agentQuotaError }

        if telemetry.snapshot != newState.telemetry || telemetry.error != newState.telemetryError {
            var updated = telemetry
            if let sample = newState.telemetry, updated.snapshot != sample {
                append(&updated.cpuHistory, value: sample.cpuTotal)
                append(&updated.networkDownHistory, value: Double(sample.netDownBytesPerSec))
            }
            updated.snapshot = newState.telemetry
            updated.error = newState.telemetryError
            telemetry = updated
        }
        if showsMenuBarSummary {
            let metrics = enabledMenuBarMetrics
            let oldMenu = MenuBarVisualSnapshot(metrics: metrics, telemetry: oldState.telemetry,
                                                quotaRemaining: oldState.agentQuotaMenuSummary?.lowestRemainingPercent,
                                                showsIcon: menuBarShowsIcon)
            let newMenu = MenuBarVisualSnapshot(metrics: metrics, telemetry: newState.telemetry,
                                                quotaRemaining: newState.agentQuotaMenuSummary?.lowestRemainingPercent,
                                                showsIcon: menuBarShowsIcon)
            if oldMenu != newMenu { onMenuBarChange?() }
        }
        if oldState.clamshellRequested != newState.clamshellRequested
            || oldState.clamshellArmed != newState.clamshellArmed || oldState.powerKeep != newState.powerKeep {
            updateTelemetrySchedule()
            updatePowerSchedule()
        }
    }

    private func append(_ history: inout [Double], value: Double) {
        history.append(value)
        if history.count > 40 {
            history.removeFirst(history.count - 40)
        }
    }
}

extension MenuBarMetric {
    var defaultsKey: String {
        switch self {
        case .cpu: "menuBar.showsCPU"
        case .network: "menuBar.showsNetwork"
        case .memory: "menuBar.showsMemory"
        case .temperature: "menuBar.showsTemperature"
        case .quota: "menuBar.showsQuota"
        }
    }

    var title: String {
        switch self {
        case .cpu: "CPU"
        case .network: "网速"
        case .memory: "内存"
        case .temperature: "温度"
        case .quota: "额度"
        }
    }
}
#endif
