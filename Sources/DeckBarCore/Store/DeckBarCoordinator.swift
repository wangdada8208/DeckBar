import Foundation

public actor DeckBarCoordinator {
    public private(set) var state: DeckBarState {
        didSet { stateRevision &+= 1 }
    }

    /// Monotonically increases on every state mutation. Publishers snapshot
    /// (revision, state) atomically and drop anything older than what they
    /// already applied, so a slow concurrent publish can never roll the UI back.
    public private(set) var stateRevision: UInt64 = 0

    private let displayBackend: any DisplayBackend
    private let telemetryBackend: any TelemetryBackend
    private let powerBackend: any PowerBackend
    private let clock: any Clock
    private let usbCInspector: UsbCInspectorService?
    private let clamshellBackend: (any ClamshellBackend)?
    private let agentQuotaHub: AgentQuotaHub?
    private let externalVolumeBackend: (any ExternalVolumeBackend)?
    private let bluetoothBatteryBackend: (any BluetoothBatteryBackend)?
    private struct ClamshellTemperatureReading {
        let celsius: Double
        let sequence: UInt64
    }

    private var telemetryCaptureGeneration = 0
    private var telemetrySampleSequence: UInt64 = 0
    private var lastAppliedTelemetrySequence: UInt64 = 0
    private var lastTelemetryCapturedAt: ContinuousClock.Instant?
    private var clamshellToggleGeneration = 0
    private var clamshellRequestGeneration = 0
    private var clamshellPendingUserEnableGeneration: Int?
    private var clamshellLastValidTemperature: ClamshellTemperatureReading?
    private var clamshellSafetyTask: Task<ClamshellSafetyDecision?, Never>?
    private var clamshellTerminating = false
    private var clamshellRecoveryPending = false
    private var clamshellRecoveryError: String?
    private var clamshellDisarmErrorPendingClear: String?
    private var hasAttemptedUnresponsiveHelperRepair = false
    private var clamshellRepairAttemptSequence: UInt64 = 0
    private var lastUnresponsiveHelperRepairOutcome: ClamshellHelperInstallOutcome?
    private var latestClamshellGuideCheck: ClamshellAuthGuideCheckResult?
    public var latestClamshellHelperCheck: ClamshellAuthGuideCheckResult? { latestClamshellGuideCheck }
    private var displayRefreshGeneration = 0
    private var panelPolicyTask: Task<Void, Error>?
    private var panelSuppressionRequest: PanelSuppressionRequest?
    private var quotaAlertEvaluator = QuotaAlertEvaluator()
    private var refreshTasks: [String: Task<Void, Never>] = [:]

    public init(
        displayBackend: any DisplayBackend,
        telemetryBackend: any TelemetryBackend,
        powerBackend: any PowerBackend,
        clock: any Clock = SystemClock(),
        usbCInspector: UsbCInspectorService? = nil,
        clamshellBackend: (any ClamshellBackend)? = nil,
        agentQuotaHub: AgentQuotaHub? = nil,
        externalVolumeBackend: (any ExternalVolumeBackend)? = nil,
        bluetoothBatteryBackend: (any BluetoothBatteryBackend)? = nil,
        initialState: DeckBarState = DeckBarState()
    ) {
        self.displayBackend = displayBackend
        self.telemetryBackend = telemetryBackend
        self.powerBackend = powerBackend
        self.clock = clock
        self.usbCInspector = usbCInspector
        self.clamshellBackend = clamshellBackend
        self.agentQuotaHub = agentQuotaHub
        self.externalVolumeBackend = externalVolumeBackend
        self.bluetoothBatteryBackend = bluetoothBatteryBackend
        self.state = initialState
        self.clamshellLastValidTemperature = initialState.telemetry?.cpuTempCelsius.map {
            ClamshellTemperatureReading(celsius: $0, sequence: 0)
        }
    }

    public func seedDisplays(_ displays: [DisplayItem]) {
        guard state.displays.isEmpty else { return }
        state.displays = displays
    }

    @discardableResult
    public func refreshDisplays() async -> [DisplayItem] {
        displayRefreshGeneration += 1
        let generation = displayRefreshGeneration
        do {
            let displays = try await displayBackend.listDisplays()
            guard generation == displayRefreshGeneration else { return state.displays }
            state.displays = displays
            if !displays.contains(where: { !$0.isBuiltIn && $0.isOnline }) {
                panelSuppressionRequest?.invalidate()
            }
            state.displayError = nil
            try await applyBuiltInPanelPolicy()
        } catch {
            guard generation == displayRefreshGeneration else { return state.displays }
            state.displayError = DeckBarErrorFormatter.message(for: error, domain: .display)
        }
        return state.displays
    }

    public func handleDisplayConfigurationChanged() async {
        _ = await refreshDisplays()
    }

    public func setBrightness(_ level: NormalizedLevel, for displayID: DisplayID) async throws {
        guard state.displays.contains(where: { $0.id == displayID }) else {
            throw DeckBarError.displayNotFound(displayID)
        }
        try await displayBackend.setBrightness(level, for: displayID)
        updateDisplay(displayID) { $0.brightness = level }
    }

    public func setVolume(_ level: NormalizedLevel, for displayID: DisplayID) async throws {
        guard let display = state.displays.first(where: { $0.id == displayID }) else {
            throw DeckBarError.displayNotFound(displayID)
        }
        guard display.supportsVolume else {
            throw DeckBarError.unsupported("显示器 \(display.name) 不支持音量调节")
        }
        try await displayBackend.setVolume(level, for: displayID)
        updateDisplay(displayID) { $0.volume = level }
    }

    public func setMuted(_ muted: Bool, for displayID: DisplayID) async throws {
        guard state.displays.contains(where: { $0.id == displayID }) else {
            throw DeckBarError.displayNotFound(displayID)
        }
        try await displayBackend.setMuted(muted, for: displayID)
        updateDisplay(displayID) { $0.isMuted = muted }
    }

    @discardableResult
    public func synchronizeBrightness(target requestedTarget: NormalizedLevel? = nil) async throws -> Int {
        let target = requestedTarget ?? DisplaySyncPlanner.preferredSyncTarget(displays: state.displays)
        guard let target else { return 0 }
        let plan = DisplaySyncPlanner.synchronizedBrightnessPlan(displays: state.displays, target: target)
        var firstError: Error?
        var successfulCount = 0

        for (displayID, level) in plan {
            do {
                try await displayBackend.setBrightness(level, for: displayID)
                updateDisplay(displayID) { $0.brightness = level }
                successfulCount += 1
            } catch {
                if firstError == nil { firstError = error }
            }
        }

        if let firstError { throw firstError }
        return successfulCount
    }

    public func setExternalOnlyMode(enabled: Bool) async throws {
        state.externalOnlyModeRequested = enabled
        if !enabled { panelSuppressionRequest?.invalidate() }
        try await applyBuiltInPanelPolicy()
    }

    public func refreshTelemetry(demand: TelemetryDemand? = nil, presentation: TelemetryPresentationContext? = nil) async {
        guard !Task.isCancelled else { return }
        if let presentation { updateTelemetryPresentation(presentation) }
        telemetryCaptureGeneration += 1
        let generation = telemetryCaptureGeneration
        let sampleSequence = nextTelemetrySampleSequence()
        do {
            let profile = state.telemetryProfile
            let needsSafetyTemperature = state.clamshellRequested || state.clamshellArmed || state.powerKeep.preventIdleSleep != .off
            let captureProfile: TelemetryRateProfile
            if needsSafetyTemperature && !profile.includesTemperature {
                captureProfile = profile == .menuBarVisible ? .menuBarTemperature : .backgroundTemperature
            } else {
                captureProfile = profile
            }
            let snapshot: SystemSnapshot
            if var demand {
                if needsSafetyTemperature { demand.insert(.temperature) }
                snapshot = try await telemetryBackend.captureSnapshot(using: captureProfile, demand: demand)
            } else {
                snapshot = try await telemetryBackend.captureSnapshot(using: captureProfile)
            }
            guard !Task.isCancelled, generation == telemetryCaptureGeneration else { return }
            if applyTelemetrySnapshot(snapshot, sequence: sampleSequence, capturedAt: ContinuousClock.now) {
                state.telemetryError = nil
            }
        } catch {
            guard !Task.isCancelled, generation == telemetryCaptureGeneration else { return }
            state.telemetryError = DeckBarErrorFormatter.message(for: error, domain: .telemetry)
        }
    }

    public func updateTelemetryPresentation(_ context: TelemetryPresentationContext) {
        guard !Task.isCancelled else { return }
        state.telemetryProfile = TelemetryRatePolicy.profile(for: context)
    }

    public func invalidateRateBaselines(for demand: TelemetryDemand) async {
        await telemetryBackend.invalidateRateBaselines(for: demand)
    }


    private var refreshTaskTokens: [String: UUID] = [:]

    private func runSingleFlightRefresh(key: String, work: @escaping () async -> Void) async {
        while let task = refreshTasks[key] { await task.value }
        let token = UUID()
        let task = Task {
            await work()
            if refreshTaskTokens[key] == token {
                refreshTasks[key] = nil
                refreshTaskTokens[key] = nil
            }
        }
        refreshTasks[key] = task
        refreshTaskTokens[key] = token
        await task.value
    }

    @discardableResult
    public func refreshUsbCPorts(force: Bool = false) async -> [UsbCPortStatus] {
        guard let usbCInspector else {
            state.usbCError = DeckBarErrorFormatter.backendNotConfiguredMessage(for: .usbC)
            return []
        }
        await runSingleFlightRefresh(key: "usbC") { [usbCInspector] in
            do {
                self.state.usbCPorts = try await usbCInspector.inspect(force: force)
                self.state.usbCError = nil
            } catch {
                self.state.usbCError = DeckBarErrorFormatter.message(for: error, domain: .usbC)
            }
        }
        return state.usbCPorts
    }

    @discardableResult
    public func refreshExternalVolumes() async -> [ExternalVolumeInfo] {
        guard let externalVolumeBackend else { return state.externalVolumes }
        await runSingleFlightRefresh(key: "externalVolumes") { [externalVolumeBackend] in
            self.state.externalVolumes = await externalVolumeBackend.listExternalVolumes()
        }
        return state.externalVolumes
    }

    @discardableResult
    public func ejectExternalVolume(id: String) async -> VolumeEjectResult? {
        guard let externalVolumeBackend,
              let index = state.externalVolumes.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        let target = state.externalVolumes[index]
        state.externalVolumes[index].isEjecting = true
        let result = await externalVolumeBackend.ejectVolume(
            at: target.mountPath,
            volumeID: target.id,
            volumeName: target.name
        )
        state.externalVolumes = await externalVolumeBackend.listExternalVolumes()
        return result
    }

    /// Marks volumes ejecting (idempotent) and bumps the revision via the
    /// normal state mutation, so the view model can publish "推出中"
    /// immediately instead of only after the blocking eject finishes.
    /// The eject methods themselves also set the flag, keeping the
    /// coordinator correct when called without this pre-mark.
    public func markVolumesEjecting(ids: [String]) {
        let targets = Set(ids)
        guard !targets.isEmpty else { return }
        for index in state.externalVolumes.indices where targets.contains(state.externalVolumes[index].id) {
            state.externalVolumes[index].isEjecting = true
        }
    }

    @discardableResult
    public func ejectAllExternalVolumes() async -> [VolumeEjectResult] {
        guard let externalVolumeBackend else { return [] }
        let targets = state.externalVolumes
        guard !targets.isEmpty else { return [] }
        for index in state.externalVolumes.indices {
            state.externalVolumes[index].isEjecting = true
        }
        var results: [VolumeEjectResult] = []
        results.reserveCapacity(targets.count)
        for target in targets {
            let result = await externalVolumeBackend.ejectVolume(
                at: target.mountPath,
                volumeID: target.id,
                volumeName: target.name
            )
            results.append(result)
        }
        state.externalVolumes = await externalVolumeBackend.listExternalVolumes()
        return results
    }

    @discardableResult
    public func refreshBluetoothPeripherals(allowAudioFallback: Bool = true, force: Bool = false) async -> [BluetoothPeripheralBattery] {
        guard let bluetoothBatteryBackend else { return state.bluetoothPeripherals }
        await runSingleFlightRefresh(key: "bluetooth") { [bluetoothBatteryBackend] in
            self.state.bluetoothPeripherals = await bluetoothBatteryBackend.collectConnectedBatteries(allowAudioFallback: allowAudioFallback, force: force)
        }
        return state.bluetoothPeripherals
    }

    private func nextTelemetrySampleSequence() -> UInt64 {
        telemetrySampleSequence += 1
        return telemetrySampleSequence
    }

    private func recordClamshellTemperature(from snapshot: SystemSnapshot, sequence: UInt64) {
        guard let celsius = snapshot.cpuTempCelsius else { return }
        if let existing = clamshellLastValidTemperature, sequence < existing.sequence {
            return
        }
        clamshellLastValidTemperature = ClamshellTemperatureReading(celsius: celsius, sequence: sequence)
    }

    private func applyTelemetrySnapshot(
        _ snapshot: SystemSnapshot,
        sequence: UInt64,
        capturedAt: ContinuousClock.Instant
    ) -> Bool {
        recordClamshellTemperature(from: snapshot, sequence: sequence)
        guard sequence >= lastAppliedTelemetrySequence else { return false }
        state.telemetry = snapshot
        lastAppliedTelemetrySequence = sequence
        lastTelemetryCapturedAt = capturedAt
        return true
    }

    private func hasFreshClamshellTemperature() -> Bool {
        guard let telemetry = state.telemetry, telemetry.cpuTempCelsius != nil else {
            return false
        }
        let wallAge = clock.now().timeIntervalSince(telemetry.timestamp)
        guard wallAge >= 0, wallAge < 15 else {
            return false
        }
        if let capturedAt = lastTelemetryCapturedAt {
            return (ContinuousClock.now - capturedAt) < .seconds(15)
        }
        return true
    }

    private func resolvedClamshellTemperature() -> Double? {
        clamshellLastValidTemperature?.celsius
    }

    public func setClamshellEnabled(_ enabled: Bool) async {
        clamshellToggleGeneration += 1
        let toggleGeneration = clamshellToggleGeneration
        if enabled, !hasFreshClamshellTemperature() {
            let sampleSequence = nextTelemetrySampleSequence()
            let sample = try? await telemetryBackend.captureSnapshot(using: .backgroundTemperature, demand: .temperature)
            let capturedAt = ContinuousClock.now
            if let sample {
                recordClamshellTemperature(from: sample, sequence: sampleSequence)
            }
            guard toggleGeneration == clamshellToggleGeneration else { return }
            if let sample {
                _ = applyTelemetrySnapshot(sample, sequence: sampleSequence, capturedAt: capturedAt)
            }
        }
        clamshellRequestGeneration += 1
        let generation = clamshellRequestGeneration
        state.clamshellRequested = enabled
        clamshellPendingUserEnableGeneration = enabled ? generation : nil
        _ = await evaluateClamshellSafety()
    }

    @discardableResult
    public func installClamshellHelper() async -> ClamshellHelperStatus? {
        await installClamshellHelperOutcome()?.status
    }

    @discardableResult
    public func installClamshellHelperOutcome() async -> ClamshellHelperInstallOutcome? {
        guard let clamshellBackend else {
            let message = DeckBarErrorFormatter.backendNotConfiguredMessage(for: .clamshell)
            state.clamshellError = message
            latestClamshellGuideCheck = ClamshellAuthGuideCheckResult.evaluate(
                registrationStatus: .unavailable(message),
                runtimeStatus: nil,
                clamshellError: message
            )
            return nil
        }
        var outcome = await Task.detached { clamshellBackend.installHelperOutcome() }.value
        let repairSequenceBefore = clamshellRepairAttemptSequence
        if outcome.status == .ready, !clamshellTerminating, !state.clamshellArmed, !clamshellRecoveryPending {
            hasAttemptedUnresponsiveHelperRepair = false
        }
        clamshellRequestGeneration += 1
        clamshellPendingUserEnableGeneration = nil
        _ = await evaluateClamshellSafety()
        if outcome.status == .ready,
           clamshellRepairAttemptSequence != repairSequenceBefore,
           let repaired = lastUnresponsiveHelperRepairOutcome {
            if latestClamshellGuideCheck?.isReady == true, repaired.status == .ready {
                outcome = ClamshellHelperInstallOutcome(status: .ready)
            } else {
                outcome = repaired
            }
        }
        if latestClamshellGuideCheck?.isReady == true {
            state.clamshellError = nil
        }
        return outcome
    }

    public func checkClamshellHelperHealth(allowUnresponsiveRepair: Bool = false) async -> ClamshellAuthGuideCheckResult {
        if let inFlight = clamshellSafetyTask {
            _ = await inFlight.value
        }
        if allowUnresponsiveRepair, !clamshellTerminating, !state.clamshellArmed, !clamshellRecoveryPending {
            hasAttemptedUnresponsiveHelperRepair = false
        }
        _ = await evaluateClamshellSafety()
        return latestClamshellGuideCheck ?? ClamshellAuthGuideCheckResult.evaluate(
            registrationStatus: state.clamshellHelperStatus ?? .notInstalled,
            runtimeStatus: nil,
            clamshellError: clamshellRecoveryPending ? state.clamshellError : nil
        )
    }

    @discardableResult
    public func evaluateClamshellSafety(isAppTerminating: Bool = false) async -> ClamshellSafetyDecision? {
        clamshellTerminating = clamshellTerminating || isAppTerminating
        if let task = clamshellSafetyTask {
            return await task.value
        }
        let task = Task {
            var generation: Int
            var terminating: Bool
            var decision: ClamshellSafetyDecision?
            repeat {
                generation = clamshellRequestGeneration
                terminating = clamshellTerminating
                decision = await applyClamshellSafety(terminating: terminating, generation: generation)
            } while generation != clamshellRequestGeneration || terminating != clamshellTerminating
            clamshellSafetyTask = nil
            return decision
        }
        clamshellSafetyTask = task
        return await task.value
    }

    private func applyClamshellSafety(terminating: Bool, generation: Int) async -> ClamshellSafetyDecision? {
        guard let clamshellBackend else {
            let message = DeckBarErrorFormatter.backendNotConfiguredMessage(for: .clamshell)
            state.clamshellError = message
            latestClamshellGuideCheck = ClamshellAuthGuideCheckResult.evaluate(
                registrationStatus: .unavailable(message),
                runtimeStatus: nil,
                clamshellError: message
            )
            return nil
        }
        var status = await Task.detached { clamshellBackend.helperStatus() }.value
        var runtimeStatus = status == .ready ? await clamshellBackend.helperRuntimeStatus() : nil
        guard generation == clamshellRequestGeneration, terminating == clamshellTerminating else { return nil }
        var didRepairUnresponsiveHelper = false
        var repairDiagnosticMessage: String?
        if status != .ready || runtimeStatus != nil {
            hasAttemptedUnresponsiveHelperRepair = false
        } else if !terminating, !state.clamshellArmed, !clamshellRecoveryPending, !hasAttemptedUnresponsiveHelperRepair {
            hasAttemptedUnresponsiveHelperRepair = true
            if let repaired = await clamshellBackend.repairUnresponsiveHelper() {
                clamshellRepairAttemptSequence &+= 1
                lastUnresponsiveHelperRepairOutcome = repaired
                guard generation == clamshellRequestGeneration, terminating == clamshellTerminating else { return nil }
                status = repaired.status
                repairDiagnosticMessage = repaired.diagnosticMessage
                if status == .ready {
                    runtimeStatus = await clamshellBackend.helperRuntimeStatus()
                    guard generation == clamshellRequestGeneration, terminating == clamshellTerminating else { return nil }
                    if runtimeStatus != nil {
                        hasAttemptedUnresponsiveHelperRepair = false
                        didRepairUnresponsiveHelper = true
                        repairDiagnosticMessage = nil
                    }
                } else {
                    hasAttemptedUnresponsiveHelperRepair = false
                }
            }
        }
        state.clamshellHelperStatus = status
        let actualArmed = runtimeStatus?.isSleepDisabled
        if let runtimeStatus {
            if runtimeStatus.recoveryPending {
                let message = DeckBarErrorFormatter.clamshellFailureMessage(
                    runtimeStatus.recoveryErrorMessage,
                    arming: false
                )
                clamshellRecoveryPending = true
                clamshellRecoveryError = message
                clamshellDisarmErrorPendingClear = nil
                state.clamshellError = message
            } else {
                if didRepairUnresponsiveHelper {
                    clamshellDisarmErrorPendingClear = nil
                    state.clamshellError = nil
                }
                if clamshellRecoveryPending {
                    clamshellRecoveryPending = false
                    clamshellRecoveryError = nil
                    state.clamshellError = nil
                }
                if !runtimeStatus.isSleepDisabled, let pendingDisarmError = clamshellDisarmErrorPendingClear {
                    clamshellDisarmErrorPendingClear = nil
                    if state.clamshellError == pendingDisarmError {
                        state.clamshellError = nil
                    }
                }
            }
        } else if clamshellRecoveryPending {
            state.clamshellError = state.clamshellError
                ?? clamshellRecoveryError
                ?? DeckBarErrorFormatter.clamshellFailureMessage(nil, arming: false)
        }
        let hasFreshUserEnable = !terminating
            && clamshellPendingUserEnableGeneration == generation
            && state.clamshellRequested
        clamshellPendingUserEnableGeneration = nil
        let watchdogDidExpire = state.clamshellArmed && actualArmed == false && !hasFreshUserEnable
        if let actualArmed { state.clamshellArmed = actualArmed }
        if watchdogDidExpire {
            state.clamshellRequested = false
        }
        let input = ClamshellSafetyInput(
            requestedEnabled: state.clamshellRequested,
            currentlyArmed: state.clamshellArmed,
            isOnACPower: state.batteryStatus?.isOnACPower ?? false,
            batteryPercent: state.batteryStatus?.percentage?.value,
            temperatureCelsius: resolvedClamshellTemperature(),
            isAppTerminating: terminating,
            watchdogDidExpire: watchdogDidExpire
        )
        let decision = ClamshellSafetyController.decision(for: input)
        state.clamshellSafetyExplanation = decision.explanation

        enum ClamshellActionFailure {
            case arm(String)
            case disarm(String)

            var message: String {
                switch self {
                case .arm(let message), .disarm(let message):
                    return message
                }
            }
        }
        var actionFailure: ClamshellActionFailure?
        var shouldRequeryAfterHeartbeatFailure = false

        switch decision.action {
        case .none:
            if !decision.armingAllowed, !state.clamshellArmed, generation == clamshellRequestGeneration {
                state.clamshellRequested = false
            }
            if decision.armingAllowed, state.clamshellArmed, state.clamshellRequested, !terminating {
                if await clamshellBackend.heartbeatClamshellLease(leaseSeconds: 30) {
                    clamshellRecoveryPending = false
                    clamshellRecoveryError = nil
                    clamshellDisarmErrorPendingClear = nil
                    state.clamshellError = nil
                } else if status == .ready {
                    shouldRequeryAfterHeartbeatFailure = true
                }
            }
        case .arm:
            let result = await clamshellBackend.setDisableSleep(true, leaseSeconds: 30)
            state.clamshellArmed = result.success
            clamshellDisarmErrorPendingClear = nil
            if result.success {
                clamshellRecoveryPending = false
                clamshellRecoveryError = nil
                state.clamshellError = nil
            } else {
                if generation == clamshellRequestGeneration {
                    state.clamshellRequested = false
                }
                let message = DeckBarErrorFormatter.clamshellFailureMessage(result.errorMessage, arming: true)
                state.clamshellError = message
                actionFailure = .arm(message)
            }
        case .disarm:
            let result = await clamshellBackend.setDisableSleep(false, leaseSeconds: 30)
            if result.success {
                state.clamshellArmed = false
                clamshellRecoveryPending = false
                clamshellRecoveryError = nil
                clamshellDisarmErrorPendingClear = nil
                if generation == clamshellRequestGeneration { state.clamshellRequested = false }
                state.clamshellError = nil
            } else {
                let message = DeckBarErrorFormatter.clamshellFailureMessage(result.errorMessage, arming: false)
                clamshellDisarmErrorPendingClear = message
                state.clamshellError = message
                actionFailure = .disarm(message)
            }
        }
        func applyPostQueryArmedState(
            _ postRuntime: ClamshellHelperRuntimeStatus,
            syncWatchdogExplanation: Bool
        ) {
            let disarmedFromArmed = state.clamshellArmed && !postRuntime.isSleepDisabled
            state.clamshellArmed = postRuntime.isSleepDisabled
            guard disarmedFromArmed else { return }
            state.clamshellRequested = false
            if syncWatchdogExplanation {
                let postDecision = ClamshellSafetyController.decision(
                    for: ClamshellSafetyInput(
                        requestedEnabled: false,
                        currentlyArmed: false,
                        isOnACPower: state.batteryStatus?.isOnACPower ?? false,
                        batteryPercent: state.batteryStatus?.percentage?.value,
                        temperatureCelsius: resolvedClamshellTemperature(),
                        isAppTerminating: terminating,
                        watchdogDidExpire: true
                    )
                )
                state.clamshellSafetyExplanation = postDecision.explanation
            }
        }
        if let actionFailure {
            guard status == .ready else {
                latestClamshellGuideCheck = ClamshellAuthGuideCheckResult.evaluate(
                    registrationStatus: status,
                    runtimeStatus: nil,
                    clamshellError: actionFailure.message
                )
                return decision
            }
            let postActionRuntime = await clamshellBackend.helperRuntimeStatus()
            guard generation == clamshellRequestGeneration, terminating == clamshellTerminating else { return nil }
            if let postActionRuntime {
                applyPostQueryArmedState(postActionRuntime, syncWatchdogExplanation: false)
                if postActionRuntime.recoveryPending {
                    let recoveryMessage: String
                    if let rawRecovery = postActionRuntime.recoveryErrorMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !rawRecovery.isEmpty {
                        recoveryMessage = DeckBarErrorFormatter.clamshellFailureMessage(rawRecovery, arming: false)
                    } else {
                        recoveryMessage = actionFailure.message
                    }
                    clamshellRecoveryPending = true
                    clamshellRecoveryError = recoveryMessage
                    clamshellDisarmErrorPendingClear = nil
                    state.clamshellError = recoveryMessage
                    latestClamshellGuideCheck = ClamshellAuthGuideCheckResult.evaluate(
                        registrationStatus: status,
                        runtimeStatus: postActionRuntime,
                        clamshellError: recoveryMessage
                    )
                } else {
                    switch actionFailure {
                    case .disarm(let message):
                        clamshellDisarmErrorPendingClear = message
                        latestClamshellGuideCheck = ClamshellAuthGuideCheckResult(
                            registrationStatus: status,
                            runtimeHealth: .recovering(message: message),
                            diagnosticMessage: message
                        )
                    case .arm(let message):
                        latestClamshellGuideCheck = ClamshellAuthGuideCheckResult(
                            registrationStatus: status,
                            runtimeHealth: .unresponsive,
                            diagnosticMessage: message
                        )
                    }
                }
            } else {
                if case .disarm(let message) = actionFailure {
                    clamshellDisarmErrorPendingClear = message
                }
                latestClamshellGuideCheck = ClamshellAuthGuideCheckResult.evaluate(
                    registrationStatus: status,
                    runtimeStatus: nil,
                    clamshellError: actionFailure.message
                )
            }
            return decision
        }

        var resolvedRuntimeStatus = runtimeStatus
        if shouldRequeryAfterHeartbeatFailure {
            let postHeartbeatRuntime = await clamshellBackend.helperRuntimeStatus()
            guard generation == clamshellRequestGeneration, terminating == clamshellTerminating else { return nil }
            resolvedRuntimeStatus = postHeartbeatRuntime
            if let postHeartbeatRuntime {
                applyPostQueryArmedState(postHeartbeatRuntime, syncWatchdogExplanation: true)
                if postHeartbeatRuntime.recoveryPending {
                    let message = DeckBarErrorFormatter.clamshellFailureMessage(
                        postHeartbeatRuntime.recoveryErrorMessage,
                        arming: false
                    )
                    clamshellRecoveryPending = true
                    clamshellRecoveryError = message
                    clamshellDisarmErrorPendingClear = nil
                    state.clamshellError = message
                } else {
                    if clamshellRecoveryPending {
                        clamshellRecoveryPending = false
                        clamshellRecoveryError = nil
                        state.clamshellError = nil
                    }
                    if !postHeartbeatRuntime.isSleepDisabled, let pendingDisarmError = clamshellDisarmErrorPendingClear {
                        clamshellDisarmErrorPendingClear = nil
                        if state.clamshellError == pendingDisarmError {
                            state.clamshellError = nil
                        }
                    }
                }
            }
        }

        let effectiveRuntimeStatus = resolvedRuntimeStatus.map { sample in
            clamshellRecoveryPending
                ? sample
                : ClamshellHelperRuntimeStatus(
                    isSleepDisabled: state.clamshellArmed,
                    recoveryPending: false,
                    recoveryErrorMessage: nil
                )
        }
        let checkError: String?
        if clamshellRecoveryPending {
            checkError = state.clamshellError ?? clamshellRecoveryError
        } else if effectiveRuntimeStatus == nil {
            checkError = clamshellDisarmErrorPendingClear ?? repairDiagnosticMessage
        } else {
            checkError = nil
        }
        latestClamshellGuideCheck = ClamshellAuthGuideCheckResult.evaluate(
            registrationStatus: status,
            runtimeStatus: effectiveRuntimeStatus,
            clamshellError: checkError
        )
        return decision
    }

    @discardableResult
    public func refreshAgentQuota(force: Bool = false) async -> [AgentQuotaSnapshot] {
        guard let agentQuotaHub else {
            state.agentQuotaError = DeckBarErrorFormatter.backendNotConfiguredMessage(for: .agentQuota)
            return []
        }
        let snapshots = await agentQuotaHub.refresh(force: force)
        state.agentQuotaSnapshots = snapshots
        state.agentQuotaMenuSummary = await agentQuotaHub.menuBarSummary()
        state.agentQuotaError = nil
        for snapshot in snapshots {
            if let alert = quotaAlertEvaluator.evaluate(snapshot, now: clock.now()) {
                state.quotaAlerts.append(alert)
            }
        }
        if state.quotaAlerts.count > 50 {
            state.quotaAlerts.removeFirst(state.quotaAlerts.count - 50)
        }
        return snapshots
    }

    public func drainQuotaAlerts() -> [QuotaAlert] {
        let alerts = state.quotaAlerts
        state.quotaAlerts.removeAll(keepingCapacity: false)
        return alerts
    }

    public func setSleepKeepMode(_ mode: SleepKeepMode) async throws {
        let now = clock.now()
        guard mode == .off || PowerPolicy.isModeActive(mode, now: now) else {
            throw DeckBarError.invalidPowerMode
        }
        guard let action = PowerPolicy.transitionAction(
            from: state.powerKeep.preventIdleSleep,
            to: mode,
            now: now
        ) else {
            return
        }

        switch action {
        case .acquireSleepPrevention(let requestedMode):
            try await powerBackend.setSleepPrevention(requestedMode)
            state.powerKeep.preventIdleSleep = requestedMode
            state.powerError = nil
        case .releaseSleepPrevention:
            try await powerBackend.setSleepPrevention(.off)
            state.powerKeep.preventIdleSleep = .off
            state.powerError = nil
        }
    }

    @discardableResult
    public func evaluatePowerSafety() async -> PowerAutoDisableReason? {
        if let battery = try? await powerBackend.batteryStatus() {
            state.batteryStatus = battery
        }

        let sample = PowerSafetySample(
            now: clock.now(),
            batteryPercentage: state.batteryStatus?.percentage,
            isCharging: state.batteryStatus?.isCharging,
            maxTemperatureCelsius: state.telemetry?.cpuTempCelsius
        )

        _ = await evaluateClamshellSafety()
        guard let reason = PowerPolicy.autoDisableReason(state: state.powerKeep, sample: sample) else {
            return nil
        }

        do {
            try await powerBackend.setSleepPrevention(.off)
            state.powerKeep.preventIdleSleep = .off
            state.powerError = nil
        } catch {
            state.powerError = DeckBarErrorFormatter.message(for: error, domain: .power)
        }
        return reason
    }

    public func sleepDisplaysKeepingSystemAwake() async throws {
        if state.powerKeep.preventIdleSleep == .off {
            try await setSleepKeepMode(.indefinite)
        }
        try await powerBackend.sleepDisplaysKeepingSystemAwake()
    }

    /// Renews the helper's sleep-disable lease while clamshell mode stays
    /// armed, so the watchdog does not disarm it after ~30s. Called on the
    /// periodic power-safety schedule; a failed renewal is recovered by the
    /// next `evaluateClamshellSafety` pass (watchdog-expiry detection).
    @discardableResult
    public func heartbeatClamshellLease() async -> Bool {
        guard state.clamshellArmed, state.clamshellRequested, !clamshellTerminating,
              let clamshellBackend else { return false }
        let decision = ClamshellSafetyController.decision(
            for: ClamshellSafetyInput(
                requestedEnabled: state.clamshellRequested,
                currentlyArmed: state.clamshellArmed,
                isOnACPower: state.batteryStatus?.isOnACPower ?? false,
                batteryPercent: state.batteryStatus?.percentage?.value,
                temperatureCelsius: resolvedClamshellTemperature(),
                isAppTerminating: clamshellTerminating,
                watchdogDidExpire: false
            )
        )
        guard decision.armingAllowed, decision.action == .none else { return false }
        return await clamshellBackend.heartbeatClamshellLease(leaseSeconds: 30)
    }

    public func refreshPowerSource() async {
        do {
            state.batteryStatus = try await powerBackend.batteryStatus()
            state.powerError = nil
        } catch {
            state.powerError = DeckBarErrorFormatter.message(for: error, domain: .power)
        }
    }

    public func clearDisplayError() {
        state.displayError = nil
    }

    public func clearTelemetryError() {
        state.telemetryError = nil
    }

    public func clearUsbCError() {
        state.usbCError = nil
    }

    public func clearAgentQuotaError() {
        state.agentQuotaError = nil
    }

    public func clearPowerError() {
        state.powerError = nil
    }

    public func clearClamshellError() {
        state.clamshellError = nil
    }

    /// Atomically pairs the revision with the state it belongs to. Reading
    /// `state` and `stateRevision` in two actor hops lets a newer mutation
    /// slip between them and pair fresh state with a stale revision.
    public func stateSnapshot() -> (revision: UInt64, state: DeckBarState) {
        (stateRevision, state)
    }

    public func prepareForTermination() async {
        try? await powerBackend.releaseAllAssertions()
        _ = await evaluateClamshellSafety(isAppTerminating: true)
        if state.clamshellArmed {
            _ = await clamshellBackend?.disarmSafely()
            state.clamshellArmed = false
        }
        state.externalOnlyModeRequested = false
        panelSuppressionRequest?.invalidate()
        try? await applyBuiltInPanelPolicy(waitForPending: true)
        await displayBackend.restoreSafetyState()
    }

    private func applyBuiltInPanelPolicy(waitForPending: Bool = false) async throws {
        if let task = panelPolicyTask {
            if waitForPending { try await task.value }
            return
        }
        let task = Task {
            defer { panelPolicyTask = nil }
            try await reconcileBuiltInPanel()
        }
        panelPolicyTask = task
        try await task.value
    }

    private func reconcileBuiltInPanel() async throws {
        // Requests arriving during a hardware write update the inputs above.
        // Re-read them before returning, including after a stale suppression.
        while true {
            let decision = BuiltInPanelPolicy.decision(
                externalOnlyModeRequested: state.externalOnlyModeRequested,
                displays: state.displays,
                currentSuppression: state.builtInPanelSuppression
            )
            guard decision != .none else { return }
            if decision == .restore {
                try await displayBackend.setBuiltInPanelSuppressed(false)
                state.builtInPanelSuppression = .none
            } else {
                let request = PanelSuppressionRequest()
                panelSuppressionRequest = request
                defer { panelSuppressionRequest = nil }
                do {
                    try await displayBackend.suppressBuiltInPanel { request.isValid }
                    state.builtInPanelSuppression = .softwareBlackout
                } catch is CancellationError where !request.isValid {
                    continue
                }
            }
        }
    }

    private func updateDisplay(_ displayID: DisplayID, mutate: (inout DisplayItem) -> Void) {
        guard let index = state.displays.firstIndex(where: { $0.id == displayID }) else { return }
        mutate(&state.displays[index])
    }
}

private final class PanelSuppressionRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var valid = true

    var isValid: Bool { lock.withLock { valid } }

    func invalidate() {
        lock.withLock { valid = false }
    }
}
