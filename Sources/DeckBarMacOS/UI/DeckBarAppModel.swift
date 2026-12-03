#if os(macOS)
import AppKit
import Combine
import DeckBarCore
import Foundation
import ServiceManagement

@MainActor
final class DeckBarAppModel: ObservableObject, @unchecked Sendable {
    @Published private(set) var state = DeckBarState()
    @Published private(set) var cpuHistory: [Double] = []
    @Published private(set) var memoryHistory: [Double] = []
    @Published private(set) var networkDownHistory: [Double] = []
    @Published var launchAtLogin: Bool
    @Published var showsMenuBarSummary: Bool
    @Published var menuBarShowsCPU: Bool
    @Published var menuBarShowsNetwork: Bool
    @Published var menuBarShowsMemory: Bool
    @Published var menuBarShowsTemperature: Bool
    @Published var menuBarShowsQuota: Bool
    @Published var errorMessage: String?
    @Published private(set) var isRefreshingUsbC = false
    @Published private(set) var usbCLastUpdatedAt: Date?
    @Published private(set) var usbCError: String?
    @Published private(set) var updateState: UpdateState = .idle
    @Published private(set) var updateAuthSource: UpdateAuthSource = .none
    @Published private(set) var autoCheckUpdates: Bool
    @Published private(set) var dismissedUpdateTagName: String?
    @Published var hasCompletedOnboarding: Bool {
        didSet {
            UserDefaults.standard.set(hasCompletedOnboarding, forKey: "app.hasCompletedOnboarding")
        }
    }

    var onRequestClosePopover: (() -> Void)?

    let agentQuotaHub: AgentQuotaHub
    let quotaNotifier: any QuotaAlertSending
    private let coordinator: DeckBarCoordinator
    private let updateService: AppUpdaterService
    private var telemetryTask: Task<Void, Never>?
    private var powerTask: Task<Void, Never>?
    private var updateAutoCheckTask: Task<Void, Never>?
    private var updateConfigurationTask: Task<Void, Never>?
    private var isPopoverOpen = false
    private var lastBrightnessLiveWriteAt: [DisplayID: Date] = [:]
    private var lastVolumeLiveWriteAt: [DisplayID: Date] = [:]
    private var pendingBrightnessLiveTasks: [DisplayID: Task<Void, Never>] = [:]
    private var pendingVolumeLiveTasks: [DisplayID: Task<Void, Never>] = [:]

    private static let liveUpdateThrottleInterval: TimeInterval = 0.04

    convenience init() {
        let quotaHub = AgentQuotaHub(providers: MacAgentQuotaProviderFactory.makeDefaultProviders())
        let notifier = MacQuotaNotifier()
        self.init(
            coordinator: DeckBarCoordinator(
                displayBackend: MacDisplayBackend(),
                telemetryBackend: MacTelemetryBackend(),
                powerBackend: MacPowerBackend(),
                usbCInspector: UsbCInspectorService(backend: MacUsbCBackend()),
                clamshellBackend: MacClamshellBackend(),
                agentQuotaHub: quotaHub
            ),
            agentQuotaHub: quotaHub,
            quotaNotifier: notifier,
            updateService: Self.makeDefaultUpdateService()
        )
    }

    init(
        coordinator: DeckBarCoordinator,
        agentQuotaHub: AgentQuotaHub,
        quotaNotifier: any QuotaAlertSending,
        updateService: AppUpdaterService? = nil
    ) {
        self.coordinator = coordinator
        self.agentQuotaHub = agentQuotaHub
        self.quotaNotifier = quotaNotifier
        self.updateService = updateService ?? Self.makeDefaultUpdateService()
        let defaults = UserDefaults.standard
        launchAtLogin = SMAppService.mainApp.status == .enabled
        showsMenuBarSummary = defaults.object(forKey: "menuBar.showsSummary") as? Bool ?? true
        menuBarShowsCPU = defaults.object(forKey: "menuBar.showsCPU") as? Bool ?? true
        menuBarShowsNetwork = defaults.object(forKey: "menuBar.showsNetwork") as? Bool ?? true
        menuBarShowsMemory = defaults.object(forKey: "menuBar.showsMemory") as? Bool ?? false
        menuBarShowsTemperature = defaults.object(forKey: "menuBar.showsTemperature") as? Bool ?? false
        menuBarShowsQuota = defaults.object(forKey: "menuBar.showsQuota") as? Bool ?? true
        hasCompletedOnboarding = defaults.object(forKey: "app.hasCompletedOnboarding") as? Bool ?? false
        autoCheckUpdates = defaults.object(forKey: "updates.autoCheckEnabled") as? Bool ?? true
        dismissedUpdateTagName = defaults.string(forKey: "updates.dismissedTagName")
    }

