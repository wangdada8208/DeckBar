import Foundation

public enum QuotaAlertLevel: String, Equatable, Sendable, Codable {
    case warning
    case critical
}

public struct QuotaAlert: Identifiable, Equatable, Sendable {
    public let id: String
    public let providerID: String
    public let displayName: String
    public let level: QuotaAlertLevel
    public let remainingPercent: Double
    public let resetsAt: Date?
    public let title: String
    public let body: String

    public init(
        id: String,
        providerID: String,
        displayName: String,
        level: QuotaAlertLevel,
        remainingPercent: Double,
        resetsAt: Date?,
        title: String,
        body: String
    ) {
        self.id = id
        self.providerID = providerID
        self.displayName = displayName
        self.level = level
        self.remainingPercent = remainingPercent
        self.resetsAt = resetsAt
        self.title = title
        self.body = body
    }
}

public struct QuotaAlertEvaluator: Equatable, Sendable {
    public let warningThresholdPercent: Double
    public let criticalThresholdPercent: Double

    private var deliveredKeys: Set<String>

    public init(
        warningThresholdPercent: Double = QuotaStatusPolicy.warningRemainingPercent,
        criticalThresholdPercent: Double = QuotaStatusPolicy.criticalRemainingPercent
    ) {
        self.warningThresholdPercent = clampPercent(warningThresholdPercent)
        self.criticalThresholdPercent = clampPercent(criticalThresholdPercent)
        self.deliveredKeys = []
    }

    public mutating func evaluate(_ snapshot: AgentQuotaSnapshot, now: Date = Date()) -> QuotaAlert? {
        guard snapshot.status == .ok || snapshot.status == .warning || snapshot.status == .exhausted,
              let remainingPercent = snapshot.remainingPercent else {
            return nil
        }

        let percent = clampPercent(remainingPercent)
        let level: QuotaAlertLevel
        if percent <= criticalThresholdPercent {
            level = .critical
        } else if percent <= warningThresholdPercent {
            level = .warning
        } else {
            return nil
        }

        let cycleIdentity: String
        if let resetsAt = snapshot.resetsAt {
            cycleIdentity = "reset-\(Int(resetsAt.timeIntervalSince1970))"
        } else {
            cycleIdentity = "reset-unknown"
        }
        let key = "\(snapshot.id)|\(level.rawValue)|\(cycleIdentity)"
        guard !deliveredKeys.contains(key) else { return nil }
        deliveredKeys.insert(key)

        let title: String
        switch level {
        case .critical:
            title = "\(snapshot.displayName) 额度即将耗尽"
        case .warning:
            title = "\(snapshot.displayName) 额度偏低"
        }

        var bodyParts = ["剩余 \(QuotaFormatting.percentString(percent))"]
        if let resetsAt = snapshot.resetsAt {
            bodyParts.append(QuotaFormatting.resetCountdown(from: now, to: resetsAt))
        }

        return QuotaAlert(
            id: key,
            providerID: snapshot.id,
            displayName: snapshot.displayName,
            level: level,
            remainingPercent: percent,
            resetsAt: snapshot.resetsAt,
            title: title,
            body: bodyParts.joined(separator: " · ")
        )
    }

    public mutating func resetHistory() {
        deliveredKeys.removeAll()
    }

    public func hasDeliveredAlert(withID id: String) -> Bool {
        deliveredKeys.contains(id)
    }
}
