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
    private(set) var clamshellError: String?
    private(set) var powerError: String?
    private(set) var usbCPorts: [UsbCPortStatus] = []
    private(set) var externalVolumes: [ExternalVolumeInfo] = []
    private(set) var isRefreshingVolumes = false
    private(set) var volumeFeedback: VolumeFeedbackBanner?
    private var scannedBluetoothDevices: [BluetoothPeripheralBattery] = []
    var bluetoothPeripherals: [BluetoothPeripheralBattery] {
        BluetoothBatteryParser.addingAudioDevices(airPodsHighStereo.audioNames, to: scannedBluetoothDevices)
    }
    private(set) var isRefreshingBluetooth = false
    private(set) var mouseScrollSettings: MouseScrollSettings
    private(set) var mouseScrollTapStatus: MouseScrollTapStatus = .disabled
    private(set) var displayControlSettings: DisplayControlSettings
    private(set) var mediaKeyTapStatus: MediaKeyTapStatus = .disabled
    private(set) var isAccessibilityTrusted = false
    private(set) var clipboardEntries: [ClipboardEntry] = []
    private(set) var clipboardSettings: ClipboardSettings
    private(set) var clipboardCopiedFeedback: String?
    private(set) var requestedTab: DeckBarPopoverTabKind = .display
    private(set) var navigationRequestID = 0
    private(set) var clipboardSearchFocusRequestID = 0
    var clipboardSearchText = ""
    var showUninstalledAgentQuotas = false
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
    private let quotaNotifier: any QuotaAlertSending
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
    private var feedbackTasks: [FeedbackChannel: Task<Void, Never>] = [:]
    private var nextUpdateCheck: ContinuousClock.Instant?
    private var networkMonitor: NWPathMonitor?
    private var updateConfigurationTask: Task<Void, Never>?
    private var volumeMonitor: MacVolumeMountMonitor?
    private var mouseScrollController: MacMouseScrollController?
    private var mediaKeyController: MacMediaKeyController?
    private var osdWindowController: DisplayOSDWindowController?
    private let nativeBrightnessReader: NativeBrightnessController?
    private var clipboardMonitor: MacClipboardMonitor?
    private var hotKeyManager: MacGlobalHotKeyManager?
    private(set) var isPopoverOpen = false
    @ObservationIgnored private var handledClipboardSearchFocusRequestID = 0
    @ObservationIgnored private var displayedTab: DeckBarPopoverTabKind? = .display
    @ObservationIgnored private var volumesHaveLoaded = false
    @ObservationIgnored private var quotaLastUpdatedAt: Date?
    @ObservationIgnored private var quotaRefreshInProgress = false
    @ObservationIgnored private var needsForcedQuotaRefresh = false
    @ObservationIgnored private var initialLoadTask: Task<Void, Never>?
    @ObservationIgnored private var telemetrySchedule: TelemetrySchedule?
    @ObservationIgnored private var backgroundTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var publishInFlight = false
    @ObservationIgnored private var publishPending = false
    @ObservationIgnored private(set) var lastAppliedRevision: UInt64 = 0
    @ObservationIgnored private var usbCLastUpdatedAt: Date?
    private(set) var bluetoothLastUpdatedAt: Date?

    private struct TelemetrySchedule: Equatable {
        let profile: TelemetryRateProfile
        let demand: TelemetryDemand
        let interval: Duration
    }
    @ObservationIgnored private var optimisticLevels: [LiveControl: NormalizedLevel] = [:]
    @ObservationIgnored private var optimisticMutes: [DisplayID: Bool] = [:]
    @ObservationIgnored private var brightnessSyncEngine = ContinuousBrightnessSyncEngine()
    private let displayWriter = LatestValueWriter<LiveControl, NormalizedLevel>()

    let airPodsHighStereo: MacAirPodsHighStereoController
    let protectionIndicator: MacProtectionIndicatorController
    let processDrilldown: SystemProcessDrilldownController
    let licenseController: MacLicenseController
    private(set) var openSettingsRequestID = 0
    private(set) var promptedProFeature: DeckBarFeature?

    var featureGate: DeckBarFeatureGate { licenseController.featureGate }
    var isProUnlocked: Bool { featureGate.isProUnlocked }

    func isFeatureUnlocked(_ feature: DeckBarFeature) -> Bool {
        featureGate.isUnlocked(feature)
    }

    func presentProPrompt(for feature: DeckBarFeature) {
        guard !isFeatureUnlocked(feature) else { return }
        licenseController.clearActivationError()
        promptedProFeature = feature
    }

    func dismissProPrompt() {
        promptedProFeature = nil
        licenseController.clearActivationError()
    }

    @discardableResult
    func activateProLicense(_ key: String) -> Bool {
        let ok = licenseController.activate(key: key)
        if ok {
            promptedProFeature = nil
            applyMouseScrollConfiguration()
            onMenuBarChange?()
            refreshSchedules()
        }
        return ok
    }

    func deactivateProLicense() {
        licenseController.deactivate()
        if !isFeatureUnlocked(.agentQuota), displayedTab == .quota {
            displayedTab = .display
        }
        applyMouseScrollConfiguration()
        onMenuBarChange?()
        refreshSchedules()
    }

    func openProPurchasePage() {
        guard let url = URL(string: DeckBarLicenseConstants.purchaseURLString) else { return }
        NSWorkspace.shared.open(url)
    }

    func requestOpenSettings() {
        openSettingsRequestID &+= 1
    }

    var visibleClipboardEntries: [ClipboardEntry] {
        let maxCount = featureGate.maxClipboardEntries
        if clipboardEntries.count <= maxCount {
            return clipboardEntries
        }
        return Array(clipboardEntries.prefix(maxCount))
    }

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
        processInspector: (any ProcessInspecting)? = nil,
        licenseController: MacLicenseController? = nil
    ) {
        self.coordinator = coordinator
        self.startupDisplayBackend = startupDisplayBackend
        self.agentQuotaHub = agentQuotaHub
        self.quotaNotifier = quotaNotifier
        self.updateService = updateService ?? Self.makeDefaultUpdateService()
        self.enablesLiveHardwareMonitors = enablesLiveHardwareMonitors
        self.nativeBrightnessReader = enablesLiveHardwareMonitors ? NativeBrightnessController() : nil
        let resolvedLicenseController = licenseController ?? MacLicenseController()
        self.licenseController = resolvedLicenseController
        airPodsHighStereo = MacAirPodsHighStereoController(defaults: enablesLiveHardwareMonitors ? .standard : nil)
        protectionIndicator = MacProtectionIndicatorController(
            defaults: enablesLiveHardwareMonitors ? .standard : nil,
            enablesLiveMonitoring: enablesLiveHardwareMonitors
        )
        let resolvedInspector = processInspector ?? (enablesLiveHardwareMonitors ? MacProcessInspector() : NoopProcessInspector())
        processDrilldown = SystemProcessDrilldownController(inspector: resolvedInspector)
        let defaults = UserDefaults.standard
        launchAtLogin = SMAppService.mainApp.status == .enabled
        showsMenuBarSummary = defaults.object(forKey: "menuBar.showsSummary") as? Bool ?? true
        menuBarShowsIcon = defaults.bool(forKey: "menuBar.showsIcon")
        let defaultMetrics: Set<MenuBarMetric> = resolvedLicenseController.isUnlocked(.agentQuota)
            ? [.cpu, .network, .quota]
            : [.cpu, .network]
        enabledMenuBarMetrics = Set(MenuBarMetric.allCases.filter { metric in
            defaults.object(forKey: metric.defaultsKey) as? Bool ?? defaultMetrics.contains(metric)
        })
        hasCompletedOnboarding = defaults.object(forKey: "app.hasCompletedOnboarding") as? Bool ?? false
        autoCheckUpdates = defaults.object(forKey: "updates.autoCheckEnabled") as? Bool ?? true
        dismissedUpdateTagName = defaults.string(forKey: "updates.dismissedTagName")

        mouseScrollSettings = MouseScrollSettings(
            reverseExternalMouseScroll: Self.boolDefault(defaults, "mouseScroll.reverseExternal", fallback: false),
            smoothMouseScrollEnabled: Self.boolDefault(defaults, "mouseScroll.smoothEnabled", fallback: false),
            smoothScrollStrength: defaults.object(forKey: "mouseScroll.smoothStrength") as? Double ?? MouseScrollSettings.defaultStrength
        )
        let savedTargetMode = defaults.string(forKey: "displayControl.mediaKeyTargetMode")
            .flatMap(DisplayMediaKeyTargetMode.init(rawValue:)) ?? .displayUnderPointer
        displayControlSettings = DisplayControlSettings(
            mediaKeysEnabled: Self.boolDefault(defaults, "displayControl.mediaKeysEnabled", fallback: false),
            mediaKeyTargetMode: savedTargetMode,
            floatingOSDEnabled: Self.boolDefault(defaults, "displayControl.floatingOSDEnabled", fallback: true),
            continuousBrightnessSyncEnabled: Self.boolDefault(defaults, "displayControl.continuousBrightnessSyncEnabled", fallback: false)
        )
        clipboardSettings = ClipboardSettings(
            isRecordingEnabled: Self.boolDefault(defaults, "clipboard.recordingEnabled", fallback: true),
            hotKeyEnabled: Self.boolDefault(defaults, "clipboard.hotKeyEnabled", fallback: true),
            pasteOnSelectEnabled: Self.boolDefault(defaults, "clipboard.pasteOnSelectEnabled", fallback: false)
        )
    }

    private static func boolDefault(_ defaults: UserDefaults, _ key: String, fallback: Bool) -> Bool {
        defaults.object(forKey: key) as? Bool ?? fallback
    }

    func start() {
        guard !isRunning else { return }
        trackBackgroundTask(initialLoadTask)
        initialLoadTask = nil
        isRunning = true
        installLifecycleObservers()
        if enablesLiveHardwareMonitors {
            startLiveMonitors()
            airPodsHighStereo.start()
            protectionIndicator.start()
        }
        // Update wiring is deferred off the cold-start path: configuring the
        // service must not synchronously resolve keychain/gh authentication.
        // `AppUpdaterService` re-authenticates lazily on first networking,
        // and Settings re-checks on appear.
        updateConfigurationTask = Task { [weak self] in
            await self?.configureUpdateService()
        }
        updateAutoCheckSchedule()
        initialLoadTask = Task { [weak self] in
            await self?.loadDisplays()
        }
        refreshSchedules()
        refreshPowerSafety()
    }

    /// Registers an unstructured background task so `stop()` can cancel it.
    /// Tasks remove themselves from the registry when they finish.
    @discardableResult
    private func trackBackgroundTask(_ task: Task<Void, Never>?) -> Task<Void, Never>? {
        guard let task else { return nil }
        backgroundTasks.append(task)
        return task
    }

    private func spawn(@_implicitSelfCapture _ body: @escaping @MainActor () async -> Void) {
        // Two-step declaration: the closure removes its own task from the
        // registry, but `let task = Task { ... task ... }` is rejected by
        // the Swift 6 compiler (captures before declaration).
        var task: Task<Void, Never>!
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            await body()
            // The task being removed cannot have finished yet when body()
            // returns to this line, but stay defensive against the IUO.
            if let finishedTask = task {
                backgroundTasks.removeAll { $0 == finishedTask }
            }
        }
        trackBackgroundTask(task)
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
        protectionIndicator.stop()
        processDrilldown.stop()
        updateConfigurationTask?.cancel()
        updateConfigurationTask = nil
        initialLoadTask?.cancel()
        initialLoadTask = nil
        for task in backgroundTasks { task.cancel() }
        backgroundTasks.removeAll()
        for task in feedbackTasks.values { task.cancel() }
        feedbackTasks.removeAll()
        telemetrySchedule = nil
        publishInFlight = false
        publishPending = false
        volumeMonitor?.stop()
        mouseScrollController?.stop()
        mediaKeyController?.stop()
        osdWindowController?.hideAll()
        brightnessSyncEngine.reset()
        clipboardMonitor?.stop()
        hotKeyManager?.stop()
    }

    @discardableResult
    func prepareForTermination() async -> Bool {
        // Stop accepting new publishes first, then drain in-flight writes
        // (bounded) before asking the coordinator to disarm/restore.
        isRunning = false
        await displayWriter.waitUntilIdle(timeout: .seconds(2))
        await coordinator.prepareForTermination()
        stop()
        return true
    }

    func setPopoverVisible(_ visible: Bool) {
        if isPopoverOpen != visible {
            isPopoverOpen = visible
        }
        // Opening the popover is user interaction with a running app, so the
        // system cannot still be asleep: reconcile a missed didWake instead
        // of leaving samplingSuspended stuck on.
        if visible, systemSleeping { systemSleeping = false }
        processDrilldown.setPopoverVisible(visible && !samplingSuspended)
        refreshSchedules()
        refreshVisibleTab()
    }

    func setProcessCategory(_ category: SystemMetricCategory?) {
        processDrilldown.setActiveCategory(category)
        updateTelemetrySchedule()
    }

    func setDisplayedTab(_ tab: DeckBarPopoverTabKind?) {
        guard displayedTab != tab else { return }
        displayedTab = tab
        refreshSchedules()
        refreshVisibleTab()
    }

    private func refreshVisibleTab() {
        guard isPopoverOpen, !samplingSuspended else { return }
        switch displayedTab {
        case .peripherals:
            airPodsHighStereo.refreshMicrophonePermission()
            airPodsHighStereo.refreshRouting()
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
        case .quota where isFeatureUnlocked(.agentQuota) && isQuotaStale:
            spawn { await performQuotaRefresh(force: false) }
        default:
            break
        }
    }

    private func runCoordinatorAction(@_implicitSelfCapture _ action: @escaping () async throws -> Void) {
        spawn {
            do {
                try await action()
            } catch {
                errorMessage = DeckBarErrorFormatter.message(for: error)
            }
            await publishState()
        }
    }

    func refreshDisplays() {
        spawn {
            await coordinator.handleDisplayConfigurationChanged()
            await publishState()
        }
    }

    func refreshTelemetry() {
        spawn {
            let context = TelemetryPresentationContext(
                isPopoverOpen: isPopoverOpen && displayedTab == .system && !samplingSuspended,
                showsMenuBarSummary: showsMenuBarSummary && !samplingSuspended && !enabledMenuBarMetrics.isEmpty,
                needsTemperature: true
            )
            await coordinator.refreshTelemetry(demand: .system, presentation: context)
            await publishState()
        }
    }

    func refreshPowerSource() {
        spawn {
            await coordinator.refreshPowerSource()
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
        optimisticMutes[displayID] = muted
        if let card = displays.cards.first(where: { $0.id == displayID }) {
            card.apply(withOptimisticLevels(card.item))
        }
        spawn {
            do {
                try await coordinator.setMuted(muted, for: displayID)
            } catch {
                errorMessage = DeckBarErrorFormatter.message(for: error, domain: .display)
            }
            optimisticMutes[displayID] = nil
            await publishState()
            if let item = latestState.displays.first(where: { $0.id == displayID }),
               let card = displays.cards.first(where: { $0.id == displayID }) {
                card.apply(withOptimisticLevels(item))
            }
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
        spawn {
            try? await Task.sleep(for: .nanoseconds(DisplaySleepSequencePlanner.pointerReleaseSettlingNanoseconds))
            do {
                try await coordinator.sleepDisplaysKeepingSystemAwake()
            } catch {
                errorMessage = DeckBarErrorFormatter.message(for: error, domain: .power)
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
        if enabled && !isFeatureUnlocked(.clamshellKeepAwake) {
            presentProPrompt(for: .clamshellKeepAwake)
            return
        }
        runCoordinatorAction { try await self.coordinator.setClamshellEnabled(enabled) }
    }

    func retryClamshellHelperDetection() {
        runCoordinatorAction { _ = await self.coordinator.evaluateClamshellSafety() }
    }

    func installClamshellHelper() {
        spawn {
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
        spawn { await performRefresh(kind: .usbC) }
    }

    func refreshPeripheralsTab() {
        airPodsHighStereo.refreshRouting()
        refreshExternalVolumes()
        refreshBluetoothPeripherals(allowAudioFallback: true, force: true)
        refreshUsbCPorts()
        refreshAccessibilityStatus()
    }

    func refreshExternalVolumes() {
        spawn { await performRefresh(kind: .volumes) }
    }

    func ejectExternalVolume(id: String) {
        spawn {
            await coordinator.markVolumesEjecting(ids: [id])
            await publishState()
            let result = await coordinator.ejectExternalVolume(id: id)
            await publishState()
            if let result {
                showVolumeFeedback(message: result.message, isError: !result.succeeded)
            }
        }
    }

    func ejectAllExternalVolumes() {
        spawn {
            await coordinator.markVolumesEjecting(ids: externalVolumes.map(\.id))
            await publishState()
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
        clearFeedback(.volume)
    }

    func refreshBluetoothPeripherals(allowAudioFallback: Bool = true, force: Bool = false) {
        spawn { await performRefresh(kind: .bluetooth(allowAudioFallback: allowAudioFallback, force: force)) }
    }

    private func persistBool(_ value: Bool, key: String) {
        UserDefaults.standard.set(value, forKey: key)
    }

    /// Shared bool-setter core: no-op when unchanged, otherwise assign via
    /// `set`, persist under `key`, then run `apply`.
    private func applyBool(
        _ enabled: Bool,
        isEnabled: () -> Bool,
        set: (Bool) -> Void,
        key: String,
        apply: () -> Void = {}
    ) {
        guard isEnabled() != enabled else { return }
        set(enabled)
        persistBool(enabled, key: key)
        apply()
    }

    func setReverseExternalMouseScroll(_ enabled: Bool) {
        applyBool(enabled, isEnabled: { self.mouseScrollSettings.reverseExternalMouseScroll }, set: { self.mouseScrollSettings.reverseExternalMouseScroll = $0 }, key: "mouseScroll.reverseExternal") { self.applyMouseScrollConfiguration() }
    }

    func setSmoothMouseScrollEnabled(_ enabled: Bool) {
        if enabled && !isFeatureUnlocked(.smoothMouseScroll) {
            presentProPrompt(for: .smoothMouseScroll)
            return
        }
        applyBool(enabled, isEnabled: { self.mouseScrollSettings.smoothMouseScrollEnabled }, set: { self.mouseScrollSettings.smoothMouseScrollEnabled = $0 }, key: "mouseScroll.smoothEnabled") { self.applyMouseScrollConfiguration() }
    }

    func setSmoothScrollStrength(_ strength: Double) {
        let clamped = MouseScrollSettings.clampStrength(strength)
        guard abs(mouseScrollSettings.smoothScrollStrength - clamped) > 0.001 else { return }
        mouseScrollSettings.smoothScrollStrength = clamped
        UserDefaults.standard.set(clamped, forKey: "mouseScroll.smoothStrength")
        applyMouseScrollConfiguration()
    }

    func setMediaKeysEnabled(_ enabled: Bool) {
        applyBool(
            enabled,
            isEnabled: { self.displayControlSettings.mediaKeysEnabled },
            set: { self.displayControlSettings.mediaKeysEnabled = $0 },
            key: "displayControl.mediaKeysEnabled"
        ) {
            self.applyMediaKeyConfiguration()
        }
    }

    func setMediaKeyTargetMode(_ mode: DisplayMediaKeyTargetMode) {
        guard displayControlSettings.mediaKeyTargetMode != mode else { return }
        displayControlSettings.mediaKeyTargetMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "displayControl.mediaKeyTargetMode")
        applyMediaKeyConfiguration()
    }

    func setFloatingOSDEnabled(_ enabled: Bool) {
        applyBool(
            enabled,
            isEnabled: { self.displayControlSettings.floatingOSDEnabled },
            set: { self.displayControlSettings.floatingOSDEnabled = $0 },
            key: "displayControl.floatingOSDEnabled"
        ) {
            if !enabled {
                self.osdWindowController?.hideAll()
            }
        }
    }

    func setContinuousBrightnessSyncEnabled(_ enabled: Bool) {
        applyBool(
            enabled,
            isEnabled: { self.displayControlSettings.continuousBrightnessSyncEnabled },
            set: { self.displayControlSettings.continuousBrightnessSyncEnabled = $0 },
            key: "displayControl.continuousBrightnessSyncEnabled"
        ) {
            if !enabled {
                self.brightnessSyncEngine.reset()
            }
            self.updateBrightnessSyncSchedule()
        }
    }

    func refreshAccessibilityStatus() {
        guard enablesLiveHardwareMonitors else { return }
        let trusted = MacAccessibilityPermission.isTrusted()
        if isAccessibilityTrusted != trusted {
            isAccessibilityTrusted = trusted
        }
        applyMouseScrollConfiguration()
        applyMediaKeyConfiguration()
    }

    func openAccessibilitySettings() {
        MacAccessibilityPermission.openSystemSettings()
    }

    func setClipboardRecordingEnabled(_ enabled: Bool) {
        applyBool(enabled, isEnabled: { self.clipboardSettings.isRecordingEnabled }, set: { self.clipboardSettings.isRecordingEnabled = $0 }, key: "clipboard.recordingEnabled") { self.clipboardMonitor?.setRecordingEnabled(enabled) }
    }

    func setClipboardHotKeyEnabled(_ enabled: Bool) {
        applyBool(enabled, isEnabled: { self.clipboardSettings.hotKeyEnabled }, set: { self.clipboardSettings.hotKeyEnabled = $0 }, key: "clipboard.hotKeyEnabled") { self.hotKeyManager?.setEnabled(enabled) }
    }

    func setClipboardPasteOnSelectEnabled(_ enabled: Bool) {
        if enabled && !isFeatureUnlocked(.clipboardProFeatures) {
            presentProPrompt(for: .clipboardProFeatures)
            return
        }
        applyBool(enabled, isEnabled: { self.clipboardSettings.pasteOnSelectEnabled }, set: { self.clipboardSettings.pasteOnSelectEnabled = $0 }, key: "clipboard.pasteOnSelectEnabled") {
            if enabled { self.refreshAccessibilityStatus() }
        }
    }

    func selectClipboardEntry(_ entry: ClipboardEntry) {
        clipboardMonitor?.copyEntryToPasteboard(entry)
        showClipboardCopiedFeedback("已复制")
        if isFeatureUnlocked(.clipboardProFeatures),
           clipboardSettings.pasteOnSelectEnabled,
           enablesLiveHardwareMonitors,
           MacAccessibilityPermission.isTrusted() {
            onRequestClosePopover?()
            spawn {
                try? await Task.sleep(for: .milliseconds(100))
                _ = clipboardMonitor?.performDirectPasteIfTrusted()
            }
        }
    }

    func toggleClipboardPin(id: UUID) {
        guard isFeatureUnlocked(.clipboardProFeatures) else {
            presentProPrompt(for: .clipboardProFeatures)
            return
        }
        clipboardMonitor?.togglePin(id: id)
    }

    func deleteClipboardEntry(id: UUID) {
        clipboardMonitor?.delete(id: id)
    }

    func clearUnpinnedClipboardEntries() {
        clipboardMonitor?.clearUnpinned()
    }

    func refreshAgentQuota() {
        guard isFeatureUnlocked(.agentQuota) else { return }
        spawn { await performQuotaRefresh(force: true) }
    }

    private var isQuotaStale: Bool {
        guard let quotaLastUpdatedAt else { return true }
        return Date().timeIntervalSince(quotaLastUpdatedAt) >= AgentQuotaHub.defaultRefreshInterval
    }

    private func performQuotaRefresh(force: Bool) async {
        guard isFeatureUnlocked(.agentQuota) else { return }
        guard !quotaRefreshInProgress else {
            if force { needsForcedQuotaRefresh = true }
            return
        }
        quotaRefreshInProgress = true
        defer { quotaRefreshInProgress = false }
        var force = force
        repeat {
            guard isFeatureUnlocked(.agentQuota) else {
                needsForcedQuotaRefresh = false
                return
            }
            needsForcedQuotaRefresh = false
            let beforeCount = latestState.quotaAlerts.count
            _ = await coordinator.refreshAgentQuota(force: force)
            guard isFeatureUnlocked(.agentQuota) else { return }
            quotaLastUpdatedAt = Date()
            await publishState()
            for alert in latestState.quotaAlerts.dropFirst(beforeCount) {
                guard isFeatureUnlocked(.agentQuota) else { return }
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
        applyBool(enabled, isEnabled: { self.showsMenuBarSummary }, set: { self.showsMenuBarSummary = $0 }, key: "menuBar.showsSummary") {
            self.onMenuBarChange?()
            self.refreshSchedules()
        }
    }

    func setMenuBarShowsIcon(_ enabled: Bool) {
        applyBool(enabled, isEnabled: { self.menuBarShowsIcon }, set: { self.menuBarShowsIcon = $0 }, key: "menuBar.showsIcon") { self.onMenuBarChange?() }
    }

    func setMenuBarItem(_ item: MenuBarMetric, enabled: Bool) {
        if item == .quota && enabled && !isFeatureUnlocked(.agentQuota) {
            return
        }
        guard enabledMenuBarMetrics.contains(item) != enabled else { return }
        if enabled {
            enabledMenuBarMetrics.insert(item)
        } else {
            enabledMenuBarMetrics.remove(item)
        }
        persistBool(enabled, key: item.defaultsKey)
        onMenuBarChange?()
        refreshSchedules()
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

    func clearDisplayError() {
        displayError = nil
        spawn {
            await coordinator.clearDisplayError()
            await publishState()
        }
    }

    func clearTelemetryError() {
        if telemetry.error != nil {
            var updated = telemetry
            updated.error = nil
            telemetry = updated
        }
        spawn {
            await coordinator.clearTelemetryError()
            await publishState()
        }
    }

    func clearUsbCError() {
        usbCError = nil
        spawn {
            await coordinator.clearUsbCError()
            await publishState()
        }
    }

    func clearAgentQuotaError() {
        agentQuotaError = nil
        spawn {
            await coordinator.clearAgentQuotaError()
            await publishState()
        }
    }

    func clearPowerError() {
        powerError = nil
        spawn {
            await coordinator.clearPowerError()
            await publishState()
        }
    }

    func clearClamshellError() {
        clamshellError = nil
        spawn {
            await coordinator.clearClamshellError()
            await publishState()
        }
    }

    func checkForUpdates(manual: Bool) {
        spawn { await performUpdateCheck(manual: manual) }
    }

    func installAvailableUpdate() {
        spawn {
            _ = await updateService.installAvailableUpdate()
            updateAuthSource = await updateService.authenticationSource
        }
    }

    func refreshUpdateAuthenticationStatus() {
        spawn {
            let authentication = await updateService.refreshAuthentication()
            updateAuthSource = authentication.source
        }
    }

    func setAutoCheckUpdates(_ enabled: Bool) {
        applyBool(enabled, isEnabled: { self.autoCheckUpdates }, set: { self.autoCheckUpdates = $0 }, key: "updates.autoCheckEnabled") {
            self.updateAutoCheckSchedule()
            self.spawn { await self.updateService.setAutoCheckEnabled(enabled) }
        }
    }

    func saveGitHubToken(_ token: String) {
        spawn {
            do {
                try await updateService.saveToken(token)
                // saveToken persists into the stable file store (W6).
                updateAuthSource = .fileToken
            } catch {
                errorMessage = UpdateUserMessage.message(for: error)
            }
        }
    }

    func clearGitHubToken() {
        spawn {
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

    var effectiveEnabledMenuBarMetrics: Set<MenuBarMetric> {
        effectiveMenuBarMetrics(from: enabledMenuBarMetrics)
    }

    func effectiveMenuBarMetrics(from metrics: Set<MenuBarMetric>) -> Set<MenuBarMetric> {
        isFeatureUnlocked(.agentQuota) ? metrics : metrics.subtracting([.quota])
    }

    func menuBarVisualSnapshot(for metrics: Set<MenuBarMetric>, showsIcon: Bool) -> MenuBarVisualSnapshot {
        let effectiveMetrics = effectiveMenuBarMetrics(from: metrics)
        return MenuBarVisualSnapshot(
            metrics: effectiveMetrics,
            telemetry: latestState.telemetry,
            quotaRemaining: effectiveMetrics.contains(.quota) ? latestState.agentQuotaMenuSummary?.lowestRemainingPercent : nil,
            showsIcon: showsIcon
        )
    }

    func menuBarSummaryText(for metrics: Set<MenuBarMetric>, tracksTelemetry: Bool = false) -> String {
        let effectiveMetrics = effectiveMenuBarMetrics(from: metrics)
        let snapshot = tracksTelemetry ? telemetry.snapshot : latestState.telemetry
        guard !effectiveMetrics.isEmpty, let telemetry = snapshot else { return "" }
        let memoryFraction: Double? = telemetry.memoryTotalBytes > 0
            ? Double(telemetry.memoryUsedBytes) / Double(telemetry.memoryTotalBytes)
            : nil
        return MenuBarSummaryFormatter.text(
            input: MenuBarSummaryInput(
                cpuFraction: telemetry.cpuTotal,
                networkDownBytesPerSecond: telemetry.netDownBytesPerSec,
                memoryFraction: memoryFraction,
                temperatureCelsius: telemetry.cpuTempCelsius,
                quotaRemainingPercent: effectiveMetrics.contains(.quota) ? latestState.agentQuotaMenuSummary?.lowestRemainingPercent : nil
            ),
            enabledMetrics: effectiveMetrics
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
                guard let self, self.isRunning else { return }
                self.updateState = newState
            }
        }
        await updateService.setFinishInstallationHandler { [weak self] in
            guard let self else { return }
            await self.prepareForTermination()
            await MainActor.run {
                NSApp.terminate(nil)
            }
        }
        // No eager refreshAuthentication() here: the service resolves the
        // keychain/`gh` credential lazily on first networking (check/install),
        // avoiding a cold-start keychain read + `gh` fork that the 5s auto
        // check would immediately repeat. Settings refreshes on appear.
    }

    private func performUpdateCheck(manual: Bool) async {
        _ = await updateService.checkForUpdates(manual: manual)
        updateAuthSource = await updateService.authenticationSource
    }

    private func setSleepMode(_ mode: SleepKeepMode) {
        runCoordinatorAction { try await self.coordinator.setSleepKeepMode(mode) }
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
                errorMessage = DeckBarErrorFormatter.message(for: error, domain: .display)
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
        if let muted = optimisticMutes[item.id], item.supportsVolume { item.isMuted = muted }
        return item
    }

    // Nested types do not inherit the outer @MainActor isolation (B6):
    // members below touch @MainActor-isolated model properties.
    @MainActor
    private enum RefreshKind {
        case usbC
        case volumes
        case bluetooth(allowAudioFallback: Bool, force: Bool = false)

        var isActive: @MainActor (DeckBarAppModel) -> Bool {
            switch self {
            case .usbC: { !$0.isRefreshingUsbC }
            case .volumes: { !$0.isRefreshingVolumes }
            case .bluetooth: { !$0.isRefreshingBluetooth }
            }
        }

        func setActive(_ model: DeckBarAppModel, _ active: Bool) {
            switch self {
            case .usbC: model.isRefreshingUsbC = active
            case .volumes: model.isRefreshingVolumes = active
            case .bluetooth: model.isRefreshingBluetooth = active
            }
        }

        func markCompleted(_ model: DeckBarAppModel) {
            switch self {
            case .usbC: model.usbCLastUpdatedAt = Date()
            case .volumes: model.volumesHaveLoaded = true
            case .bluetooth: model.bluetoothLastUpdatedAt = Date()
            }
        }

        func perform(_ coordinator: DeckBarCoordinator) async {
            switch self {
            case .usbC: _ = await coordinator.refreshUsbCPorts(force: true)
            case .volumes: _ = await coordinator.refreshExternalVolumes()
            case .bluetooth(let allowAudioFallback, let force):
                _ = await coordinator.refreshBluetoothPeripherals(allowAudioFallback: allowAudioFallback, force: force)
            }
        }
    }

    private func performRefresh(kind: RefreshKind) async {
        guard kind.isActive(self) else { return }
        kind.setActive(self, true)
        defer { kind.setActive(self, false) }
        await kind.perform(coordinator)
        kind.markCompleted(self)
        await publishState()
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
        if mediaKeyController == nil {
            mediaKeyController = MacMediaKeyController { [weak self] action, stepSize in
                self?.handleMediaKeyAction(action, stepSize: stepSize)
            }
        }
        if osdWindowController == nil {
            osdWindowController = DisplayOSDWindowController()
        }
        isAccessibilityTrusted = MacAccessibilityPermission.isTrusted()
        applyMouseScrollConfiguration()
        applyMediaKeyConfiguration()

        if clipboardMonitor == nil {
            clipboardMonitor = MacClipboardMonitor { [weak self] entries in
                guard let self, self.clipboardEntries != entries else { return }
                self.clipboardEntries = entries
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

    private func applyMediaKeyConfiguration() {
        guard enablesLiveHardwareMonitors, let mediaKeyController else {
            let expected: MediaKeyTapStatus = displayControlSettings.mediaKeysEnabled
                ? (isAccessibilityTrusted ? .active : .needsAccessibilityPermission)
                : .disabled
            if mediaKeyTapStatus != expected {
                mediaKeyTapStatus = expected
            }
            return
        }
        let status = mediaKeyController.configure(
            settings: displayControlSettings,
            displays: latestState.displays
        )
        if mediaKeyTapStatus != status {
            mediaKeyTapStatus = status
        }
        let trusted = MacAccessibilityPermission.isTrusted()
        if isAccessibilityTrusted != trusted {
            isAccessibilityTrusted = trusted
        }
    }

    func handleMediaKeyAction(_ action: MediaKeyAction, stepSize: Double = 0.05) {
        switch action {
        case .adjustBrightness(let displayIDs, let deltaSteps):
            for id in displayIDs {
                guard let card = displays.cards.first(where: { $0.id == id }) else { continue }
                let current = optimisticLevels[.brightness(id)] ?? card.item.brightness
                let next = current.stepped(by: deltaSteps, stepSize: stepSize)
                submitLevel(next.value, for: .brightness(id))
                showOSDIfEnabled(DisplayOSDPayload(
                    displayID: id,
                    displayName: card.item.name,
                    kind: .brightness,
                    level: next,
                    isMuted: false
                ))
            }

        case .adjustVolume(let displayIDs, let deltaSteps):
            for id in displayIDs {
                guard let card = displays.cards.first(where: { $0.id == id }),
                      let currentVolume = optimisticLevels[.volume(id)] ?? card.item.volume else {
                    continue
                }
                let next = currentVolume.stepped(by: deltaSteps, stepSize: stepSize)
                let wasMuted = optimisticMutes[id] ?? card.item.isMuted
                let shouldUnmute = wasMuted && deltaSteps > 0
                submitLevel(next.value, for: .volume(id))
                if shouldUnmute {
                    setMuted(displayID: id, muted: false)
                }
                showOSDIfEnabled(DisplayOSDPayload(
                    displayID: id,
                    displayName: card.item.name,
                    kind: .volume,
                    level: next,
                    isMuted: shouldUnmute ? false : wasMuted
                ))
            }

        case .toggleMute(let displayIDs):
            for id in displayIDs {
                guard let card = displays.cards.first(where: { $0.id == id }),
                      card.item.supportsVolume else {
                    continue
                }
                let currentMuted = optimisticMutes[id] ?? card.item.isMuted
                let newMuted = !currentMuted
                setMuted(displayID: id, muted: newMuted)
                let volume = optimisticLevels[.volume(id)] ?? card.item.volume ?? .zero
                showOSDIfEnabled(DisplayOSDPayload(
                    displayID: id,
                    displayName: card.item.name,
                    kind: .volume,
                    level: volume,
                    isMuted: newMuted
                ))
            }
        }
    }

    private func showOSDIfEnabled(_ payload: DisplayOSDPayload) {
        guard displayControlSettings.floatingOSDEnabled, enablesLiveHardwareMonitors else { return }
        osdWindowController?.show(payload: payload)
    }

    func handleClipboardHotKeyTriggered() {
        requestedTab = .clipboard
        navigationRequestID &+= 1
        clipboardSearchFocusRequestID &+= 1
        onRequestOpenPopover?()
    }

    func consumeClipboardSearchFocusRequest() -> Bool {
        guard clipboardSearchFocusRequestID != handledClipboardSearchFocusRequestID else {
            return false
        }
        handledClipboardSearchFocusRequestID = clipboardSearchFocusRequestID
        return true
    }

    private enum FeedbackChannel: Hashable {
        case volume, clipboard
    }

    private func showFeedback(channel: FeedbackChannel, duration: Duration, apply: () -> Void) {
        feedbackTasks[channel]?.cancel()
        apply()
        let task = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.clearFeedback(channel)
        }
        feedbackTasks[channel] = task
    }

    private func clearFeedback(_ channel: FeedbackChannel) {
        feedbackTasks[channel]?.cancel()
        feedbackTasks[channel] = nil
        switch channel {
        case .volume: volumeFeedback = nil
        case .clipboard: clipboardCopiedFeedback = nil
        }
    }

    private func showVolumeFeedback(message: String, isError: Bool) {
        showFeedback(channel: .volume, duration: .seconds(5)) {
            volumeFeedback = VolumeFeedbackBanner(message: message, isError: isError)
        }
    }

    private func showClipboardCopiedFeedback(_ message: String) {
        showFeedback(channel: .clipboard, duration: .seconds(2)) {
            clipboardCopiedFeedback = message
        }
    }

    private func refreshSchedules() {
        updateTelemetrySchedule()
        updateQuotaSchedule()
        updatePowerSchedule()
        updateBluetoothSchedule()
        updateBrightnessSyncSchedule()
    }

    private func updateBrightnessSyncSchedule() {
        let hasExternalDisplay = latestState.displays.contains { !$0.isBuiltIn && $0.isOnline }
        let isBlackoutActive = externalOnlyModeRequested || latestState.builtInPanelSuppression != .none
        guard isRunning,
              enablesLiveHardwareMonitors,
              displayControlSettings.continuousBrightnessSyncEnabled,
              !samplingSuspended,
              !isBlackoutActive,
              hasExternalDisplay else {
            polling.cancel(.brightnessSync)
            return
        }
        polling.schedule(.brightnessSync, every: .seconds(1), tolerance: .milliseconds(250), firstDelay: .milliseconds(200)) { [weak self] in
            await self?.pollContinuousBrightnessSync()
        }
    }

    private func pollContinuousBrightnessSync() async {
        let isBlackoutActive = externalOnlyModeRequested || latestState.builtInPanelSuppression != .none
        let hasExternalDisplay = latestState.displays.contains { !$0.isBuiltIn && $0.isOnline }
        let builtInID = latestState.displays.first(where: { $0.isBuiltIn && $0.isOnline })?.id
        let builtInBrightness = builtInID.flatMap { id in
            nativeBrightnessReader?.brightness(displayID: id.rawValue).map(NormalizedLevel.init)
        }
        guard let target = brightnessSyncEngine.evaluate(
            builtInBrightness: builtInBrightness,
            isEnabled: displayControlSettings.continuousBrightnessSyncEnabled,
            isBlackoutActive: isBlackoutActive,
            isSuspended: samplingSuspended,
            hasOnlineExternalDisplay: hasExternalDisplay
        ) else {
            return
        }
        do {
            _ = try await coordinator.synchronizeBrightness(target: target, includeBuiltIn: false)
            await publishState()
        } catch {
            // Keep background sync silent on transient DDC errors; next change will retry.
        }
    }

    private func updateBluetoothSchedule() {
        guard isRunning, enablesLiveHardwareMonitors, !samplingSuspended, isPopoverOpen, displayedTab == .peripherals else {
            polling.cancel(.bluetooth)
            return
        }
        polling.schedule(.bluetooth, every: .seconds(45), tolerance: .seconds(12), firstDelay: .seconds(45)) { [weak self] in
            await self?.performRefresh(kind: .bluetooth(allowAudioFallback: true))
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
        guard isFeatureUnlocked(.agentQuota) else {
            polling.cancel(.quota)
            return
        }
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
        let needsLiveBattery = isPopoverOpen && !samplingSuspended
        guard isRunning, (needsSafety || needsLiveBattery), !systemSleeping else {
            polling.cancel(.power)
            return
        }
        polling.schedule(.power, every: .seconds(10), tolerance: .seconds(2)) { [weak self] in
            guard let self else { return }
            if needsSafety {
                // Renew the 30s helper lease on this cadence so an armed
                // clamshell mode does not self-disarm between safety passes.
                _ = await coordinator.heartbeatClamshellLease()
                _ = await coordinator.evaluatePowerSafety()
            } else {
                await coordinator.refreshPowerSource()
            }
            await publishState()
        }
    }

    private func refreshPowerSafety() {
        guard isRunning, !systemSleeping else { return }
        spawn {
            _ = await coordinator.evaluatePowerSafety()
            await publishState()
        }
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
            // Displays can renumber/fall asleep across system sleep; re-read
            // them instead of trusting the pre-sleep list (D-03 fallback).
            model.refreshDisplays()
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
            // An active session implies the system is awake; clear a stale
            // systemSleeping left by a missed didWake so sampling resumes.
            if model.systemSleeping { model.systemSleeping = false }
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
        refreshSchedules()
        updateAutoCheckSchedule()
        refreshVisibleTab()
        if !samplingSuspended { refreshPowerSafety() }
    }

    func publishState() async {
        guard isRunning else { return }
        guard !publishInFlight else {
            publishPending = true
            return
        }
        publishInFlight = true
        defer { publishInFlight = false }

        while true {
            publishPending = false
            let snapshot = await coordinator.stateSnapshot()
            guard isRunning, snapshot.revision >= lastAppliedRevision else { return }
            lastAppliedRevision = snapshot.revision
            let newState = snapshot.state
            let oldState = latestState
            latestState = newState
            if oldState.displays != newState.displays {
                displays.apply(newState.displays.map(withOptimisticLevels))
                mediaKeyController?.updateDisplays(newState.displays)
                updateBrightnessSyncSchedule()
            }
            if displayError != newState.displayError { displayError = newState.displayError }
            if externalOnlyModeRequested != newState.externalOnlyModeRequested {
                externalOnlyModeRequested = newState.externalOnlyModeRequested
                updateBrightnessSyncSchedule()
            }
            if oldState.builtInPanelSuppression != newState.builtInPanelSuppression {
                updateBrightnessSyncSchedule()
            }
            if batteryStatus != newState.batteryStatus { batteryStatus = newState.batteryStatus }
            if powerKeep != newState.powerKeep { powerKeep = newState.powerKeep }
            if clamshellArmed != newState.clamshellArmed { clamshellArmed = newState.clamshellArmed }
            if clamshellRequested != newState.clamshellRequested { clamshellRequested = newState.clamshellRequested }
            if clamshellHelperStatus != newState.clamshellHelperStatus { clamshellHelperStatus = newState.clamshellHelperStatus }
            if clamshellSafetyExplanation != newState.clamshellSafetyExplanation { clamshellSafetyExplanation = newState.clamshellSafetyExplanation }
            if clamshellError != newState.clamshellError { clamshellError = newState.clamshellError }
            if powerError != newState.powerError { powerError = newState.powerError }
            if usbCPorts != newState.usbCPorts { usbCPorts = newState.usbCPorts }
            if usbCError != newState.usbCError { usbCError = newState.usbCError }
            if externalVolumes != newState.externalVolumes { externalVolumes = newState.externalVolumes }
            if scannedBluetoothDevices != newState.bluetoothPeripherals { scannedBluetoothDevices = newState.bluetoothPeripherals }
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
                let metrics = effectiveEnabledMenuBarMetrics
                let oldMenu = MenuBarVisualSnapshot(metrics: metrics, telemetry: oldState.telemetry,
                                                    quotaRemaining: metrics.contains(.quota) ? oldState.agentQuotaMenuSummary?.lowestRemainingPercent : nil,
                                                    showsIcon: menuBarShowsIcon)
                let newMenu = MenuBarVisualSnapshot(metrics: metrics, telemetry: newState.telemetry,
                                                    quotaRemaining: metrics.contains(.quota) ? newState.agentQuotaMenuSummary?.lowestRemainingPercent : nil,
                                                    showsIcon: menuBarShowsIcon)
                if oldMenu != newMenu { onMenuBarChange?() }
            }
            if oldState.clamshellRequested != newState.clamshellRequested
                || oldState.clamshellArmed != newState.clamshellArmed || oldState.powerKeep != newState.powerKeep {
                updateTelemetrySchedule()
                updatePowerSchedule()
            }
            guard publishPending, isRunning else { return }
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
