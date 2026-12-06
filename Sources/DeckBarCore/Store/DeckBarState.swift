public struct DeckBarState: Equatable, Sendable {
    public var displays: [DisplayItem] = []
    public var displayError: String? = nil
    public var externalOnlyModeRequested = false
    public var builtInPanelSuppression: BuiltInPanelSuppression = .none
    public var telemetry: SystemSnapshot? = nil
    public var telemetryError: String? = nil
    public var telemetryProfile: TelemetryRateProfile = .menuBarVisible
    public var powerKeep = PowerKeepState()
    public var batteryStatus: BatteryStatus? = nil
    public var powerError: String? = nil
    public var usbCInspectorAvailability: FeatureAvailability = .available
    public var agentQuotaHubAvailability: FeatureAvailability = .available
    public var usbCPorts: [UsbCPortStatus] = []
    public var usbCError: String? = nil
    public var clamshellRequested = false
    public var clamshellArmed = false
    public var clamshellHelperStatus: ClamshellHelperStatus? = nil
    public var clamshellSafetyExplanation: String? = nil
    public var clamshellError: String? = nil
    public var agentQuotaSnapshots: [AgentQuotaSnapshot] = []
    public var agentQuotaMenuSummary: AgentQuotaMenuSummary? = nil
    public var quotaAlerts: [QuotaAlert] = []
    public var agentQuotaError: String? = nil
    public var externalVolumes: [ExternalVolumeInfo] = []
    public var bluetoothPeripherals: [BluetoothPeripheralBattery] = []

    public init() {}

    public init(displays: [DisplayItem]) {
        self.displays = displays
    }
}
