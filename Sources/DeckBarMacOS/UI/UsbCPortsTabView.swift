#if os(macOS)
import DeckBarCore
import SwiftUI

struct UsbCPortsSectionView: View {
    let model: DeckBarAppModel

    var body: some View {
        VStack(alignment: .leading, spacing: DeckBarTheme.cardSpacing) {
            if !model.isFeatureUnlocked(.usbCDiagnostics) {
                ProFeatureLockCard(
                    feature: .usbCDiagnostics,
                    detail: L10n.usbcLockDetail
                ) {
                    model.requestOpenSettings()
                }
            } else {
                InfoBanner(text: L10n.usbcHonestyBanner)

                if let error = model.usbCError {
                    InfoBanner(text: L10n.usbcErrorBanner(error), systemImage: DeckBarSymbols.warning, color: DeckBarTheme.amber)
                }

                if model.isRefreshingUsbC && model.usbCPorts.isEmpty {
                    scanningState
                } else if !model.isRefreshingUsbC && model.usbCPorts.isEmpty {
                    EmptyStateCard(
                        title: L10n.usbcEmptyTitle,
                        message: L10n.usbcEmptyMessage,
                        systemImage: DeckBarSymbols.ports,
                        buttonTitle: L10n.usbcEmptyButton
                    ) {
                        model.refreshUsbCPorts()
                    }
                } else {
                    ForEach(model.usbCPorts) { port in
                        UsbCPortCardView(port: port)
                    }
                }
            }
        }
    }

    private var scanningState: some View {
        DeckBarCard {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.usbcLoadingTitle)
                        .font(.subheadline.weight(.semibold))
                    Text(L10n.usbcLoadingDetail)
                        .deckBarSecondaryCaption()
                }
                Spacer()
            }
            .padding(.vertical, 4)
        }
    }
}

struct UsbCPortCardView: View {
    let port: UsbCPortStatus

    var body: some View {
        DeckBarCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: deviceIcon)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(protocolColor)
                        .frame(width: 32, height: 32)
                        .background(protocolColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(portTitle)
                            .font(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(port.connectedDeviceName ?? L10n.usbcDeviceUnconnected)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(2)
                    }

                    Spacer(minLength: 6)
                    DeckBarPill(text: port.linkProtocol, color: protocolColor)
                }

                if let warning = port.bottleneckWarning {
                    warningBanner(warning)
                }

