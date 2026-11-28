import Foundation

public actor DeckBarCoordinator {
    public private(set) var state: DeckBarState

    private let displayBackend: any DisplayBackend
    private let telemetryBackend: any TelemetryBackend
    private let powerBackend: any PowerBackend
    private let clock: any Clock

    public init(
        displayBackend: any DisplayBackend,
        telemetryBackend: any TelemetryBackend,
        powerBackend: any PowerBackend,
        clock: any Clock = SystemClock(),
        initialState: DeckBarState = DeckBarState()
    ) {
        self.displayBackend = displayBackend
        self.telemetryBackend = telemetryBackend
        self.powerBackend = powerBackend
        self.clock = clock
        self.state = initialState
    }

    @discardableResult
    public func refreshDisplays() async -> [DisplayItem] {
        do {
            let displays = try await displayBackend.listDisplays()
            state.displays = displays
            state.displayError = nil
            try await applyBuiltInPanelPolicy()
        } catch {
            state.displayError = String(describing: error)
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
            throw DeckBarError.unsupported("Volume control is not supported by \(display.name)")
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
        try await applyBuiltInPanelPolicy()
    }

    public func refreshTelemetry() async {
        do {
            let snapshot = try await telemetryBackend.captureSnapshot(using: state.telemetryProfile)
            state.telemetry = snapshot
            state.telemetryError = nil
        } catch {
            state.telemetryError = String(describing: error)
        }
    }

    public func updateTelemetryPresentation(_ context: TelemetryPresentationContext) {
        state.telemetryProfile = TelemetryRatePolicy.profile(for: context)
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
        case .sleepDisplaysKeepingSystemAwake:
            break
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

        guard let reason = PowerPolicy.autoDisableReason(state: state.powerKeep, sample: sample) else {
            return nil
        }

        do {
            try await powerBackend.setSleepPrevention(.off)
            state.powerKeep.preventIdleSleep = .off
            state.powerError = nil
        } catch {
            state.powerError = String(describing: error)
        }
        return reason
    }

    public func sleepDisplaysKeepingSystemAwake() async throws {
        if state.powerKeep.preventIdleSleep == .off {
            try await setSleepKeepMode(.indefinite)
        }
        try await powerBackend.sleepDisplaysKeepingSystemAwake()
    }

    public func refreshPowerSource() async {
        do {
            state.batteryStatus = try await powerBackend.batteryStatus()
            state.powerError = nil
        } catch {
            state.powerError = String(describing: error)
        }
    }

    public func prepareForTermination() async {
        try? await powerBackend.releaseAllAssertions()
        if state.builtInPanelSuppression != .none {
            try? await displayBackend.setBuiltInPanelSuppressed(false)
            state.builtInPanelSuppression = .none
        }
    }

    private func applyBuiltInPanelPolicy() async throws {
        let decision = BuiltInPanelPolicy.decision(
            externalOnlyModeRequested: state.externalOnlyModeRequested,
            displays: state.displays,
            currentSuppression: state.builtInPanelSuppression
        )

        switch decision {
        case .suppress:
            try await displayBackend.setBuiltInPanelSuppressed(true)
            state.builtInPanelSuppression = .softwareBlackout
        case .restore:
            try await displayBackend.setBuiltInPanelSuppressed(false)
            state.builtInPanelSuppression = .none
        case .none:
            break
        }
    }

    private func updateDisplay(_ displayID: DisplayID, mutate: (inout DisplayItem) -> Void) {
        guard let index = state.displays.firstIndex(where: { $0.id == displayID }) else { return }
        mutate(&state.displays[index])
    }
}
