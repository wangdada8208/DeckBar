import Foundation

public struct PortControllerEvidence: Equatable, Sendable {
    public let zeroBasedIndex: Int
    public let maxPowerWatts: Double?
    public let isActiveCharging: Bool
    public let pdVendorID: Int?
}

public enum SmartBatteryTelemetryParser {
    /// AppleSmartBattery uses 0xFFFF (65535) as the "unknown / calculating" sentinel
    /// for `AvgTimeToFull`, `AvgTimeToEmpty`, and `TimeRemaining`.
    public static let unknownTimeSentinel = 65_535
    public static let maximumPlausibleTimeToFullMinutes = 1_440
    public static let maximumPlausibleTimeToEmptyMinutes = 2_880

    public static func parse(
        smartBattery: [String: Any]?,
        isOnACPower: Bool,
        percentage: BatteryPercentage?,
        isCharging: Bool
    ) -> BatteryStatus {
        guard let smartBattery else {
            return BatteryStatus(percentage: percentage, isCharging: isCharging, isOnACPower: isOnACPower)
        }

        let amperage = int64Value(smartBattery["InstantAmperage"]) ?? int64Value(smartBattery["Amperage"])
        let voltage = int64Value(smartBattery["Voltage"])
        let batteryPowerWatts = amperage.flatMap { current in
            voltage.flatMap { BatteryTelemetry.watts(signedMilliamps: current, millivoltsSigned: $0) }
        } ?? fallbackBatteryPowerWatts(from: smartBattery)

        let rawCapacity = clampedUnsigned(smartBattery["AppleRawMaxCapacity"])
        let designCapacity = clampedUnsigned(smartBattery["DesignCapacity"])
        let health = BatteryTelemetry.healthFraction(maximum: rawCapacity, design: designCapacity)
        let fullyCharged = boolValue(smartBattery["FullyCharged"]) ?? false

        let systemLoad = systemLoadWatts(from: smartBattery)
        let inputPower = inputPowerWatts(from: smartBattery)
        let adapter = isOnACPower ? (smartBattery["AdapterDetails"] as? [String: Any]) : nil
        let adapterWatts = positiveFinite(adapter?["Watts"], max: 500)
        let adapterVoltage = UsbCValueExtractor.normalizeVoltageVolts(doubleValue(adapter?["AdapterVoltage"]))
        let adapterCurrent = UsbCValueExtractor.normalizeCurrentAmps(doubleValue(adapter?["Current"]))

        let timeToFull = timeToFullMinutes(from: smartBattery, isCharging: isCharging, fullyCharged: fullyCharged)
        let timeToEmpty = timeToEmptyMinutes(from: smartBattery, isCharging: isCharging, isOnACPower: isOnACPower)

        return BatteryStatus(
            percentage: percentage,
            isCharging: isCharging,
            isOnACPower: isOnACPower,
            powerWatts: batteryPowerWatts,
            healthFraction: health,
            systemLoadWatts: systemLoad,
            inputPowerWatts: inputPower,
            adapterWatts: adapterWatts,
            adapterVoltageVolts: adapterVoltage,
            adapterCurrentAmps: adapterCurrent,
            timeToFullMinutes: timeToFull,
            timeToEmptyMinutes: timeToEmpty,
            isFullyCharged: fullyCharged
        )
    }

    /// Reads whole-system load in watts from unprivileged `AppleSmartBattery.PowerTelemetryData.SystemLoad`.
    public static func systemLoadWatts(from smartBattery: [String: Any]?) -> Double? {
        guard let telemetry = smartBattery?["PowerTelemetryData"] as? [String: Any],
              let milliwatts = positiveFinite(telemetry["SystemLoad"], max: 500_000) else {
            return nil
        }
        return milliwatts / 1_000
    }

    /// Reads total wall/DC-in power in watts from `PowerTelemetryData.SystemPowerIn`,
    /// falling back to `PowerDistribution.IPDInputPower`.
    public static func inputPowerWatts(from smartBattery: [String: Any]?) -> Double? {
        if let telemetry = smartBattery?["PowerTelemetryData"] as? [String: Any],
           let milliwatts = positiveFinite(telemetry["SystemPowerIn"], max: 500_000) {
            return milliwatts / 1_000
        }
        if let distribution = smartBattery?["PowerDistribution"] as? [String: Any],
           let milliwatts = positiveFinite(distribution["IPDInputPower"], max: 500_000) {
            return milliwatts / 1_000
        }
        return nil
    }

    public static func timeToFullMinutes(
        from smartBattery: [String: Any],
        isCharging: Bool,
        fullyCharged: Bool
    ) -> Int? {
        guard isCharging, !fullyCharged else { return nil }
        for key in ["AvgTimeToFull", "TimeRemaining"] {
            if let minutes = validMinutes(smartBattery[key], max: maximumPlausibleTimeToFullMinutes) {
                return minutes
            }
        }
        return nil
    }

    public static func timeToEmptyMinutes(
        from smartBattery: [String: Any],
        isCharging: Bool,
        isOnACPower: Bool
    ) -> Int? {
        guard !isCharging, !isOnACPower else { return nil }
        for key in ["AvgTimeToEmpty", "TimeRemaining"] {
            if let minutes = validMinutes(smartBattery[key], max: maximumPlausibleTimeToEmptyMinutes) {
                return minutes
            }
        }
        return nil
    }

