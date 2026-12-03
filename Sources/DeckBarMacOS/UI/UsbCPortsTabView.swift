#if os(macOS)
import DeckBarCore
import SwiftUI

struct UsbCPortsTabView: View {
    @ObservedObject var model: DeckBarAppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DeckBarTheme.cardSpacing) {
                header
                InfoBanner(text: "这里只展示设备当前已经协商成功的真实规格，不推测线材或接口没有启用时的理论上限。")

                if let error = model.usbCError ?? model.state.usbCError {
                    InfoBanner(text: "接口信息暂时不可用：\(error)", systemImage: DeckBarSymbols.warning, color: DeckBarTheme.amber)
                }

                if model.isRefreshingUsbC && model.state.usbCPorts.isEmpty {
                    scanningState
                } else if !model.isRefreshingUsbC && model.state.usbCPorts.isEmpty {
                    EmptyStateCard(
                        title: "已完成扫描",
                        message: "当前未检测到外接 Type-C 设备。接入扩展坞、硬盘、显示器或充电器后，可重新扫描。",
                        systemImage: DeckBarSymbols.ports,
                        buttonTitle: "重新扫描"
                    ) {
                        model.refreshUsbCPorts()
                    }
                } else {
                    ForEach(model.state.usbCPorts) { port in
                        UsbCPortCardView(port: port)
                    }
                }
            }
            .padding(.horizontal, 1)
            .padding(.vertical, 2)
            .reportPopoverHeight(.content)
        }
        .scrollIndicators(.hidden)
    }

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("接口状态")
                    .font(.subheadline.weight(.bold))
                Text(lastUpdatedText)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                model.refreshUsbCPorts()
            } label: {
                ZStack {
                    if model.isRefreshingUsbC {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.72)
                    } else {
                        Image(systemName: DeckBarSymbols.refresh)
                            .font(.system(size: 12, weight: .bold))
                    }
                }
                .frame(width: 28, height: 28)
                .contentShape(Circle())
                .deckBarGlass(in: Circle(), interactive: true)
            }
            .buttonStyle(DeckBarPressButtonStyle())
            .disabled(model.isRefreshingUsbC)
            .help("重新检测 USB-C / 雷雳接口")
        }
    }

    private var lastUpdatedText: String {
        if model.isRefreshingUsbC {
            return "正在检测接口…"
        }
        guard let lastUpdatedAt = model.usbCLastUpdatedAt else {
            return "尚未完成首次检测"
        }
        return "更新于 \(lastUpdatedAt.formatted(date: .omitted, time: .shortened))"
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
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.vertical, 4)
        }
    }
}

private struct UsbCPortCardView: View {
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
                    metricRow(title: "协商速率", value: UsbCSpeedParser.displaySpeed(port.negotiatedSpeedMbps) ?? "未报告", systemImage: DeckBarSymbols.speed)
                    metricRow(title: "PD 供电", value: powerText, systemImage: DeckBarSymbols.bolt)
                    HStack(spacing: 7) {
                        Image(systemName: DeckBarSymbols.video)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 18)
                        Text("视频通道")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        DeckBarPill(
                            text: port.dpAltModeActive ? "DP 已启用" : "未启用",
                            systemImage: port.dpAltModeActive ? DeckBarSymbols.checkmark : nil,
                            color: port.dpAltModeActive ? DeckBarTheme.green : .gray
                        )
                    }
                }

                if let powerSummary {
                    Text(powerSummary)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var portTitle: String {
        if port.id.hasPrefix("port-"), let number = Int(port.id.dropFirst(5)) {
            return "接口 \(number)"
        }
        return "接口 \(port.id)"
    }

    private var deviceIcon: String {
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
        if deviceName.contains("charger") || deviceName.contains("power") {
            return DeckBarSymbols.bolt
        }
        if deviceName.contains("ethernet") || deviceName.contains("network") {
            return DeckBarSymbols.network
        }
        return DeckBarSymbols.ports
    }

    private var protocolColor: Color {
        let value = port.linkProtocol.lowercased()
        if value.contains("thunderbolt") || value.contains("雷雳") || value.contains("usb4") {
            return DeckBarTheme.violet
        }
        if value.contains("usb 3") || value.contains("usb3") || value.contains("superspeed") {
            return DeckBarTheme.cyan
        }
        if value.contains("usb 2") || value.contains("usb2") || value.contains("480") {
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
                .font(.caption)
                .foregroundStyle(.secondary)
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
        guard !parts.isEmpty else { return nil }
        return "供电档位 " + parts.joined(separator: " × ")
    }

    private func warningBanner(_ warning: String) -> some View {
        let isCritical = warning.contains("480 Mbps") || warning.contains("USB 2")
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
