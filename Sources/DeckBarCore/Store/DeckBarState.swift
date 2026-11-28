public struct DeckBarState: Equatable, Sendable, Codable {
    public var displays: [DisplayItem]
    public var displayError: String?
    public var externalOnlyModeRequested: Bool
    public var builtInPanelSuppression: BuiltInPanelSuppression
    public var telemetry: SystemSnapshot?
    public var telemetryError: String?
    public var telemetryProfile: TelemetryRateProfile
    public var powerKeep: PowerKeepState
    public var batteryStatus: BatteryStatus?
    public var powerError: String?
    public var usbCInspectorAvailability: FeatureAvailability
    public var agentQuotaHubAvailability: FeatureAvailability

    public init(
        displays: [DisplayItem] = [],
        displayError: String? = nil,
        externalOnlyModeRequested: Bool = false,
        builtInPanelSuppression: BuiltInPanelSuppression = .none,
        telemetry: SystemSnapshot? = nil,
        telemetryError: String? = nil,
        telemetryProfile: TelemetryRateProfile = .menuBarVisible,
        powerKeep: PowerKeepState = PowerKeepState(),
        batteryStatus: BatteryStatus? = nil,
        powerError: String? = nil,
        usbCInspectorAvailability: FeatureAvailability = .planned(version: "V2", reason: "Type-C interface inspection is not enabled in V1"),
        agentQuotaHubAvailability: FeatureAvailability = .planned(version: "V3", reason: "Agent quota providers are not enabled in V1")
    ) {
        self.displays = displays
        self.displayError = displayError
        self.externalOnlyModeRequested = externalOnlyModeRequested
        self.builtInPanelSuppression = builtInPanelSuppression
        self.telemetry = telemetry
        self.telemetryError = telemetryError
        self.telemetryProfile = telemetryProfile
        self.powerKeep = powerKeep
        self.batteryStatus = batteryStatus
        self.powerError = powerError
        self.usbCInspectorAvailability = usbCInspectorAvailability
        self.agentQuotaHubAvailability = agentQuotaHubAvailability
    }
}
