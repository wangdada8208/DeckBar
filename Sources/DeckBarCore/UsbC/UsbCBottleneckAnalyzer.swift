import Foundation

public enum UsbCBottleneckSeverity: String, Codable, Equatable, Sendable {
    case none
    case info
    case warning
    case critical
}

public struct UsbCAnalysisInput: Equatable, Sendable, Codable {
    public var isConnected: Bool
    public var connectedDeviceName: String? = nil
    public var deviceKind: UsbCDeviceKind = .unknown
    public var downstreamDeviceNames: [String] = []
    public var physicalCapabilityMbps: Int? = nil
    public var negotiatedSpeedMbps: Int? = nil
    public var usesThunderboltLink: Bool = false
    public var thunderboltGeneration: Int? = nil
    public var hasUSB4Capability: Bool = false
    public var pdVoltageVolts: Double? = nil
    public var pdCurrentAmps: Double? = nil
    public var pdPowerWatts: Double? = nil
    public var dpAltModeActive: Bool = false
    public var isChargingOnly: Bool = false
    public var isMagSafe: Bool = false
}

public struct UsbCAnalysisResult: Equatable, Sendable, Codable {
    public var linkProtocol: String
    public var bottleneckWarning: String?
    public var bottleneckSeverity: UsbCBottleneckSeverity
    public var powerDeliverySummary: String?
    public var honestyNote: String

}

public enum UsbCBottleneckAnalyzer {
    public static var honestyNote: String { CoreL10n.usbcHonestyNote }

    public static func analyze(_ input: UsbCAnalysisInput) -> UsbCAnalysisResult {
        let bottleneck = bottleneckWarning(for: input)
        return UsbCAnalysisResult(
            linkProtocol: linkProtocol(for: input),
            bottleneckWarning: bottleneck?.message,
            bottleneckSeverity: bottleneck?.severity ?? .none,
            powerDeliverySummary: powerDeliverySummary(
                voltageVolts: input.pdVoltageVolts,
                currentAmps: input.pdCurrentAmps,
                watts: input.pdPowerWatts
            ),
            honestyNote: honestyNote
        )
    }

    public static func linkProtocol(for input: UsbCAnalysisInput) -> String {
        guard input.isConnected else { return CoreL10n.usbcNotConnected }

        if input.isChargingOnly {
            return input.isMagSafe ? CoreL10n.usbcMagSafeCharging : CoreL10n.usbcPDCharging
        }

        if input.usesThunderboltLink {
            if let generation = input.thunderboltGeneration {
                return "Thunderbolt \(generation)"
            }
            if let speed = input.negotiatedSpeedMbps {
                let speedText = UsbCSpeedParser.displaySpeed(speed) ?? CoreL10n.usbcUnknownSpeed
                return CoreL10n.usbcThunderboltUSB4Speed(speedText)
            }
            return "Thunderbolt / USB4"
        }

        guard let speed = input.negotiatedSpeedMbps else {
            if input.dpAltModeActive { return "USB-C DisplayPort Alt Mode" }
            return CoreL10n.usbcSpeedNotReported
        }

        switch speed {
        case ..<0:
            return CoreL10n.usbcAbnormalSpeed
        case 0:
            return CoreL10n.usbcSpeedNotReported
        case 1..<480:
            return "USB 2.0 Low/Full Speed"
        case 480..<5_000:
            return "USB 2.0"
        case 5_000..<10_000:
            return "USB 3.2 Gen 1（5 Gb/s）"
        case 10_000..<20_000:
            return "USB 3.2 Gen 2（10 Gb/s）"
        case 20_000..<40_000:
            if input.hasUSB4Capability {
                return "USB4（20 Gb/s）"
            }
            return "USB 3.2 Gen 2×2（20 Gb/s）"
        case 40_000..<80_000:
            return input.hasUSB4Capability ? "USB4（40 Gb/s）" : "USB4 / Thunderbolt（40 Gb/s）"
        case 80_000..<120_001:
            return input.hasUSB4Capability ? "USB4 v2（80 Gb/s）" : "Thunderbolt（80 Gb/s）"
        default:
            return CoreL10n.usbcAbnormalSpeed
        }
    }