                VStack(spacing: 7) {
                    metricRow(title: L10n.usbcMetricSpeed, value: speedText, systemImage: DeckBarSymbols.speed)
                    metricRow(title: L10n.usbcMetricPower, value: powerText, systemImage: DeckBarSymbols.bolt)
                    if isChargingOnlyPort {
                        HStack(spacing: 7) {
                            Image(systemName: DeckBarSymbols.bolt)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 18)
                            Text(L10n.usbcMetricPowerStatus)
                                .deckBarSecondaryCaption()
                            Spacer()
                            DeckBarPill(
                                text: L10n.usbcMetricPowerActive,
                                systemImage: DeckBarSymbols.checkmark,
                                color: DeckBarTheme.green
                            )
                        }
                    } else {
                        HStack(spacing: 7) {
                            Image(systemName: DeckBarSymbols.video)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 18)
                            Text(L10n.usbcMetricVideo)
                                .deckBarSecondaryCaption()
                            Spacer()
                            DeckBarPill(
                                text: port.dpAltModeActive ? L10n.usbcVideoDPActive : (port.connectedDeviceName == nil ? L10n.usbcVideoUnconnected : L10n.usbcVideoInactive),
                                systemImage: port.dpAltModeActive ? DeckBarSymbols.checkmark : nil,
                                color: port.dpAltModeActive ? DeckBarTheme.green : .gray
                            )
                        }
                    }
                }

                if let powerSummary {
                    Text(powerSummary)
                        .deckBarSecondaryDigitCaption2()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var isChargingOnlyPort: Bool {
        port.isPowerDeliveryActive && port.negotiatedSpeedMbps == nil && !port.dpAltModeActive
    }

    private var speedText: String {
        if let speed = UsbCSpeedParser.displaySpeed(port.negotiatedSpeedMbps) {
            return speed
        }
        return isChargingOnlyPort ? L10n.usbcSpeedChargingOnly : L10n.usbcSpeedUnreported
    }

    private var portTitle: String {
        if port.portKind == .magSafe || port.id.hasPrefix("magsafe-") {
            return "MagSafe 3"
        }
        if port.id.hasPrefix("port-"), let number = Int(port.id.dropFirst(5)) {
            return L10n.usbcPortNumbered(number)
        }
        return L10n.usbcPortGeneric(port.id)
    }

    private var deviceIcon: String {
        if port.portKind == .magSafe || isChargingOnlyPort {
            return DeckBarSymbols.bolt
        }
        guard let deviceName = port.connectedDeviceName?.lowercased() else {
            return DeckBarSymbols.ports
        }
        if deviceName.contains("display") || deviceName.contains("monitor") || deviceName.contains("studio") {
            return DeckBarSymbols.display
        }
        if deviceName.contains("ssd") || deviceName.contains("disk") || deviceName.contains("drive") {
            return DeckBarSymbols.externalDrive
        }
        if deviceName.contains("dock") || deviceName.contains("station") {
            return DeckBarSymbols.dock
        }
        if deviceName.contains("charger") || deviceName.contains("power") || deviceName.contains("电源") {
            return DeckBarSymbols.bolt
        }
        if deviceName.contains("ethernet") || deviceName.contains("network") {
            return DeckBarSymbols.network
        }
        return DeckBarSymbols.ports
    }

    private var protocolColor: Color {
        let value = port.linkProtocol.lowercased()
        if value.contains("charging") || value.contains("充电") || port.isPowerDeliveryActive && port.negotiatedSpeedMbps == nil {
            return DeckBarTheme.green
        }
        if value.contains("thunderbolt") || value.contains("雷雳") || value.contains("usb4") {
            return DeckBarTheme.violet
        }
        if value.contains("usb 3") || value.contains("usb3") || value.contains("superspeed") {
            return DeckBarTheme.cyan
        }
        if value.contains("usb 2") || value.contains("usb2") || value.contains("480") || value == "not connected" || value == "未连接" {
            return .gray
        }
        return DeckBarTheme.accent
    }

    private func metricRow(title: String, value: String, systemImage: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: systemImage)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 18)
            Text(title)
                .deckBarSecondaryCaption()
            Spacer()
            Text(value)
                .font(.caption.weight(.semibold).monospacedDigit())
                .lineLimit(1)
        }
    }

    private var powerText: String {
        guard let watts = port.pdPowerWatts else {
            if port.pdVoltageVolts != nil || port.pdCurrentAmps != nil {
                return L10n.usbcPowerVoltageCurrentReported
            }
            return L10n.usbcPowerUnreported
        }
        return "\(UsbCSpeedParser.formatNumber(watts)) W"
    }

    private var powerSummary: String? {
        var segments: [String] = []
        var parts: [String] = []
        if let volts = port.pdVoltageVolts {
            parts.append("\(UsbCSpeedParser.formatNumber(volts)) V")
        }
        if let amps = port.pdCurrentAmps {
            parts.append("\(UsbCSpeedParser.formatNumber(amps)) A")
        }
        if let watts = port.pdPowerWatts {
            parts.append("\(UsbCSpeedParser.formatNumber(watts)) W")
        }
        if !parts.isEmpty {
            segments.append(L10n.usbcPowerProfile(parts.joined(separator: " × ")))
        }
        if let realTimeWatts = port.realTimePowerWatts {
            segments.append(L10n.usbcPowerRealtimeInput(TelemetryFormatting.power(realTimeWatts)))
        }
        return segments.isEmpty ? nil : segments.joined(separator: " · ")
    }

    private func warningBanner(_ warning: String) -> some View {
        // 结构化严重度决定颜色，不再嗅探文案（避免改文案即变色失效）。
        let isCritical = port.bottleneckSeverity == .critical
        return HStack(alignment: .top, spacing: 7) {
            Image(systemName: DeckBarSymbols.warningFill)
                .font(.caption)
            Text(warning)
                .font(.caption.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(isCritical ? DeckBarTheme.red : DeckBarTheme.amber)
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((isCritical ? DeckBarTheme.red : DeckBarTheme.amber).opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}
#endif