    /// Extracts per-port charging evidence from `AppleSmartBattery.PortControllerInfo` and `FedDetails`.
    public static func portControllerEvidence(from smartBattery: [String: Any]) -> [PortControllerEvidence] {
        let controllers = (smartBattery["PortControllerInfo"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        let fedDetails = (smartBattery["FedDetails"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        let count = max(controllers.count, fedDetails.count)
        guard count > 0 else { return [] }

        var evidence: [PortControllerEvidence] = []
        for index in 0..<count {
            let controller = index < controllers.count ? controllers[index] : nil
            let fed = index < fedDetails.count ? fedDetails[index] : nil

            let maxPowerMw = controller.flatMap { positiveFinite($0["PortControllerMaxPower"], max: 500_000) }
            let maxPowerWatts = maxPowerMw.map { $0 / 1_000 }
            let pdState = controller.flatMap { intValue($0["PortControllerPDst"]) } ?? 0
            let attachCount = controller.flatMap { intValue($0["PortControllerAttachCount"]) } ?? 0
            let detachCount = controller.flatMap { intValue($0["PortControllerDetachCount"]) } ?? 0
            let fetStatus = controller.flatMap { intValue($0["PortControllerFetStatus"]) } ?? 0
            let nPDOs = controller.flatMap { intValue($0["PortControllerNPDOs"]) } ?? 0
            let pdVendorID = fed.flatMap { intValue($0["FedVendorID"]) }.flatMap { $0 > 0 ? $0 : nil }

            let hasActiveAttachment = maxPowerWatts != nil && (
                pdState > 0 || nPDOs > 0 || fetStatus > 0 || pdVendorID != nil || attachCount > detachCount
            )

            evidence.append(PortControllerEvidence(
                zeroBasedIndex: index,
                maxPowerWatts: maxPowerWatts,
                isActiveCharging: hasActiveAttachment,
                pdVendorID: pdVendorID
            ))
        }
        return evidence
    }

    private static func fallbackBatteryPowerWatts(from smartBattery: [String: Any]) -> Double? {
        let telemetryPower = (smartBattery["PowerTelemetryData"] as? [String: Any])?["BatteryPower"]
        let batteryDataPower = (smartBattery["BatteryData"] as? [String: Any])?["BatteryPower"]
        guard let raw = int64Value(telemetryPower) ?? int64Value(batteryDataPower) else { return nil }
        let watts = Double(raw) / 1_000
        guard watts.isFinite, abs(watts) <= BatteryTelemetry.maximumPlausibleWatts else { return nil }
        return watts
    }

    private static func validMinutes(_ raw: Any?, max: Int) -> Int? {
        guard let value = intValue(raw), value > 0, value != unknownTimeSentinel, value <= max else {
            return nil
        }
        return value
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let value = value as? Int { return value }
        if let value = value as? NSNumber { return value.intValue }
        return nil
    }

    private static func int64Value(_ value: Any?) -> Int64? {
        if let value = value as? Int64 { return value }
        if let value = value as? Int { return Int64(value) }
        if let value = value as? NSNumber { return value.int64Value }
        return nil
    }

    private static func doubleValue(_ value: Any?) -> Double? {
        if let value = value as? Double { return value.isFinite ? value : nil }
        if let value = value as? Int { return Double(value) }
        if let value = value as? NSNumber {
            let result = value.doubleValue
            return result.isFinite ? result : nil
        }
        return nil
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        if let value = value as? Bool { return value }
        if let value = value as? NSNumber { return value.intValue != 0 }
        return nil
    }

    private static func positiveFinite(_ value: Any?, max: Double) -> Double? {
        guard let number = doubleValue(value), number > 0, number <= max else { return nil }
        return number
    }

    private static func clampedUnsigned(_ value: Any?) -> UInt64 {
        guard let signed = int64Value(value), signed > 0 else { return 0 }
        return UInt64(signed)
    }
}

public enum BatteryFormatting {
    public static func duration(minutes: Int) -> String {
        guard minutes > 0 else { return CoreL10n.batteryAlmostFull }
        let hours = minutes / 60
        let remainingMinutes = minutes % 60
        if hours > 0, remainingMinutes > 0 {
            return CoreL10n.batteryDurationHoursMinutes(hours, remainingMinutes)
        }
        if hours > 0 {
            return CoreL10n.batteryDurationHours(hours)
        }
        return CoreL10n.batteryDurationMinutes(remainingMinutes)
    }

    public static func durationChinese(minutes: Int) -> String {
        DeckBarLocalization.withLanguage(.simplifiedChinese) {
            duration(minutes: minutes)
        }
    }

    public static func timeEstimateSummary(for battery: BatteryStatus) -> String? {
        if battery.isFullyCharged && battery.isOnACPower {
            return CoreL10n.batteryFullyCharged
        }
        if battery.isCharging, let minutes = battery.timeToFullMinutes {
            return CoreL10n.batteryTimeToFull(duration(minutes: minutes))
        }
        if battery.isCharging {
            return CoreL10n.batteryCalculatingTimeToFull
        }
        if !battery.isOnACPower, let minutes = battery.timeToEmptyMinutes {
            return CoreL10n.batteryTimeRemaining(duration(minutes: minutes))
        }
        return nil
    }

    public static func adapterSpecSummary(for battery: BatteryStatus) -> String? {
        guard battery.isOnACPower else { return nil }
        var parts: [String] = []
        if let watts = battery.adapterWatts {
            parts.append("\(UsbCSpeedParser.formatNumber(watts)) W")
        }
        if let volts = battery.adapterVoltageVolts, let amps = battery.adapterCurrentAmps {
            parts.append("\(UsbCSpeedParser.formatNumber(volts))V \(UsbCSpeedParser.formatNumber(amps))A")
        } else if let volts = battery.adapterVoltageVolts {
            parts.append("\(UsbCSpeedParser.formatNumber(volts))V")
        } else if let amps = battery.adapterCurrentAmps {
            parts.append("\(UsbCSpeedParser.formatNumber(amps))A")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
