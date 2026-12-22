import Foundation

public struct AgentQuotaWindow: Identifiable, Equatable, Sendable, Codable {
    public let id: String
    public let detail: String?
    public let label: String
    public let remainingPercent: Double
    public let resetsAt: Date?

    public init(id: String? = nil, label: String, remainingPercent: Double, resetsAt: Date?, detail: String? = nil) {
        self.id = id ?? label
        self.detail = detail
        self.label = label
        self.remainingPercent = clampPercent(remainingPercent)
        self.resetsAt = resetsAt
    }

    static func redacting(_ windows: [Self], secrets: [String]) -> [Self] {
        func redact(_ text: String) -> String { QuotaSecretRedactor.redact(text, secrets: secrets) }
        return windows.map {
            Self(id: redact($0.id), label: redact($0.label), remainingPercent: $0.remainingPercent,
                 resetsAt: $0.resetsAt, detail: $0.detail.map(redact))
        }
    }

    public var usedPercent: Double {
        clampPercent(100 - remainingPercent)
    }

    public static func mostConstrained(_ windows: [AgentQuotaWindow]) -> AgentQuotaWindow? {
        windows.min { lhs, rhs in
            if lhs.remainingPercent != rhs.remainingPercent {
                return lhs.remainingPercent < rhs.remainingPercent
            }
            switch (lhs.resetsAt, rhs.resetsAt) {
            case let (left?, right?):
                return left < right
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return lhs.label < rhs.label
            }
        }
    }
}

public enum QuotaStatusPolicy {
    public static let warningRemainingPercent: Double = 20
    public static let criticalRemainingPercent: Double = 5

    public static func status(forRemainingPercent remainingPercent: Double) -> QuotaStatus {
        let percent = clampPercent(remainingPercent)
        if percent <= 0 { return .exhausted }
        if percent <= warningRemainingPercent { return .warning }
        return .ok
    }

    public static func sortRank(for status: QuotaStatus) -> Int {
        switch status {
        case .exhausted: return 0
        case .warning: return 1
        case .ok: return 2
        case .signedOut: return 3
        case .unavailable: return 4
        }
    }
}

public enum QuotaFormatting {
    public static func percentString(_ value: Double) -> String {
        let clamped = clampPercent(value.isFinite ? value : 0)
        let rounded = (clamped * 10).rounded() / 10
        if rounded.truncatingRemainder(dividingBy: 1) == 0 {
            return "\(Int(rounded))%"
        }
        return String(format: "%.1f%%", rounded)
    }

    public static func resetCountdown(from now: Date, to resetDate: Date) -> String {
        let interval = resetDate.timeIntervalSince(now)
        guard interval > 0 else { return CoreL10n.quotaResetSoon }
        let totalMinutes = Int((interval / 60).rounded(.up))
        let (days, remainder) = totalMinutes.quotientAndRemainder(dividingBy: 24 * 60)
        let (hours, minutes) = remainder.quotientAndRemainder(dividingBy: 60)
        if days > 0 { return hours > 0 ? CoreL10n.quotaResetDaysHours(days, hours) : CoreL10n.quotaResetDays(days) }
        if hours > 0 { return minutes > 0 ? CoreL10n.quotaResetHoursMinutes(hours, minutes) : CoreL10n.quotaResetHours(hours) }
        return CoreL10n.quotaResetMinutes(max(1, minutes))
    }

    public static func summary(
        for window: AgentQuotaWindow,
        now: Date,
        prefix: String? = nil,
        note: String? = nil
    ) -> String {
        var parts = [prefix, CoreL10n.quotaSummaryTightest(window.label), CoreL10n.quotaSummaryUsed(percentString(window.usedPercent))] as [String?]
        if let resetsAt = window.resetsAt { parts.append(resetCountdown(from: now, to: resetsAt)) }
        parts.append(note)
        return parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