    func start() {
        guard telemetryTask == nil else { return }
        updateConfigurationTask = Task { [weak self] in
            await self?.configureUpdateService()
        }
        updateAutoCheckTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled, let self else { return }
            await self.performUpdateCheck(manual: false)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 21_600_000_000_000)
                guard !Task.isCancelled else { return }
                await self.performUpdateCheck(manual: false)
            }
        }
        telemetryTask = Task { [weak self] in
            guard let self else { return }
            await self.initialLoad()
            while !Task.isCancelled {
                await self.refreshTelemetryCycle()
                let interval = max(0.5, self.state.telemetryProfile.interval)
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
        powerTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                _ = await self.coordinator.evaluatePowerSafety()
                await self.publishState()
                try? await Task.sleep(nanoseconds: 10_000_000_000)
            }
        }
    }

    func stop() {
        telemetryTask?.cancel()
        powerTask?.cancel()
        updateAutoCheckTask?.cancel()
        telemetryTask = nil
        powerTask = nil
        updateAutoCheckTask = nil
    }

    func prepareForTermination() async {
        stop()
        await coordinator.prepareForTermination()
    }

    func setPopoverVisible(_ visible: Bool) {
        isPopoverOpen = visible
        Task {
            await coordinator.updateTelemetryPresentation(TelemetryPresentationContext(
                isPopoverOpen: visible,
                showsMenuBarSummary: showsMenuBarSummary
            ))
            if visible {
                await coordinator.refreshTelemetry()
                _ = await coordinator.refreshAgentQuota()
                await publishState()
            }
        }
    }

    func refreshDisplays() {
        Task {
            await coordinator.handleDisplayConfigurationChanged()
            await publishState()
        }
    }

    func setBrightness(displayID: DisplayID, value: Double) {
        pendingBrightnessLiveTasks[displayID]?.cancel()
        pendingBrightnessLiveTasks[displayID] = nil
        Task {
            do {
                try await coordinator.setBrightness(NormalizedLevel(value), for: displayID)
            } catch {
                errorMessage = error.localizedDescription
            }
            await publishState()
        }
    }

    func setBrightnessLive(displayID: DisplayID, value: Double) {
        scheduleLiveWrite(displayID: displayID, value: value, kind: .brightness)
    }

    func setVolume(displayID: DisplayID, value: Double) {
        pendingVolumeLiveTasks[displayID]?.cancel()
        pendingVolumeLiveTasks[displayID] = nil
        Task {
            do {
                try await coordinator.setVolume(NormalizedLevel(value), for: displayID)
            } catch {
                errorMessage = error.localizedDescription
            }
            await publishState()
        }
    }

    func setVolumeLive(displayID: DisplayID, value: Double) {
        scheduleLiveWrite(displayID: displayID, value: value, kind: .volume)
    }

    func setMuted(displayID: DisplayID, muted: Bool) {
        Task {
            do {
                try await coordinator.setMuted(muted, for: displayID)
            } catch {
                errorMessage = error.localizedDescription
            }
            await publishState()
        }
    }

    func synchronizeBrightness() {
        Task {
            do {
                _ = try await coordinator.synchronizeBrightness()
            } catch {
                errorMessage = error.localizedDescription
            }
            await publishState()
        }
    }

    func setExternalOnlyMode(enabled: Bool) {
        Task {
            do {
                try await coordinator.setExternalOnlyMode(enabled: enabled)
            } catch {
                errorMessage = error.localizedDescription
            }
            await publishState()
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

    func refreshAgentQuota() {
        Task {
            let beforeCount = state.quotaAlerts.count
            _ = await coordinator.refreshAgentQuota(force: true)
            await publishState()
            for alert in state.quotaAlerts.dropFirst(beforeCount) {
                _ = await quotaNotifier.send(alert)
            }
        }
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
        showsMenuBarSummary = enabled
        UserDefaults.standard.set(enabled, forKey: "menuBar.showsSummary")
        setPopoverVisible(isPopoverOpen)
    }

    func setMenuBarItem(_ item: MenuBarMetric, enabled: Bool) {
        switch item {
        case .cpu: menuBarShowsCPU = enabled
        case .network: menuBarShowsNetwork = enabled
        case .memory: menuBarShowsMemory = enabled
        case .temperature: menuBarShowsTemperature = enabled
        case .quota: menuBarShowsQuota = enabled
        }
        UserDefaults.standard.set(enabled, forKey: item.defaultsKey)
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
        switch state.powerKeep.preventIdleSleep {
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

    var enabledMenuBarMetrics: Set<MenuBarMetric> {
        var metrics = Set<MenuBarMetric>()
        if menuBarShowsCPU { metrics.insert(.cpu) }
        if menuBarShowsNetwork { metrics.insert(.network) }
        if menuBarShowsMemory { metrics.insert(.memory) }
        if menuBarShowsTemperature { metrics.insert(.temperature) }
        if menuBarShowsQuota { metrics.insert(.quota) }
        return metrics
    }

    func menuBarSummaryText(for metrics: Set<MenuBarMetric>) -> String {
        guard !metrics.isEmpty, let telemetry = state.telemetry else { return "" }
        let memoryFraction: Double? = telemetry.memoryTotalBytes > 0
            ? Double(telemetry.memoryUsedBytes) / Double(telemetry.memoryTotalBytes)
            : nil
        return MenuBarSummaryFormatter.text(
            input: MenuBarSummaryInput(
                cpuFraction: telemetry.cpuTotal,
                networkDownBytesPerSecond: telemetry.netDownBytesPerSec,
                memoryFraction: memoryFraction,
                temperatureCelsius: telemetry.cpuTempCelsius,
                quotaRemainingPercent: state.agentQuotaMenuSummary?.lowestRemainingPercent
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

    private enum LiveWriteKind {
        case brightness
        case volume
    }

    private func scheduleLiveWrite(displayID: DisplayID, value: Double, kind: LiveWriteKind) {
        let now = Date()
        let lastWriteAt = kind == .brightness ? lastBrightnessLiveWriteAt[displayID] : lastVolumeLiveWriteAt[displayID]
        let elapsed = lastWriteAt.map(now.timeIntervalSince) ?? .infinity
        if elapsed >= Self.liveUpdateThrottleInterval {
            recordLiveWrite(displayID: displayID, kind: kind, at: now)
            Task { [weak self] in
                await self?.performLiveWrite(displayID: displayID, value: value, kind: kind)
            }
            return
        }

        let delay = max(0.001, Self.liveUpdateThrottleInterval - elapsed)
        cancelPendingLiveWrite(displayID: displayID, kind: kind)
        let task = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.recordLiveWrite(displayID: displayID, kind: kind, at: Date())
            await self.performLiveWrite(displayID: displayID, value: value, kind: kind)
            self.clearPendingLiveWrite(displayID: displayID, kind: kind)
        }
        storePendingLiveWrite(task, displayID: displayID, kind: kind)
    }

    private func performLiveWrite(displayID: DisplayID, value: Double, kind: LiveWriteKind) async {
        do {
            switch kind {
            case .brightness:
                try await coordinator.setBrightness(NormalizedLevel(value), for: displayID)
            case .volume:
                try await coordinator.setVolume(NormalizedLevel(value), for: displayID)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        await publishState(recordTelemetryHistory: false)
    }

    private func recordLiveWrite(displayID: DisplayID, kind: LiveWriteKind, at date: Date) {
        switch kind {
        case .brightness: lastBrightnessLiveWriteAt[displayID] = date
        case .volume: lastVolumeLiveWriteAt[displayID] = date
        }
    }

    private func cancelPendingLiveWrite(displayID: DisplayID, kind: LiveWriteKind) {
        switch kind {
        case .brightness:
            pendingBrightnessLiveTasks[displayID]?.cancel()
            pendingBrightnessLiveTasks[displayID] = nil
        case .volume:
            pendingVolumeLiveTasks[displayID]?.cancel()
            pendingVolumeLiveTasks[displayID] = nil
        }
    }

    private func storePendingLiveWrite(_ task: Task<Void, Never>, displayID: DisplayID, kind: LiveWriteKind) {
        switch kind {
        case .brightness: pendingBrightnessLiveTasks[displayID] = task
        case .volume: pendingVolumeLiveTasks[displayID] = task
        }
    }

    private func clearPendingLiveWrite(displayID: DisplayID, kind: LiveWriteKind) {
        switch kind {
        case .brightness: pendingBrightnessLiveTasks[displayID] = nil
        case .volume: pendingVolumeLiveTasks[displayID] = nil
        }
    }

    private func performUsbCRefresh() async {
        guard !isRefreshingUsbC else { return }
        isRefreshingUsbC = true
        defer { isRefreshingUsbC = false }
        _ = await coordinator.refreshUsbCPorts()
        let refreshedState = await coordinator.state
        usbCLastUpdatedAt = Date()
        usbCError = refreshedState.usbCError
        await publishState()
    }

    private func initialLoad() async {
        await coordinator.updateTelemetryPresentation(TelemetryPresentationContext(
            isPopoverOpen: isPopoverOpen,
            showsMenuBarSummary: showsMenuBarSummary
        ))
        _ = await coordinator.refreshDisplays()
        await coordinator.refreshPowerSource()
        await performUsbCRefresh()
        _ = await coordinator.refreshAgentQuota()
        await refreshTelemetryCycle()
    }

    private func refreshTelemetryCycle() async {
        await coordinator.updateTelemetryPresentation(TelemetryPresentationContext(
            isPopoverOpen: isPopoverOpen,
            showsMenuBarSummary: showsMenuBarSummary
        ))
        await coordinator.refreshTelemetry()
        await publishState()
    }

    private func publishState(recordTelemetryHistory: Bool = true) async {
        let newState = await coordinator.state
        state = newState
        usbCError = newState.usbCError
        guard recordTelemetryHistory, let telemetry = newState.telemetry else { return }
        append(&cpuHistory, value: telemetry.cpuTotal)
        if telemetry.memoryTotalBytes > 0 {
            append(&memoryHistory, value: Double(telemetry.memoryUsedBytes) / Double(telemetry.memoryTotalBytes))
        }
        append(&networkDownHistory, value: Double(telemetry.netDownBytesPerSec))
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
