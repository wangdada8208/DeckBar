import Foundation

public struct UsbCPortStatus: Identifiable, Equatable, Sendable, Codable {
    public let id: String
    public let connectedDeviceName: String?
    public let linkProtocol: String
    public let negotiatedSpeedMbps: Int?
    public let pdVoltageVolts: Double?
    public let pdCurrentAmps: Double?
    public let pdPowerWatts: Double?
    public let dpAltModeActive: Bool
    public let dpDisplayName: String?
    public let dpLinkRateText: String?
    public let dpLaneCount: Int?
    public let dpResolutionText: String?
    public let bottleneckWarning: String?
    /// 结构化严重度，UI 不再嗅探 bottleneckWarning 文案。旧存档缺此字段时默认 .none。
    public let bottleneckSeverity: UsbCBottleneckSeverity
    public let portKind: UsbCPortKind
    public let isPowerDeliveryActive: Bool
    public let realTimePowerWatts: Double?

    public init(
        id: String,
        connectedDeviceName: String?,
        linkProtocol: String,
        negotiatedSpeedMbps: Int?,
        pdVoltageVolts: Double?,
        pdCurrentAmps: Double?,
        pdPowerWatts: Double?,
        dpAltModeActive: Bool,
        bottleneckWarning: String?,
        bottleneckSeverity: UsbCBottleneckSeverity = .none,
        portKind: UsbCPortKind = .usbC,
        isPowerDeliveryActive: Bool = false,
        realTimePowerWatts: Double? = nil,
        dpDisplayName: String? = nil,
        dpLinkRateText: String? = nil,
        dpLaneCount: Int? = nil,
        dpResolutionText: String? = nil
    ) {
        self.id = id
        self.connectedDeviceName = connectedDeviceName
        self.linkProtocol = linkProtocol
        self.negotiatedSpeedMbps = negotiatedSpeedMbps
        self.pdVoltageVolts = pdVoltageVolts
        self.pdCurrentAmps = pdCurrentAmps
        self.pdPowerWatts = pdPowerWatts
        self.dpAltModeActive = dpAltModeActive
        self.dpDisplayName = dpDisplayName
        self.dpLinkRateText = dpLinkRateText
        self.dpLaneCount = dpLaneCount
        self.dpResolutionText = dpResolutionText
        self.bottleneckWarning = bottleneckWarning
        self.bottleneckSeverity = bottleneckSeverity
        self.portKind = portKind
        self.isPowerDeliveryActive = isPowerDeliveryActive
        self.realTimePowerWatts = realTimePowerWatts
    }

    private enum CodingKeys: String, CodingKey {
        case id, connectedDeviceName, linkProtocol, negotiatedSpeedMbps
        case pdVoltageVolts, pdCurrentAmps, pdPowerWatts, dpAltModeActive
        case dpDisplayName, dpLinkRateText, dpLaneCount, dpResolutionText
        case bottleneckWarning, bottleneckSeverity
        case portKind, isPowerDeliveryActive, realTimePowerWatts
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.connectedDeviceName = try container.decodeIfPresent(String.self, forKey: .connectedDeviceName)
        self.linkProtocol = try container.decode(String.self, forKey: .linkProtocol)
        self.negotiatedSpeedMbps = try container.decodeIfPresent(Int.self, forKey: .negotiatedSpeedMbps)
        self.pdVoltageVolts = try container.decodeIfPresent(Double.self, forKey: .pdVoltageVolts)
        self.pdCurrentAmps = try container.decodeIfPresent(Double.self, forKey: .pdCurrentAmps)
        self.pdPowerWatts = try container.decodeIfPresent(Double.self, forKey: .pdPowerWatts)
        self.dpAltModeActive = try container.decode(Bool.self, forKey: .dpAltModeActive)
        self.dpDisplayName = try container.decodeIfPresent(String.self, forKey: .dpDisplayName)
        self.dpLinkRateText = try container.decodeIfPresent(String.self, forKey: .dpLinkRateText)
        self.dpLaneCount = try container.decodeIfPresent(Int.self, forKey: .dpLaneCount)
        self.dpResolutionText = try container.decodeIfPresent(String.self, forKey: .dpResolutionText)
        self.bottleneckWarning = try container.decodeIfPresent(String.self, forKey: .bottleneckWarning)
        self.bottleneckSeverity = try container.decodeIfPresent(UsbCBottleneckSeverity.self, forKey: .bottleneckSeverity) ?? .none
        self.portKind = try container.decodeIfPresent(UsbCPortKind.self, forKey: .portKind) ?? .usbC
        self.isPowerDeliveryActive = try container.decodeIfPresent(Bool.self, forKey: .isPowerDeliveryActive) ?? false
        self.realTimePowerWatts = try container.decodeIfPresent(Double.self, forKey: .realTimePowerWatts)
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
    public private(set) var windows: [AgentQuotaWindow] = []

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
}

extension AgentQuotaSnapshot {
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
