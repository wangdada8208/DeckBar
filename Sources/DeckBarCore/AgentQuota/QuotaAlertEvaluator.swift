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
              let remainingPercent = snapshot.remainingPercent, remainingPercent.isFinite else {
            return nil
        }

        let percent = clampPercent(remainingPercent)
        let level: QuotaAlertLevel
        if percent <= criticalThresholdPercent {
            level = .critical
        } else if percent <= warningThresholdPercent {
            level = .warning
        } else {
            // Healthy again: re-arm so the next exhaustion in a later cycle can alert
            // (also clears the otherwise-immortal nil-reset key).
            deliveredKeys = deliveredKeys.filter { !$0.hasPrefix("\(snapshot.id)|") }
            return nil
        }

        let key = "\(snapshot.id)|\(level.rawValue)|\(Self.cycleIdentity(resetsAt: snapshot.resetsAt, now: now))"
        guard !deliveredKeys.contains(key) else { return nil }
        deliveredKeys.insert(key)
        // Bound growth: older cycles' keys become unreachable once prune runs.
        pruneExpiredKeys(now: now, currentResetsAt: snapshot.resetsAt)

        let title = level == .critical ? CoreL10n.quotaAlertCriticalTitle(snapshot.displayName) : CoreL10n.quotaAlertLowTitle(snapshot.displayName)
        var bodyParts = [CoreL10n.quotaAlertRemainingBody(QuotaFormatting.percentString(percent))]
        if let resetsAt = snapshot.resetsAt { bodyParts.append(QuotaFormatting.resetCountdown(from: now, to: resetsAt)) }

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

    /// Relative reset times (e.g. Codex `reset_after_seconds`) drift by the poll interval
    /// every fetch, so the raw timestamp changes every cycle. Bucket by 6 hours to absorb
    /// that drift, and fall back to a day bucket when no reset is known.
    static func cycleIdentity(resetsAt: Date?, now: Date) -> String {
        if let resetsAt { return "reset-\(Int(resetsAt.timeIntervalSince1970 / 21_600))" }
        return "resetday-\(Int(now.timeIntervalSince1970 / 86_400))"
    }

    private mutating func pruneExpiredKeys(now: Date, currentResetsAt: Date?) {
        let nowBucket = Int(now.timeIntervalSince1970 / 21_600)
        let currentBucket = currentResetsAt.map { Int($0.timeIntervalSince1970 / 21_600) }
        let dayBucket = Int(now.timeIntervalSince1970 / 86_400)
        deliveredKeys = deliveredKeys.filter { key in
            guard let bucket = Int(key.split(separator: "-").last ?? "") else { return true }
            if key.contains("resetday-") {
                return bucket >= dayBucket - 1
            }
            if let currentBucket {
                // Keep the current and previous bucket so warning->critical in one cycle still dedupes.
                return bucket >= currentBucket - 1
            }
            return bucket >= nowBucket - 1
        }
    }

    public mutating func resetHistory() {
        deliveredKeys.removeAll()
    }
}
