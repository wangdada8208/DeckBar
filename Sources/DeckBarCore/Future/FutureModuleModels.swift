import Foundation

public enum FeatureAvailability: Equatable, Sendable, Codable {
    case available
    case planned(version: String, reason: String)
}

public struct UsbCPortStatus: Identifiable, Equatable, Sendable, Codable {
    public let id: String
    public let connectedDeviceName: String?
    public let linkProtocol: String
    public let negotiatedSpeedMbps: Int?
    public let pdVoltageVolts: Double?
    public let pdCurrentAmps: Double?
    public let pdPowerWatts: Double?
    public let dpAltModeActive: Bool
    public let bottleneckWarning: String?

    public init(
        id: String,
        connectedDeviceName: String?,
        linkProtocol: String,
        negotiatedSpeedMbps: Int?,
        pdVoltageVolts: Double?,
        pdCurrentAmps: Double?,
        pdPowerWatts: Double?,
        dpAltModeActive: Bool,
        bottleneckWarning: String?
    ) {
        self.id = id
        self.connectedDeviceName = connectedDeviceName
        self.linkProtocol = linkProtocol
        self.negotiatedSpeedMbps = negotiatedSpeedMbps
        self.pdVoltageVolts = pdVoltageVolts
        self.pdCurrentAmps = pdCurrentAmps
        self.pdPowerWatts = pdPowerWatts
        self.dpAltModeActive = dpAltModeActive
        self.bottleneckWarning = bottleneckWarning
    }
}

public enum QuotaStatus: String, Equatable, Sendable, Codable {
    case ok
    case warning
    case exhausted
    case signedOut
    case unavailable
}

public struct AgentQuotaSnapshot: Identifiable, Equatable, Sendable, Codable {
    public let id: String
    public let displayName: String
    public let status: QuotaStatus
    public let remainingPercent: Double?
    public let usageSummary: String
    public let resetsAt: Date?
    public let updatedAt: Date

    public init(
        id: String,
        displayName: String,
        status: QuotaStatus,
        remainingPercent: Double?,
        usageSummary: String,
        resetsAt: Date?,
        updatedAt: Date
    ) {
        self.id = id
        self.displayName = displayName
        self.status = status
        self.remainingPercent = remainingPercent
        self.usageSummary = usageSummary
        self.resetsAt = resetsAt
        self.updatedAt = updatedAt
    }
}

public protocol AgentQuotaProvider: Sendable {
    var providerID: String { get }
    var displayName: String { get }
    func isInstalledLocally() -> Bool
    func fetchQuota() async -> AgentQuotaSnapshot
}
