public enum TelemetryFormatting {
    public static func byteCount(_ bytes: UInt64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(bytes)
        var unitIndex = 0
        while value >= 1000, unitIndex < units.count - 1 {
            value /= 1000
            unitIndex += 1
        }

        if unitIndex == 0 {
            return "\(bytes) B"
        }
        if value >= 100 {
            return String(format: "%.0f %@", value, units[unitIndex])
        }
        return String(format: "%.1f %@", value, units[unitIndex])
    }

    public static func bytesPerSecond(_ bytes: UInt64) -> String {
        "\(byteCount(bytes))/s"
    }

    public static func diskFree(_ bytes: UInt64) -> String {
        "\(byteCount(bytes)) free"
    }

    public static func temperature(_ celsius: Double?) -> String {
        guard let celsius, celsius.isFinite else { return "--" }
        return String(format: "%.0f°C", celsius)
    }

    public static func power(_ watts: Double?) -> String {
        guard let watts, watts.isFinite else { return "--" }
        return String(format: "%.1f W", watts)
    }

    public static func percent(_ fraction: Double) -> String {
        guard fraction.isFinite else { return "--" }
        return "\(Int((min(1, max(0, fraction)) * 100).rounded()))%"
    }
}
