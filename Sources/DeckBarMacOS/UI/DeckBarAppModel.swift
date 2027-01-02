#if os(macOS)
import AppKit
import Darwin
import Observation
import DeckBarCore
import Foundation
import Network
import ServiceManagement

private struct SystemLaunchAtLoginController: LaunchAtLoginControlling {
    var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    func register() throws {
        try SMAppService.mainApp.register()
    }

    func unregister() throws {
        try SMAppService.mainApp.unregister()
    }
}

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
    private(set) var isAccessibilityTrusted = false
    private(set) var clipboardEntries: [ClipboardEntry] = []
    private(set) var clipboardSettings: ClipboardSettings
    private(set) var clipboardCopiedFeedback: String?
    private(set) var requestedTab: DeckBarPopoverTabKind = .display
    private(set) var navigationRequestID = 0
    private(set) var clipboardSearchFocusRequestID = 0
    var clipboardSearchText = ""
    var showUninstalledAgentQuotas = false
    var showAirPodsHighStereoOptions = false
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
            userDefaults.set(hasCompletedOnboarding, forKey: "app.hasCompletedOnboarding")
            onboardingStep = 0
            if hasCompletedOnboarding, popoverSurface == .onboarding {
                setPopoverSurface(.main)
            }
        }
    }
    private(set) var popoverSurface: DeckBarPopoverSurfaceKind
    private(set) var popoverSelectedTab: DeckBarPopoverTabKind = .display
    var activeQuickPanel: DeckBarQuickPanelKind = .none
    var popoverQuickPanelHeights: [DeckBarQuickPanelKind: CGFloat] = [:]
    var onboardingStep: Int = 0
    @ObservationIgnored let clipboardThumbnailCache = MacClipboardThumbnailCache()

    var onRequestClosePopover: (() -> Void)?
    var onForceClosePopoverForTermination: (() -> Void)?
    var onRequestOpenPopover: (() -> Void)?

    let agentQuotaHub: AgentQuotaHub
    private let quotaNotifier: any QuotaAlertSending
    private let coordinator: DeckBarCoordinator
    private let startupDisplayBackend: MacDisplayBackend?
    private let openLoginItemsSettingsHandler: @MainActor () -> Void
    @ObservationIgnored private var clamshellGuidePresenter: (any ClamshellAuthGuidePresenting)?
    @ObservationIgnored private var clamshellInstallErrorMessage: String?
    @ObservationIgnored private let appBundlePath: String
    private let launchAtLoginController: any LaunchAtLoginControlling
    private let isPackagedAppEnvironment: Bool
    private let userDefaults: UserDefaults
    private let finishUpdateInstallationHandler: (@Sendable () async -> Void)?
    private var lastUpdateCheckWasManual = false
    private let updateService: AppUpdaterService
    private let enablesLiveHardwareMonitors: Bool
    private let powerScheduleInterval: Duration
    private let polling = MacPollingScheduler()
    private var powerSourceMonitor: MacPowerSourceMonitor?
    private var lifecycleObservers: [(NotificationCenter, NSObjectProtocol)] = []
    private var isRunning = false
    private var suspension = RuntimeSuspensionState()
    private var samplingSuspended: Bool { suspension.isDisplayInactive }
    var isSamplingSuspended: Bool { samplingSuspended }
    var activePollingJobs: Set<MacPollingScheduler.Job> { polling.scheduledJobs }
    func pollingTolerance(for job: MacPollingScheduler.Job) -> Duration? { polling.tolerance(for: job) }
    func pollingInterval(for job: MacPollingScheduler.Job) -> Duration? { polling.interval(for: job) }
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
    @ObservationIgnored private var hasCompletedTerminationPreparation = false
    @ObservationIgnored private var terminationPreparationTask: Task<Bool, Never>?
    @ObservationIgnored private let updateExitSequencer = UpdateExitSequencer()
    var isTerminationPreparationComplete: Bool { hasCompletedTerminationPreparation }
    @ObservationIgnored private var publishTask: Task<Void, Never>?
    @ObservationIgnored private var publishToken: UInt64 = 0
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
        if !isFeatureUnlocked(.agentQuota) {
            if displayedTab == .quota {
                displayedTab = .display
            }
            if popoverSelectedTab == .quota {
                popoverSelectedTab = .display
            }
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
        setPopoverSurface(.settings)
    }

    var preferredPopoverHeight: CGFloat {
        switch popoverSurface {
        case .onboarding: return 500
        case .settings: return DeckBarTheme.maximumWindowHeight
        case .processDrilldown: return DeckBarTheme.defaultWindowHeight
        case .main:
            let expansion = activeQuickPanel == .none ? 0 : popoverQuickPanelHeights[activeQuickPanel, default: 0]
            return min(DeckBarTheme.maximumWindowHeight, DeckBarTheme.defaultWindowHeight + expansion)
        }
    }

    func setPopoverSurface(_ surface: DeckBarPopoverSurfaceKind) {
        guard popoverSurface != surface else { return }
        popoverSurface = surface
        syncDisplayedTabAndProcessCategory()
    }

    func setPopoverSelectedTab(_ tab: DeckBarPopoverTabKind) {
        let resolved: DeckBarPopoverTabKind = (tab == .quota && !isFeatureUnlocked(.agentQuota)) ? .display : tab
        guard popoverSelectedTab != resolved else { return }
        popoverSelectedTab = resolved
        syncDisplayedTabAndProcessCategory()
    }

    func didUnloadPopoverContent() {
        guard !isPopoverOpen else { return }
        clipboardThumbnailCache.removeAll()
        processDrilldown.releaseTransientMemory()
    }

    private func syncDisplayedTabAndProcessCategory() {
        let showsSystemTab = popoverSurface == .main || popoverSurface.drilldownCategory != nil
        setDisplayedTab(showsSystemTab ? popoverSelectedTab : nil)
        setProcessCategory(popoverSurface.drilldownCategory)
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
            updateService: Self.makeDefaultUpdateService(persistsFailureBackoff: true),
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
        licenseController: MacLicenseController? = nil,
        openLoginItemsSettingsHandler: (@MainActor () -> Void)? = nil,
        clamshellGuidePresenter: (any ClamshellAuthGuidePresenting)? = nil,
        appBundlePath: String? = nil,
        powerScheduleInterval: Duration = .seconds(10),
        launchAtLoginController: (any LaunchAtLoginControlling)? = nil,
        isPackagedAppEnvironment: Bool? = nil,
        userDefaults: UserDefaults = .standard,
        finishUpdateInstallationHandler: (@Sendable () async -> Void)? = nil
    ) {
        self.coordinator = coordinator
        self.startupDisplayBackend = startupDisplayBackend
        self.openLoginItemsSettingsHandler = openLoginItemsSettingsHandler ?? { SMAppService.openSystemSettingsLoginItems() }
        let resolvedBundlePath = appBundlePath ?? Bundle.main.bundlePath
        self.appBundlePath = resolvedBundlePath
        let resolvedLaunchAtLoginController = launchAtLoginController ?? SystemLaunchAtLoginController()
        self.launchAtLoginController = resolvedLaunchAtLoginController
        self.isPackagedAppEnvironment = isPackagedAppEnvironment ?? LaunchAtLoginPolicy.isPackagedAppEnvironment(
            bundlePath: resolvedBundlePath,
            bundleIdentifier: Bundle.main.bundleIdentifier
        )
        self.userDefaults = userDefaults
        self.finishUpdateInstallationHandler = finishUpdateInstallationHandler
        self.agentQuotaHub = agentQuotaHub
        self.quotaNotifier = quotaNotifier
        self.updateService = updateService ?? Self.makeDefaultUpdateService(persistsFailureBackoff: enablesLiveHardwareMonitors)
        self.enablesLiveHardwareMonitors = enablesLiveHardwareMonitors
        self.powerScheduleInterval = powerScheduleInterval
        let resolvedLicenseController = licenseController ?? MacLicenseController()
        self.licenseController = resolvedLicenseController
        airPodsHighStereo = MacAirPodsHighStereoController(defaults: enablesLiveHardwareMonitors ? .standard : nil)
        protectionIndicator = MacProtectionIndicatorController(
            defaults: enablesLiveHardwareMonitors ? .standard : nil,
            enablesLiveMonitoring: enablesLiveHardwareMonitors
        )
        let resolvedInspector = processInspector ?? (enablesLiveHardwareMonitors ? MacProcessInspector() : NoopProcessInspector())
        processDrilldown = SystemProcessDrilldownController(inspector: resolvedInspector)
        let defaults = userDefaults
        launchAtLogin = resolvedLaunchAtLoginController.isEnabled
        showsMenuBarSummary = defaults.object(forKey: "menuBar.showsSummary") as? Bool ?? true
        menuBarShowsIcon = defaults.bool(forKey: "menuBar.showsIcon")
        let defaultMetrics: Set<MenuBarMetric> = resolvedLicenseController.isUnlocked(.agentQuota)
            ? [.cpu, .network, .quota]
            : [.cpu, .network]
        enabledMenuBarMetrics = Set(MenuBarMetric.allCases.filter { metric in
            defaults.object(forKey: metric.defaultsKey) as? Bool ?? defaultMetrics.contains(metric)
        })
        let completedOnboarding = defaults.object(forKey: "app.hasCompletedOnboarding") as? Bool ?? false
        hasCompletedOnboarding = completedOnboarding
        popoverSurface = completedOnboarding ? .main : .onboarding
        autoCheckUpdates = defaults.object(forKey: "updates.autoCheckEnabled") as? Bool ?? true
        dismissedUpdateTagName = defaults.string(forKey: "updates.dismissedTagName")

        mouseScrollSettings = MouseScrollSettings(
            reverseExternalMouseScroll: Self.boolDefault(defaults, "mouseScroll.reverseExternal", fallback: false),
            smoothMouseScrollEnabled: Self.boolDefault(defaults, "mouseScroll.smoothEnabled", fallback: false),
            smoothScrollStrength: defaults.object(forKey: "mouseScroll.smoothStrength") as? Double ?? MouseScrollSettings.defaultStrength
        )
        clipboardSettings = ClipboardSettings(
            isRecordingEnabled: Self.boolDefault(defaults, "clipboard.recordingEnabled", fallback: true),
            hotKeyEnabled: Self.boolDefault(defaults, "clipboard.hotKeyEnabled", fallback: true),
            pasteOnSelectEnabled: Self.boolDefault(defaults, "clipboard.pasteOnSelectEnabled", fallback: false)
        )
        protectionIndicator.onBeforePresentPanel = { [weak self] in
            self?.onRequestClosePopover?()
        }
        protectionIndicator.onAuthorizationSucceeded = { [weak self] in
            self?.onRequestOpenPopover?()
        }
        if let clamshellGuidePresenter {
            self.clamshellGuidePresenter = clamshellGuidePresenter
        } else if enablesLiveHardwareMonitors {
            self.clamshellGuidePresenter = makeClamshellGuideController()
        }
    }

    func setClamshellGuidePresenter(_ presenter: any ClamshellAuthGuidePresenting) {
        clamshellGuidePresenter = presenter
    }

    func makeClamshellGuideController(
        pollInterval: Duration = .milliseconds(1500),
        readyAutoDismissDelay: Duration = .milliseconds(2200),
        repositionDelay: Duration = .milliseconds(700),
        enablesPanelWindow: Bool = true
    ) -> ClamshellAuthGuideController {
        ClamshellAuthGuideController(
            checkStatus: { [weak self] in
                guard let self else {
                    return ClamshellAuthGuideCheckResult(
                        registrationStatus: .notInstalled,
                        runtimeHealth: .notApplicable
                    )
                }
                return await self.checkClamshellGuideStatus()
            },
            manualRetryCheckStatus: { [weak self] in
                guard let self else {
                    return ClamshellAuthGuideCheckResult(
                        registrationStatus: .notInstalled,
                        runtimeHealth: .notApplicable
                    )
                }
                return await self.checkClamshellGuideStatus(allowUnresponsiveRepair: true)
            },
            openSystemSettings: { [weak self] in
                self?.openLoginItemsSettings()
            },
            onReadyDetected: { [weak self] in
                self?.handleClamshellGuideReadyDetected()
            },
            pollInterval: pollInterval,
            readyAutoDismissDelay: readyAutoDismissDelay,
            repositionDelay: repositionDelay,
            enablesPanelWindow: enablesPanelWindow
        )
    }

    func checkClamshellGuideStatus(allowUnresponsiveRepair: Bool = false) async -> ClamshellAuthGuideCheckResult {
        let result = await coordinator.checkClamshellHelperHealth(allowUnresponsiveRepair: allowUnresponsiveRepair)
        await publishState()
        return result
    }

    func handleClamshellGuideReadyDetected() {
        clearClamshellInstallErrorIfOwned()
    }

    private func setClamshellInstallError(_ message: String?) {
        if let message {
            clamshellInstallErrorMessage = message
            errorMessage = message
        } else {
            clearClamshellInstallErrorIfOwned()
        }
    }

    private func clearClamshellInstallErrorIfOwned() {
        guard let owned = clamshellInstallErrorMessage else { return }
        clamshellInstallErrorMessage = nil
        if errorMessage == owned {
            errorMessage = nil
        }
    }

    private static func boolDefault(_ defaults: UserDefaults, _ key: String, fallback: Bool) -> Bool {
        defaults.object(forKey: key) as? Bool ?? fallback
    }

    func start() {
        guard !isRunning else { return }
        applyDefaultLaunchAtLoginIfNeeded()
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
        suspension = RuntimeSuspensionState()
        airPodsHighStereo.stop()
        protectionIndicator.stop()
        clamshellGuidePresenter?.dismiss()
        processDrilldown.stop()
        clipboardThumbnailCache.removeAll()
        updateConfigurationTask?.cancel()
        updateConfigurationTask = nil
        initialLoadTask?.cancel()
        initialLoadTask = nil
        for task in backgroundTasks { task.cancel() }
        backgroundTasks.removeAll()
        for task in feedbackTasks.values { task.cancel() }
        feedbackTasks.removeAll()
        telemetrySchedule = nil
        publishToken &+= 1
        publishTask?.cancel()
        publishTask = nil
        publishPending = false
        volumeMonitor?.stop()
        mouseScrollController?.stop()
        clipboardMonitor?.stop()
        hotKeyManager?.stop()
    }

    func dismissUIForTermination() {
        clamshellGuidePresenter?.dismiss()
        if let onForceClosePopoverForTermination {
            onForceClosePopoverForTermination()
        } else {
            onRequestClosePopover?()
        }
        guard let app = NSApp else { return }
        for window in app.windows where window.level != .statusBar {
            if let sheet = window.attachedSheet {
                window.endSheet(sheet)
            }
            window.orderOut(nil)
            window.close()
        }
    }

    @discardableResult
    func prepareForTermination(timeout: Duration = UpdateExitSequencer.defaultCleanupTimeout) async -> Bool {
        if hasCompletedTerminationPreparation {
            return true
        }
        if let existing = terminationPreparationTask {
            return await existing.value
        }
        // Run cleanup in an untracked task so `stop()` cancelling
        // `backgroundTasks` never cancels its own teardown or exit caller.
        let task = Task { @MainActor [weak self] in
            guard let self else { return true }
            self.isRunning = false
            self.dismissUIForTermination()
            let coordinator = self.coordinator
            let displayWriter = self.displayWriter
            let airPods = self.airPodsHighStereo
            _ = await BoundedAsyncRunner.run(timeout: timeout) {
                await displayWriter.waitUntilIdle(timeout: .seconds(1))
                await coordinator.prepareForTermination()
                await airPods.stopAndWait()
            }
            self.stop()
            self.hasCompletedTerminationPreparation = true
            self.terminationPreparationTask = nil
            return true
        }
        terminationPreparationTask = task
        return await task.value
    }

    func beginUpdateTermination() async {
        await updateExitSequencer.begin(
            cleanupTimeout: UpdateExitSequencer.defaultCleanupTimeout,
            hardExitDelay: UpdateExitSequencer.defaultHardExitDelay,
            dismissUI: { [weak self] in
                await MainActor.run {
                    self?.dismissUIForTermination()
                }
            },
            cleanup: { [weak self] in
                guard let self else { return }
                _ = await self.prepareForTermination(timeout: UpdateExitSequencer.defaultCleanupTimeout)
            },
            terminate: {
                await MainActor.run {
                    NSApp?.terminate(nil)
                }
            },
            forceExit: {
                Darwin._exit(0)
            }
        )
    }

    func setPopoverVisible(_ visible: Bool) {
        if isPopoverOpen != visible {
            isPopoverOpen = visible
        }
        if visible {
            suspension.clearAllForUserInteraction()
            if displayedTab == .clipboard {
                clipboardMonitor?.pollNowIfNeeded()
            }
        }
        processDrilldown.setPopoverVisible(visible && !samplingSuspended)
        refreshSchedules()
        refreshVisibleTab()
        if !visible {
            schedulePendingSilentUpdateCommitIfSafe()
        }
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
        runCoordinatorAction { _ = await self.coordinator.checkClamshellHelperHealth(allowUnresponsiveRepair: true) }
    }

    func installClamshellHelper() {
        spawn {
            guard let outcome = await coordinator.installClamshellHelperOutcome() else {
                await publishState()
                return
            }
            let healthCheck = await coordinator.latestClamshellHelperCheck
            await publishState()
            if outcome.status == .ready || clamshellHelperStatus == .ready {
                if healthCheck?.isReady == true {
                    clearClamshellInstallErrorIfOwned()
                    clamshellGuidePresenter?.dismiss()
                } else if clamshellError == nil {
                    setClamshellInstallError(
                        outcome.diagnosticMessage ?? healthCheck?.diagnosticMessage ?? DeckBarErrorFormatter.clamshellApprovedUnresponsiveMessage
                    )
                } else {
                    clearClamshellInstallErrorIfOwned()
                }
            } else if outcome.status == .needsApproval || clamshellHelperStatus == .needsApproval {
                setClamshellInstallError(outcome.diagnosticMessage)
                openClamshellApprovalGuide(
                    initialStatus: .needsApproval,
                    diagnosticMessage: outcome.diagnosticMessage
                )
            } else {
                switch outcome.status {
                case .notInstalled:
                    if outcome.requiresSystemApprovalGuide {
                        setClamshellInstallError(outcome.diagnosticMessage)
                        openClamshellApprovalGuide(
                            initialStatus: .notInstalled,
                            diagnosticMessage: outcome.diagnosticMessage
                        )
                    }
                case .unavailable(let message):
                    setClamshellInstallError(message)
                    if outcome.requiresSystemApprovalGuide {
                        openClamshellApprovalGuide(
                            initialStatus: clamshellHelperStatus ?? .notInstalled,
                            diagnosticMessage: message
                        )
                    }
                case .ready, .needsApproval:
                    break
                }
            }
        }
    }

    func openClamshellApprovalGuide(
        initialStatus: ClamshellHelperStatus? = nil,
        initialRuntimeHealth: ClamshellHelperRuntimeHealth = .notApplicable,
        diagnosticMessage: String? = nil
    ) {
        onRequestClosePopover?()
        openLoginItemsSettings()
        clamshellGuidePresenter?.present(
            initialStatus: initialStatus ?? clamshellHelperStatus ?? .notInstalled,
            initialRuntimeHealth: initialRuntimeHealth,
            diagnosticMessage: diagnosticMessage,
            bundlePath: appBundlePath
        )
    }

    func openLoginItemsSettings() {
        openLoginItemsSettingsHandler()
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
        userDefaults.set(value, forKey: key)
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
        userDefaults.set(clamped, forKey: "mouseScroll.smoothStrength")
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

    private func applyDefaultLaunchAtLoginIfNeeded() {
        let decision = LaunchAtLoginPolicy.firstLaunchDecision(
            isPackagedAppEnvironment: isPackagedAppEnvironment,
            defaultAlreadyApplied: userDefaults.bool(forKey: LaunchAtLoginPolicy.defaultAppliedKey),
            hasCompletedOnboarding: hasCompletedOnboarding,
            isCurrentlyEnabled: launchAtLoginController.isEnabled
        )
        switch decision {
        case .skip:
            break
        case .markAppliedOnly:
            userDefaults.set(true, forKey: LaunchAtLoginPolicy.defaultAppliedKey)
        case .registerAndMarkApplied:
            try? launchAtLoginController.register()
            userDefaults.set(true, forKey: LaunchAtLoginPolicy.defaultAppliedKey)
        }
        launchAtLogin = launchAtLoginController.isEnabled
    }

    func refreshLaunchAtLoginStatus() {
        launchAtLogin = launchAtLoginController.isEnabled
    }

    func toggleLaunchAtLogin(_ enabled: Bool) {
        userDefaults.set(true, forKey: LaunchAtLoginPolicy.defaultAppliedKey)
        do {
            if enabled {
                try launchAtLoginController.register()
            } else {
                try launchAtLoginController.unregister()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        launchAtLogin = launchAtLoginController.isEnabled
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
        clamshellInstallErrorMessage = nil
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
            _ = await self.performManualInstallAvailableUpdate()
        }
    }

    @discardableResult
    func performManualInstallAvailableUpdate() async -> Bool {
        await updateConfigurationTask?.value
        lastUpdateCheckWasManual = true
        let installed = await updateService.installAvailableUpdate()
        let latest = await updateService.state
        if isRunning {
            updateState = latest
        }
        updateAuthSource = await updateService.authenticationSource
        return installed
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
            self.spawn {
                await self.updateService.setAutoCheckEnabled(enabled)
                if enabled {
                    self.schedulePendingSilentUpdateCommitIfSafe()
                }
            }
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
        userDefaults.set(update.tagName, forKey: "updates.dismissedTagName")
    }

    var silentUpdateGuardState: SilentUpdateGuardState {
        SilentUpdateGuardState(
            isPopoverOpen: isPopoverOpen,
            isBuiltInBlackoutActive: externalOnlyModeRequested || latestState.builtInPanelSuppression != .none,
            isClamshellActive: clamshellArmed || clamshellRequested
        )
    }

    var shouldShowUpdateBanner: Bool {
        guard lastUpdateCheckWasManual else { return false }
        switch updateState {
        case .available(let update):
            return update.tagName != dismissedUpdateTagName
        case .downloading, .verifying, .installing:
            return true
        case .idle, .checking, .upToDate, .readyToInstall, .failed:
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


    private static func makeDefaultUpdateService(persistsFailureBackoff: Bool) -> AppUpdaterService {
        AppUpdaterService(
            currentVersion: MacAppVersionInfo.semanticVersion,
            networkBackend: MacUpdateNetworkBackend(),
            installerBackend: MacUpdateInstallerBackend(),
            authProvider: MacUpdateAuthProvider(),
            failedSilentVersionStore: persistsFailureBackoff ? UserDefaultsSilentUpdateFailureStore() : nil
        )
    }

    private func configureUpdateService() async {
        await updateService.setAutoCheckEnabled(autoCheckUpdates)
        await updateService.setStateObserver { [weak self] newState in
            Task { @MainActor in
                guard let self, self.isRunning else { return }
                self.handleObservedUpdateState(newState)
            }
        }
        if let finishUpdateInstallationHandler {
            await updateService.setFinishInstallationHandler(finishUpdateInstallationHandler)
        } else {
            await updateService.setFinishInstallationHandler { [weak self] in
                guard let self else { return }
                await self.beginUpdateTermination()
            }
        }
        // No eager refreshAuthentication() here: the service resolves the
        // keychain/`gh` credential lazily on first networking (check/install),
        // avoiding a cold-start keychain read + `gh` fork that the 5s auto
        // check would immediately repeat. Settings refreshes on appear.
    }

    private func handleObservedUpdateState(_ newState: UpdateState) {
        updateState = newState
        if case .readyToInstall = newState {
            schedulePendingSilentUpdateCommitIfSafe()
        }
    }

    private func canCommitSilentUpdateNow() -> Bool {
        isRunning && autoCheckUpdates && silentUpdateGuardState.isSafeToInstallAndRestart
    }

    @discardableResult
    func commitPendingSilentUpdateIfSafe() async -> Bool {
        await updateConfigurationTask?.value
        guard canCommitSilentUpdateNow() else { return false }
        let committed = await updateService.commitPendingSilentUpdateIfSafe(
            isSafeToInstall: { [weak self] in
                await MainActor.run {
                    self?.canCommitSilentUpdateNow() ?? false
                }
            }
        )
        let latest = await updateService.state
        if isRunning {
            updateState = latest
        }
        return committed
    }

    private func schedulePendingSilentUpdateCommitIfSafe() {
        guard canCommitSilentUpdateNow(), case .readyToInstall = updateState else { return }
        spawn {
            _ = await self.commitPendingSilentUpdateIfSafe()
        }
    }

    func performUpdateCheck(manual: Bool) async {
        await updateConfigurationTask?.value
        lastUpdateCheckWasManual = manual
        if manual {
            _ = await updateService.checkForUpdates(manual: true)
        } else {
            _ = await updateService.performAutomaticUpdate(
                isSafeToInstall: { [weak self] in
                    await MainActor.run {
                        self?.canCommitSilentUpdateNow() ?? false
                    }
                }
            )
        }
        let latest = await updateService.state
        if isRunning {
            updateState = latest
        }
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
        isAccessibilityTrusted = MacAccessibilityPermission.isTrusted()
        applyMouseScrollConfiguration()

        if clipboardMonitor == nil {
            clipboardMonitor = MacClipboardMonitor { [weak self] entries in
                guard let self, self.clipboardEntries != entries else { return }
                self.clipboardEntries = entries
                self.clipboardThumbnailCache.prune(
                    retainingPaths: Set(entries.compactMap(\.content.thumbnailPath))
                )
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

    func handleClipboardHotKeyTriggered() {
        requestedTab = .clipboard
        navigationRequestID &+= 1
        clipboardSearchFocusRequestID &+= 1
        setPopoverSurface(.main)
        setPopoverSelectedTab(.clipboard)
        clipboardMonitor?.pollNowIfNeeded()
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
        let metrics: Set<MenuBarMetric> = showsMenuBarSummary && !samplingSuspended ? effectiveEnabledMenuBarMetrics : []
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
        if safetyNeedsTemperature && suspension.allowsSafetyMonitoring { demand.insert(.temperature) }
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
        if polling.scheduledJobs.contains(.updates) { return }
        let now = ContinuousClock.now
        let delay = nextUpdateCheck.map { max(.zero, now.duration(to: $0)) } ?? .seconds(5)
        let intervalSeconds = Int64(AppUpdateConfig.defaultCheckIntervalSeconds)
        polling.schedule(.updates, every: .seconds(intervalSeconds), tolerance: .seconds(1_800), firstDelay: delay) { [weak self] in
            guard let self else { return }
            await self.performUpdateCheck(manual: false)
            self.nextUpdateCheck = ContinuousClock.now + .seconds(intervalSeconds)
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
        polling.schedule(.quota, every: .seconds(interval), tolerance: .seconds(60),
                         firstDelay: .seconds(max(0, interval - elapsed))) { [weak self] in
            guard let self, self.isQuotaStale else { return }
            await self.performQuotaRefresh(force: false)
        }
    }

    private func updatePowerSchedule() {
        let needsSafety = latestState.clamshellRequested || latestState.clamshellArmed
            || latestState.powerKeep.preventIdleSleep != .off
        let needsLiveBattery = isPopoverOpen && !samplingSuspended
        guard isRunning, (needsSafety || needsLiveBattery), suspension.allowsSafetyMonitoring else {
            polling.cancel(.power)
            return
        }
        let tolerance = min(.seconds(2), powerScheduleInterval * 0.2)
        polling.schedule(.power, every: powerScheduleInterval, tolerance: tolerance) { [weak self] in
            await self?.performPowerScheduleTick()
        }
    }

    func performPowerScheduleTick() async {
        guard isRunning, suspension.allowsSafetyMonitoring else { return }
        let needsSafety = latestState.clamshellRequested || latestState.clamshellArmed
            || latestState.powerKeep.preventIdleSleep != .off
        if needsSafety {
            _ = await coordinator.evaluatePowerSafety()
        } else {
            await coordinator.refreshPowerSource()
        }
        await publishState()
    }

    private func refreshPowerSafety() {
        guard isRunning, suspension.allowsSafetyMonitoring else { return }
        spawn {
            _ = await coordinator.evaluatePowerSafety()
            await publishState()
        }
    }

    func handleSystemWillSleep() {
        suspension.isSystemSleeping = true
        updateSampling()
    }

    func handleSystemDidWake() {
        suspension.isSystemSleeping = false
        updateSampling()
        refreshDisplays()
    }

    func handleScreensDidSleep() {
        suspension.isScreenSleeping = true
        updateSampling()
    }

    func handleScreensDidWake() {
        suspension.isScreenSleeping = false
        updateSampling()
    }

    func handleSessionDidResignActive() {
        suspension.isSessionInactive = true
        updateSampling()
    }

    func handleSessionDidBecomeActive() {
        suspension.isSessionInactive = false
        if suspension.isSystemSleeping { suspension.isSystemSleeping = false }
        updateSampling()
    }

    func handleScreenLocked() {
        suspension.isScreenLocked = true
        updateSampling()
    }

    func handleScreenUnlocked() {
        suspension.isScreenLocked = false
        if suspension.isSystemSleeping { suspension.isSystemSleeping = false }
        updateSampling()
    }

    private func installLifecycleObservers() {
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.willSleepNotification) { $0.handleSystemWillSleep() }
        observe(workspace, NSWorkspace.didWakeNotification) { $0.handleSystemDidWake() }
        observe(workspace, NSWorkspace.screensDidSleepNotification) { $0.handleScreensDidSleep() }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { $0.handleScreensDidWake() }
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification) { $0.handleSessionDidResignActive() }
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { $0.handleSessionDidBecomeActive() }
        let distributed = DistributedNotificationCenter.default()
        observe(distributed, Notification.Name("com.apple.screenIsLocked")) { $0.handleScreenLocked() }
        observe(distributed, Notification.Name("com.apple.screenIsUnlocked")) { $0.handleScreenUnlocked() }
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
        clipboardMonitor?.setPollingState(
            suspended: samplingSuspended,
            sessionInactive: suspension.isSessionInactive || suspension.isScreenLocked
        )
        processDrilldown.setPopoverVisible(isPopoverOpen && !samplingSuspended)
        refreshSchedules()
        updateAutoCheckSchedule()
        refreshVisibleTab()
        if !samplingSuspended { refreshPowerSafety() }
    }

    func publishState() async {
        guard isRunning else { return }
        while let existing = publishTask {
            publishPending = true
            await existing.value
            guard isRunning else { return }
            if !publishPending { return }
        }
        publishToken &+= 1
        let token = publishToken
        let task = Task<Void, Never> { @MainActor [weak self] in
            await self?.runPublishLoop(token: token)
        }
        publishTask = task
        await task.value
    }

    private func runPublishLoop(token: UInt64) async {
        defer {
            if publishToken == token {
                publishTask = nil
            }
        }
        while isRunning {
            publishPending = false
            let snapshot = await coordinator.stateSnapshot()
            guard isRunning, snapshot.revision >= lastAppliedRevision else { return }
            lastAppliedRevision = snapshot.revision
            let newState = snapshot.state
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
            if clamshellError != newState.clamshellError {
                clamshellError = newState.clamshellError
                if newState.clamshellError != nil && activeQuickPanel == .none {
                    activeQuickPanel = .clamshell
                }
            }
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
            if case .readyToInstall = updateState, canCommitSilentUpdateNow() {
                schedulePendingSilentUpdateCommitIfSafe()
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
