import Foundation

public enum MenuBarMetric: String, CaseIterable, Hashable, Sendable, Codable {
    case cpu
    case network
    case memory
    case temperature
    case quota
}

public struct MenuBarSummaryInput: Equatable, Sendable {
    public var cpuFraction: Double?
    public var networkDownBytesPerSecond: UInt64?
    public var memoryFraction: Double?
    public var temperatureCelsius: Double?
    public var quotaRemainingPercent: Double?

    public init(
        cpuFraction: Double? = nil,
        networkDownBytesPerSecond: UInt64? = nil,
        memoryFraction: Double? = nil,
        temperatureCelsius: Double? = nil,
        quotaRemainingPercent: Double? = nil
    ) {
        self.cpuFraction = cpuFraction
        self.networkDownBytesPerSecond = networkDownBytesPerSecond
        self.memoryFraction = memoryFraction
        self.temperatureCelsius = temperatureCelsius
        self.quotaRemainingPercent = quotaRemainingPercent
    }
}

public enum MenuBarSummaryFormatter {
    public static func text(input: MenuBarSummaryInput, enabledMetrics: Set<MenuBarMetric>) -> String {
        orderedMetrics(enabledMetrics).compactMap { metric in
            segment(for: metric, input: input)
        }.joined(separator: " ")
    }

    public static func referenceText(enabledMetrics: Set<MenuBarMetric>) -> String {
        orderedMetrics(enabledMetrics).map(referenceSegment(for:)).joined(separator: " ")
    }

    public static func fixedCharacterWidth(enabledMetrics: Set<MenuBarMetric>) -> Int {
        let widths = orderedMetrics(enabledMetrics).map { referenceSegment(for: $0).count }
        return widths.reduce(0, +) + max(0, widths.count - 1)
    }

    public static func fixedPointWidth(
        enabledMetrics: Set<MenuBarMetric>,
        characterWidth: Double = 7.2,
        accessoryWidth: Double = 34
    ) -> Double {
        let characterCount = fixedCharacterWidth(enabledMetrics: enabledMetrics)
        guard characterCount > 0 else { return accessoryWidth.rounded(.up) }
        return (accessoryWidth + Double(characterCount) * characterWidth).rounded(.up)
    }

    public static func fixedWidthNetworkRate(_ bytesPerSecond: UInt64) -> String {
        let units = ["B", "K", "M", "G", "T"]
        var value = Double(bytesPerSecond)
        var unitIndex = 0
        while value >= 1000, unitIndex < units.count - 1 {
            value /= 1000
            unitIndex += 1
        }

        let body: String
        if unitIndex == 0 {
            body = "\(bytesPerSecond)B"
        } else {
            let oneDecimal = (value * 10).rounded() / 10
            if oneDecimal < 10 {
                body = String(format: "%.1f%@", oneDecimal, units[unitIndex])
            } else {
                let integerValue = Int(value.rounded())
                if integerValue < 1000 {
                    body = "\(integerValue)\(units[unitIndex])"
                } else if unitIndex < units.count - 1 {
                    body = "1.0\(units[unitIndex + 1])"
                } else {
                    body = "999\(units[unitIndex])"
                }
            }
        }

        let boundedBody = body.count > 4 ? "999\(units[unitIndex])" : body
        if boundedBody.count >= 4 {
            return boundedBody
        }
        return String(repeating: " ", count: 4 - boundedBody.count) + boundedBody
    }

    private static func segment(for metric: MenuBarMetric, input: MenuBarSummaryInput) -> String? {
        switch metric {
        case .cpu:
            guard let fraction = input.cpuFraction else { return nil }
            return percentSegment(prefix: "CPU", percent: fractionToPercent(fraction))
        case .network:
            guard let bytes = input.networkDownBytesPerSecond else { return nil }
            return "↓\(fixedWidthNetworkRate(bytes))"
        case .memory:
            guard let fraction = input.memoryFraction else { return nil }
            return percentSegment(prefix: "MEM", percent: fractionToPercent(fraction))
        case .temperature:
            guard let temperature = input.temperatureCelsius, temperature.isFinite else { return nil }
            let bounded = min(999, max(-99, temperature))
            return "TMP\(String(format: "%3d", Int(bounded.rounded())))°C"
        case .quota:
            guard let percent = input.quotaRemainingPercent else { return nil }
            return percentSegment(prefix: "🤖", percent: percent)
        }
    }

    private static func referenceSegment(for metric: MenuBarMetric) -> String {
        switch metric {
        case .cpu: "CPU100%"
        case .network: "↓999B"
        case .memory: "MEM100%"
        case .temperature: "TMP100°C"
        case .quota: "🤖100%"
        }
    }

    private static func percentSegment(prefix: String, percent: Double) -> String {
        let bounded = min(100, max(0, percent.isFinite ? percent : 0))
        return "\(prefix)\(String(format: "%3d", Int(bounded.rounded())))%"
    }

    private static func fractionToPercent(_ fraction: Double) -> Double {
        guard fraction.isFinite else { return 0 }
        return min(1, max(0, fraction)) * 100
    }

    private static func orderedMetrics(_ metrics: Set<MenuBarMetric>) -> [MenuBarMetric] {
        MenuBarMetric.allCases.filter(metrics.contains)
    }
}
