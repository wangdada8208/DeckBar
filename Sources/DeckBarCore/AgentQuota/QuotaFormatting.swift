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
        windows.map { window in
            Self(id: QuotaSecretRedactor.redact(window.id, secrets: secrets),
                 label: QuotaSecretRedactor.redact(window.label, secrets: secrets),
                 remainingPercent: window.remainingPercent,
                 resetsAt: window.resetsAt,
                 detail: window.detail.map { QuotaSecretRedactor.redact($0, secrets: secrets) })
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

public typealias QuotaWindow = AgentQuotaWindow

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
        let clamped = clampPercent(value)
        let rounded = (clamped * 10).rounded() / 10
        if rounded.truncatingRemainder(dividingBy: 1) == 0 {
            return "\(Int(rounded))%"
        }
        return String(format: "%.1f%%", rounded)
    }

    public static func resetCountdown(from now: Date, to resetDate: Date) -> String {
        let interval = resetDate.timeIntervalSince(now)
        if interval <= 0 { return "即将重置" }

        let totalMinutes = Int((interval / 60).rounded(.up))
        let days = totalMinutes / (24 * 60)
        let hours = (totalMinutes % (24 * 60)) / 60
        let minutes = totalMinutes % 60

        if days > 0 {
            return hours > 0 ? "\(days) 天 \(hours) 小时后重置" : "\(days) 天后重置"
        }
        if hours > 0 {
            return minutes > 0 ? "\(hours) 小时 \(minutes) 分钟后重置" : "\(hours) 小时后重置"
        }
        return "\(max(1, minutes)) 分钟后重置"
    }

    public static func summary(
        for window: AgentQuotaWindow,
        now: Date,
        prefix: String? = nil,
        note: String? = nil
    ) -> String {
        var parts: [String] = []
        if let prefix, !prefix.isEmpty {
            parts.append(prefix)
        }
        parts.append("最紧张：\(window.label)")
        parts.append("已用 \(percentString(window.usedPercent))")
        if let resetsAt = window.resetsAt {
            parts.append(resetCountdown(from: now, to: resetsAt))
        }
        if let note, !note.isEmpty {
            parts.append(note)
        }
        return parts.joined(separator: " · ")
    }
}
