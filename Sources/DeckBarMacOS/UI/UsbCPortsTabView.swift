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
                    detail: "查看 USB-C / 雷雳端口当前协商速率、PD 供电功率与 DP 视频通道瓶颈诊断。",
                    onBuyPro: { model.openProPurchasePage() }
                ) {
                    model.presentProPrompt(for: .usbCDiagnostics)
                }
            } else {
                InfoBanner(text: "这里只展示设备当前已经协商成功的真实规格，不推测线材或接口没有启用时的理论上限。")

                if let error = model.usbCError {
                    InfoBanner(
                        text: error,
                        systemImage: DeckBarSymbols.warningFill,
                        color: DeckBarTheme.amber,
                        onRetry: { model.refreshUsbCPorts() },
                        onDismiss: { model.clearUsbCError() }
                    )
                }

                if model.isRefreshingUsbC && model.usbCPorts.isEmpty {
                    scanningState
                } else if !model.isRefreshingUsbC && model.usbCPorts.isEmpty {
                    EmptyStateCard(
                        title: "已完成扫描",
                        message: "当前未检测到外接 Type-C 设备。接入扩展坞、硬盘、显示器或充电器后，可重新扫描。",
                        systemImage: DeckBarSymbols.ports,
                        buttonTitle: "重新扫描"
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
                    Text("正在读取接口信息")
                        .font(.subheadline.weight(.semibold))
                    Text("检测在后台进行，不会卡住整个面板。")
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
                        Text(port.connectedDeviceName ?? "未连接设备")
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
                    metricRow(title: "协商速率", value: speedText, systemImage: DeckBarSymbols.speed)
                    metricRow(title: "PD 供电", value: powerText, systemImage: DeckBarSymbols.bolt)
                    if port.dpAltModeActive || !isChargingOnlyPort {
                        HStack(spacing: 7) {
                            Image(systemName: DeckBarSymbols.video)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 18)
                            Text("视频通道")
                                .deckBarSecondaryCaption()
                            Spacer()
                            DeckBarPill(
                                text: port.dpAltModeActive ? "DP 已启用" : (port.connectedDeviceName == nil ? "未连接" : "未启用"),
                                systemImage: port.dpAltModeActive ? DeckBarSymbols.checkmark : nil,
                                color: port.dpAltModeActive ? DeckBarTheme.green : .gray
                            )
                        }
                    }
                    if let displayDetailText {
                        metricRow(title: "显示输出", value: displayDetailText, systemImage: DeckBarSymbols.display)
                    }
                    if let dpLinkDetailText {
                        metricRow(title: "DP 链路", value: dpLinkDetailText, systemImage: DeckBarSymbols.waveform)
                    }
                    if port.isPowerDeliveryActive {
                        HStack(spacing: 7) {
                            Image(systemName: DeckBarSymbols.bolt)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 18)
                            Text("供电状态")
                                .deckBarSecondaryCaption()
                            Spacer()
                            DeckBarPill(
                                text: "供电中",
                                systemImage: DeckBarSymbols.checkmark,
                                color: DeckBarTheme.green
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

    private var displayDetailText: String? {
        guard port.dpAltModeActive else { return nil }
        return port.dpResolutionText ?? port.dpDisplayName
    }

    private var dpLinkDetailText: String? {
        guard port.dpAltModeActive else { return nil }
        var parts: [String] = []
        if let rate = port.dpLinkRateText, !rate.isEmpty {
            parts.append(rate)
        }
        if let lanes = port.dpLaneCount, lanes > 0 {
            parts.append("\(lanes) 通道")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var speedText: String {
        if let speed = UsbCSpeedParser.displaySpeed(port.negotiatedSpeedMbps) {
            return speed
        }
        if port.dpAltModeActive && port.isPowerDeliveryActive {
            return "仅视频与供电"
        }
        if port.dpAltModeActive {
            return "仅视频输出"
        }
        return isChargingOnlyPort ? "仅供电" : "未报告"
    }

    private var portTitle: String {
        if port.portKind == .magSafe || port.id.hasPrefix("magsafe-") {
            return "MagSafe 3"
        }
        if port.id.hasPrefix("port-"), let number = Int(port.id.dropFirst(5)) {
            return "USB-C 接口 \(number)"
        }
        return "接口 \(port.id)"
    }

    private var deviceIcon: String {
        if port.portKind == .magSafe || isChargingOnlyPort {
            return DeckBarSymbols.bolt
        }
        if port.dpAltModeActive {
            return DeckBarSymbols.display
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
        if value.contains("充电") || port.isPowerDeliveryActive && port.negotiatedSpeedMbps == nil && !port.dpAltModeActive {
            return DeckBarTheme.green
        }
        if value.contains("thunderbolt") || value.contains("雷雳") || value.contains("usb4") {
            return DeckBarTheme.violet
        }
        if port.dpAltModeActive {
            return DeckBarTheme.accent
        }
        if value.contains("usb 3") || value.contains("usb3") || value.contains("superspeed") {
            return DeckBarTheme.cyan
        }
        if value.contains("usb 2") || value.contains("usb2") || value.contains("480") || value == "未连接" {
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
                return "已报告电压电流"
            }
            return "未报告"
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
            segments.append("供电档位 " + parts.joined(separator: " × "))
        }
        if let realTimeWatts = port.realTimePowerWatts {
            segments.append("实时输入 \(TelemetryFormatting.power(realTimeWatts))")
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
