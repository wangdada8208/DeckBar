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
    public let windows: [AgentQuotaWindow]

    public init(
        id: String,
        displayName: String,
        status: QuotaStatus,
        remainingPercent: Double?,
        usageSummary: String,
        resetsAt: Date?,
        updatedAt: Date,
        windows: [AgentQuotaWindow] = []
    ) {
        self.id = id
        self.displayName = displayName
        self.status = status
        self.remainingPercent = remainingPercent
        self.usageSummary = usageSummary
        self.resetsAt = resetsAt
        self.updatedAt = updatedAt
        self.windows = windows
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try container.decode(String.self, forKey: .id),
            displayName: try container.decode(String.self, forKey: .displayName),
            status: try container.decode(QuotaStatus.self, forKey: .status),
            remainingPercent: try container.decodeIfPresent(Double.self, forKey: .remainingPercent),
            usageSummary: try container.decode(String.self, forKey: .usageSummary),
            resetsAt: try container.decodeIfPresent(Date.self, forKey: .resetsAt),
            updatedAt: try container.decode(Date.self, forKey: .updatedAt),
            windows: try container.decodeIfPresent([AgentQuotaWindow].self, forKey: .windows) ?? []
        )
    }

}

public protocol AgentQuotaProvider: Sendable {
    var providerID: String { get }
    var displayName: String { get }
    func isInstalledLocally() -> Bool
    func fetchQuota() async -> AgentQuotaSnapshot
}

extension AgentQuotaProvider {
    func snapshot(
        status: QuotaStatus,
        remainingPercent: Double? = nil,
        summary: String,
        resetsAt: Date? = nil,
        updatedAt: Date,
        windows: [AgentQuotaWindow] = []
    ) -> AgentQuotaSnapshot {
        AgentQuotaSnapshot(
            id: providerID,
            displayName: displayName,
            status: status,
            remainingPercent: remainingPercent,
            usageSummary: summary,
            resetsAt: resetsAt,
            updatedAt: updatedAt,
            windows: windows
        )
    }
}
