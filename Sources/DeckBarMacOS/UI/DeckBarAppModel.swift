#if os(macOS)
import Combine
import DeckBarCore
import Foundation
import ServiceManagement

@MainActor
final class DeckBarAppModel: ObservableObject {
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

    let agentQuotaHub: AgentQuotaHub
    let quotaNotifier: MacQuotaNotifier
    private let coordinator: DeckBarCoordinator
    private var telemetryTask: Task<Void, Never>?
    private var powerTask: Task<Void, Never>?
    private var isPopoverOpen = false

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
            quotaNotifier: notifier
        )
    }

    init(coordinator: DeckBarCoordinator, agentQuotaHub: AgentQuotaHub, quotaNotifier: MacQuotaNotifier) {
        self.coordinator = coordinator
        self.agentQuotaHub = agentQuotaHub
        self.quotaNotifier = quotaNotifier
        let defaults = UserDefaults.standard
        launchAtLogin = SMAppService.mainApp.status == .enabled
        showsMenuBarSummary = defaults.object(forKey: "menuBar.showsSummary") as? Bool ?? true
        menuBarShowsCPU = defaults.object(forKey: "menuBar.showsCPU") as? Bool ?? true
        menuBarShowsNetwork = defaults.object(forKey: "menuBar.showsNetwork") as? Bool ?? true
        menuBarShowsMemory = defaults.object(forKey: "menuBar.showsMemory") as? Bool ?? false
        menuBarShowsTemperature = defaults.object(forKey: "menuBar.showsTemperature") as? Bool ?? false
        menuBarShowsQuota = defaults.object(forKey: "menuBar.showsQuota") as? Bool ?? true
    }

    func start() {
        guard telemetryTask == nil else { return }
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
        telemetryTask = nil
        powerTask = nil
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
        Task {
            do {
                try await coordinator.setBrightness(NormalizedLevel(value), for: displayID)
            } catch {
                errorMessage = error.localizedDescription
            }
            await publishState()
        }
    }

    func setVolume(displayID: DisplayID, value: Double) {
        Task {
            do {
                try await coordinator.setVolume(NormalizedLevel(value), for: displayID)
            } catch {
                errorMessage = error.localizedDescription
            }
            await publishState()
        }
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
        Task {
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

    var menuBarSummaryText: String {
        guard showsMenuBarSummary, let telemetry = state.telemetry else { return "" }
        var parts: [String] = []
        if menuBarShowsCPU {
            parts.append("CPU \(TelemetryFormatting.percent(telemetry.cpuTotal))")
        }
        if menuBarShowsNetwork {
            parts.append("↓\(compactBytesPerSecond(telemetry.netDownBytesPerSec))")
        }
        if menuBarShowsMemory, telemetry.memoryTotalBytes > 0 {
            parts.append("M \(TelemetryFormatting.percent(Double(telemetry.memoryUsedBytes) / Double(telemetry.memoryTotalBytes)))")
        }
        if menuBarShowsTemperature, let temperature = telemetry.cpuTempCelsius {
            parts.append(TelemetryFormatting.temperature(temperature))
        }
        if menuBarShowsQuota, let quota = state.agentQuotaMenuSummary {
            parts.append(quota.text)
        }
        return parts.joined(separator: " ")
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

    private func initialLoad() async {
        await coordinator.updateTelemetryPresentation(TelemetryPresentationContext(
            isPopoverOpen: isPopoverOpen,
            showsMenuBarSummary: showsMenuBarSummary
        ))
        _ = await coordinator.refreshDisplays()
        await coordinator.refreshPowerSource()
        _ = await coordinator.refreshUsbCPorts()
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

    private func publishState() async {
        let newState = await coordinator.state
        state = newState
        guard let telemetry = newState.telemetry else { return }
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

    private func compactBytesPerSecond(_ bytes: UInt64) -> String {
        TelemetryFormatting.bytesPerSecond(bytes)
    }
}

enum MenuBarMetric: CaseIterable {
    case cpu
    case network
    case memory
    case temperature
    case quota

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