    public static func bottleneckWarning(for input: UsbCAnalysisInput) -> (message: String, severity: UsbCBottleneckSeverity)? {
        guard input.isConnected else { return nil }
        // 0 is the "speed not reported" sentinel (see protocolLabel), never a
        // negotiated 0/480 Mbps link: warning here would show a critical
        // alert contradicting the "速率未报告" label.
        guard let negotiatedSpeed = input.negotiatedSpeedMbps, negotiatedSpeed > 0 else { return nil }
        let effectiveKind = effectiveDeviceKind(primary: input.deviceKind, downstreamDeviceNames: input.downstreamDeviceNames)
        guard isBandwidthSensitive(effectiveKind) else { return nil }

        let capability = input.physicalCapabilityMbps ?? inferredMinimumCapability(input: input)
        let hasCapabilityEvidence = capability != nil && capability! >= 10_000
        // 无端口能力证据时，480Mbps 本身对带宽敏感设备已是足够证据；5Gbps 档无证据则不猜测。
        guard hasCapabilityEvidence || negotiatedSpeed <= 480 else {
            if negotiatedSpeed <= 5_000, capability != nil, capability! >= 20_000, (effectiveKind == .externalStorage || effectiveKind == .dock) {
                return (
                    CoreL10n.usbcWarningLimitedHighSpeed(UsbCSpeedParser.displaySpeed(negotiatedSpeed) ?? "\(negotiatedSpeed) Mbps"),
                    .warning
                )
            }
            return nil
        }

        let deviceLabel = deviceKindLabel(effectiveKind)
        if negotiatedSpeed <= 480 {
            let evidenceNote = hasCapabilityEvidence ? "" : CoreL10n.usbcWarningNoCapabilityEvidence
            return (
                CoreL10n.usbcWarningUSB2Suspected(deviceLabel, evidenceNote),
                .critical
            )
        }

        if negotiatedSpeed <= 5_000, let capability, capability >= 20_000, (effectiveKind == .externalStorage || effectiveKind == .dock) {
            return (
                CoreL10n.usbcWarningLimitedHighSpeed(UsbCSpeedParser.displaySpeed(negotiatedSpeed) ?? "\(negotiatedSpeed) Mbps"),
                .warning
            )
        }

        return nil
    }

    public static func powerDeliverySummary(voltageVolts: Double?, currentAmps: Double?, watts: Double?) -> String? {
        guard voltageVolts != nil || currentAmps != nil || watts != nil else { return nil }

        let voltageText = voltageVolts.map { "\(UsbCSpeedParser.formatNumber($0))V" } ?? CoreL10n.usbcVoltageNotReported
        let currentText = currentAmps.map { "\(UsbCSpeedParser.formatNumber($0))A" } ?? CoreL10n.usbcCurrentNotReported
        let computedWatts: Double?
        if let watts, watts > 0, watts.isFinite {
            computedWatts = watts
        } else if let voltageVolts, let currentAmps, voltageVolts > 0, currentAmps > 0 {
            computedWatts = voltageVolts * currentAmps
        } else {
            computedWatts = nil
        }
        let wattsText = computedWatts.map { "\(UsbCSpeedParser.formatNumber($0))W" } ?? CoreL10n.usbcPowerNotReported

        var annotations: [String] = []
        if let voltageVolts, voltageVolts >= 28, (computedWatts ?? 0) > 100 {
            annotations.append("PD 3.1 EPR")
        }
        if let currentAmps, currentAmps >= 4.5, (computedWatts ?? 0) > 60 {
            annotations.append(CoreL10n.usbcPD5AEMarker)
        }
        if let computedWatts, computedWatts < 20, voltageVolts != nil, currentAmps != nil {
            annotations.append(CoreL10n.usbcPDLowPower)
        }

        let base = "PD \(voltageText) × \(currentText) = \(wattsText)"
        if annotations.isEmpty {
            return base
        }
        return CoreL10n.usbcPDSummaryAnnotated(base, annotations.joined(separator: CoreL10n.usbcPDAnnotationSeparator))
    }

    public static func effectiveDeviceKind(primary: UsbCDeviceKind, downstreamDeviceNames: [String]) -> UsbCDeviceKind {
        let downstreamKinds = downstreamDeviceNames.map { UsbCDeviceKind.infer(fromDeviceName: $0) }
        let candidates = [primary] + downstreamKinds
        for kind in [UsbCDeviceKind.externalStorage, .display, .networkAdapter, .dock, .hub] {
            if candidates.contains(kind) { return kind }
        }
        return primary
    }

    static func isBandwidthSensitive(_ kind: UsbCDeviceKind) -> Bool {
        switch kind {
        case .externalStorage, .display, .dock, .networkAdapter:
            return true
        case .unknown, .hub, .charger, .humanInterface, .audio, .other:
            return false
        }
    }

    static func inferredMinimumCapability(input: UsbCAnalysisInput) -> Int? {
        if input.thunderboltGeneration == 5 { return 80_000 }
        if input.thunderboltGeneration == 3 || input.thunderboltGeneration == 4 { return 40_000 }
        if input.hasUSB4Capability { return 20_000 }
        if input.usesThunderboltLink { return 40_000 }
        return nil
    }

    static func deviceKindLabel(_ kind: UsbCDeviceKind) -> String {
        switch kind {
        case .externalStorage: return CoreL10n.usbcDeviceExternalStorage
        case .display: return CoreL10n.usbcDeviceDisplay
        case .dock: return CoreL10n.usbcDeviceDock
        case .networkAdapter: return CoreL10n.usbcDeviceNetworkAdapter
        case .hub: return CoreL10n.usbcDeviceHub
        case .charger: return CoreL10n.usbcDeviceCharger
        case .humanInterface: return CoreL10n.usbcDeviceHID
        case .audio: return CoreL10n.usbcDeviceAudio
        case .other, .unknown: return CoreL10n.usbcDeviceOther
        }
    }
}
