public struct DeckBarState: Equatable, Sendable {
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
    public var usbCPorts: [UsbCPortStatus]
    public var usbCError: String?
    public var clamshellRequested: Bool
    public var clamshellArmed: Bool
    public var clamshellHelperStatus: ClamshellHelperStatus?
    public var clamshellSafetyExplanation: String?
    public var clamshellError: String?
    public var agentQuotaSnapshots: [AgentQuotaSnapshot]
    public var agentQuotaMenuSummary: AgentQuotaMenuSummary?
    public var quotaAlerts: [QuotaAlert]
    public var agentQuotaError: String?
    public var externalVolumes: [ExternalVolumeInfo]
    public var bluetoothPeripherals: [BluetoothPeripheralBattery]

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
        usbCInspectorAvailability: FeatureAvailability = .available,
        agentQuotaHubAvailability: FeatureAvailability = .available,
        usbCPorts: [UsbCPortStatus] = [],
        usbCError: String? = nil,
        clamshellRequested: Bool = false,
        clamshellArmed: Bool = false,
        clamshellHelperStatus: ClamshellHelperStatus? = nil,
        clamshellSafetyExplanation: String? = nil,
        clamshellError: String? = nil,
        agentQuotaSnapshots: [AgentQuotaSnapshot] = [],
        agentQuotaMenuSummary: AgentQuotaMenuSummary? = nil,
        quotaAlerts: [QuotaAlert] = [],
        agentQuotaError: String? = nil,
        externalVolumes: [ExternalVolumeInfo] = [],
        bluetoothPeripherals: [BluetoothPeripheralBattery] = []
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
        self.usbCPorts = usbCPorts
        self.usbCError = usbCError
        self.clamshellRequested = clamshellRequested
        self.clamshellArmed = clamshellArmed
        self.clamshellHelperStatus = clamshellHelperStatus
        self.clamshellSafetyExplanation = clamshellSafetyExplanation
        self.clamshellError = clamshellError
        self.agentQuotaSnapshots = agentQuotaSnapshots
        self.agentQuotaMenuSummary = agentQuotaMenuSummary
        self.quotaAlerts = quotaAlerts
        self.agentQuotaError = agentQuotaError
        self.externalVolumes = externalVolumes
        self.bluetoothPeripherals = bluetoothPeripherals
    }
}
