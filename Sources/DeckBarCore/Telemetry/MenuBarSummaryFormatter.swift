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
    public static let separator = " "
    private static let compactNetworkUnits = ["B", "K", "M", "G", "T"]

    public static func text(input: MenuBarSummaryInput, enabledMetrics: Set<MenuBarMetric>) -> String {
        var output = ""
        for metric in MenuBarMetric.allCases where enabledMetrics.contains(metric) {
            guard let value = segment(for: metric, input: input) else { continue }
            if !output.isEmpty { output += separator }
            output += value
        }
        return output
    }

    public static func compactNetworkRate(_ bytesPerSecond: UInt64) -> String {
        NetworkRate(bytesPerSecond).description
    }

    public struct NetworkRate: Equatable, Sendable, CustomStringConvertible {
        private let unit: Int
        private let whole: Int
        private let decimal: Int?

        fileprivate init(unit: Int, whole: Int, decimal: Int? = nil) {
            self.unit = unit
            self.whole = whole
            self.decimal = decimal
        }

        public var isZero: Bool { whole == 0 }

        public var description: String {
            let suffix = MenuBarSummaryFormatter.compactNetworkUnits[unit]
            if let decimal { return "\(whole).\(decimal)\(suffix)" }
            return "\(whole)\(suffix)"
        }

        public init(_ bytesPerSecond: UInt64) {
            let unitCount = MenuBarSummaryFormatter.compactNetworkUnits.count
            var value = Double(bytesPerSecond)
            var unitIndex = 0
            while value >= 1000, unitIndex < unitCount - 1 {
                value /= 1000
                unitIndex += 1
            }

            if unitIndex == 0 {
                self.init(unit: 0, whole: Int(bytesPerSecond))
                return
            }

            if value < 10 {
                let tenths = Int((value * 10).rounded())
                if tenths < 100 {
                    self.init(unit: unitIndex, whole: tenths / 10, decimal: tenths % 10)
                    return
                }
            }

            let integerValue = Int(value.rounded())
            if integerValue < 1000 {
                self.init(unit: unitIndex, whole: integerValue)
            } else if unitIndex < unitCount - 1 {
                self.init(unit: unitIndex + 1, whole: 1, decimal: 0)
            } else {
                self.init(unit: unitIndex, whole: 999)
            }
        }
    }

    private static func segment(for metric: MenuBarMetric, input: MenuBarSummaryInput) -> String? {
        switch metric {
        case .cpu:
            guard let fraction = input.cpuFraction else { return nil }
            return percentSegment(prefix: "CPU", percent: fractionToPercent(fraction))
        case .network:
            guard let bytes = input.networkDownBytesPerSecond else { return nil }
            return "↓\(compactNetworkRate(bytes))"
        case .memory:
            guard let fraction = input.memoryFraction else { return nil }
            return percentSegment(prefix: "MEM", percent: fractionToPercent(fraction))
        case .temperature:
            guard let temperature = input.temperatureCelsius, temperature.isFinite else { return nil }
            let bounded = min(999, max(0, temperature))
            return "\(Int(bounded.rounded()))°"
        case .quota:
            guard let percent = input.quotaRemainingPercent else { return nil }
            return percentSegment(prefix: "AI", percent: percent)
        }
    }

    private static func percentSegment(prefix: String, percent: Double) -> String {
        let bounded = min(100, max(0, percent.isFinite ? percent : 0))
        return "\(prefix) \(Int(bounded.rounded()))%"
    }

    private static func fractionToPercent(_ fraction: Double) -> Double {
        guard fraction.isFinite else { return 0 }
        return min(1, max(0, fraction)) * 100
    }

}

public struct MenuBarVisualSnapshot: Equatable, Sendable {
    public let metrics: Set<MenuBarMetric>
    public let showsIcon: Bool
    public let cpu: Int?
    public let upload: MenuBarSummaryFormatter.NetworkRate?
    public let download: MenuBarSummaryFormatter.NetworkRate?
    public let memory: Int?
    public let temperature: Int?
    public let quota: Int?

    public init(metrics: Set<MenuBarMetric>, telemetry: SystemSnapshot?, quotaRemaining: Double?, showsIcon: Bool = false) {
        self.metrics = metrics
        self.showsIcon = metrics.isEmpty || showsIcon
        cpu = metrics.contains(.cpu) ? Self.rounded(telemetry.map { $0.cpuTotal * 100 }) : nil
        upload = metrics.contains(.network) ? telemetry.map { .init($0.netUpBytesPerSec) } : nil
        download = metrics.contains(.network) ? telemetry.map { .init($0.netDownBytesPerSec) } : nil
        memory = metrics.contains(.memory) ? Self.rounded(telemetry.flatMap { sample in
            guard sample.memoryTotalBytes > 0 else { return nil }
            return Double(sample.memoryUsedBytes) / Double(sample.memoryTotalBytes) * 100
        }) : nil
        temperature = metrics.contains(.temperature) ? Self.rounded(telemetry?.cpuTempCelsius, maximum: 999) : nil
        quota = metrics.contains(.quota) ? Self.rounded(quotaRemaining) : nil
    }

    private static func rounded(_ value: Double?, maximum: Double = 100) -> Int? {
        guard let value, value.isFinite else { return nil }
        return Int(min(maximum, max(0, value)).rounded())
    }
}
