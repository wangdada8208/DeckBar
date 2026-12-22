#if os(macOS)
import DeckBarCore
import SwiftUI

struct SystemTabView: View {
    let model: DeckBarAppModel
    var onSelectCategory: ((SystemMetricCategory) -> Void)? = nil

    var body: some View {
        ScrollView {
            VStack(spacing: DeckBarTheme.cardSpacing) {
                if let telemetry = model.telemetry.snapshot {
                    Grid(horizontalSpacing: DeckBarTheme.cardSpacing, verticalSpacing: DeckBarTheme.cardSpacing) {
                        GridRow {
                            cpuCard(telemetry)
                            networkCard(telemetry)
                        }
                        GridRow {
                            memoryCard(telemetry)
                            diskCard(telemetry)
                        }
                    }
                    SensorStrip(telemetry: telemetry)
                    if let battery = model.batteryStatus, shouldShowPowerCard(battery) {
                        PowerSummaryCard(battery: battery)
                    }
                } else {
                    EmptyStateCard(
                        title: "正在采样",
                        message: "第一份系统快照还没有准备好，通常只需要几秒钟。",
                        systemImage: DeckBarSymbols.waveform
                    )
                }

                if let error = model.telemetry.error {
                    InfoBanner(text: error, systemImage: DeckBarSymbols.warning, color: DeckBarTheme.amber)
                }
            }
            .padding(.horizontal, 1)
            .padding(.vertical, 2)
        }
        .scrollIndicators(.hidden)
    }

    private func cpuCard(_ telemetry: SystemSnapshot) -> some View {
        let totalText = TelemetryFormatting.percent(telemetry.cpuTotal)
        let pCoreText = optionalPercent(telemetry.cpuPerformanceCores)
        let eCoreText = optionalPercent(telemetry.cpuEfficiencyCores)
        return BentoMetricCard(
            title: "CPU",
            systemImage: DeckBarSymbols.cpu,
            tint: DeckBarTheme.accent,
            action: categoryAction(.cpu)
        ) {
            HStack(alignment: .firstTextBaseline) {
                Text(totalText)
                    .font(.system(size: 25, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .deckBarNumericTransition(value: totalText)
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("P 核 \(pCoreText)")
                        .deckBarNumericTransition(value: pCoreText)
                    Text("E 核 \(eCoreText)")
                        .deckBarNumericTransition(value: eCoreText)
                }
                .deckBarSecondaryDigitCaption2()
            }
            LiveAreaChart(values: model.telemetry.cpuHistory, color: DeckBarTheme.accent, height: 36)
        }
    }

    private func networkCard(_ telemetry: SystemSnapshot) -> some View {
        let downText = TelemetryFormatting.bytesPerSecond(telemetry.netDownBytesPerSec)
        let upText = TelemetryFormatting.bytesPerSecond(telemetry.netUpBytesPerSec)
        return BentoMetricCard(
            title: "实时网速",
            systemImage: DeckBarSymbols.network,
            tint: DeckBarTheme.green,
            action: categoryAction(.network)
        ) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Label(downText, systemImage: DeckBarSymbols.downloadArrow)
                        .foregroundStyle(DeckBarTheme.cyan)
                        .deckBarNumericTransition(value: downText)
                }
                Spacer()
                Label(upText, systemImage: DeckBarSymbols.uploadArrow)
                    .foregroundStyle(DeckBarTheme.violet)
                    .deckBarNumericTransition(value: upText)
            }
            .font(.caption.weight(.semibold).monospacedDigit())
            .labelStyle(.titleAndIcon)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            LiveAreaChart(values: model.telemetry.networkDownHistory, color: DeckBarTheme.cyan, height: 36)
        }
    }

    private func memoryCard(_ telemetry: SystemSnapshot) -> some View {
        let ratio = memoryRatio(telemetry)
        let ratioText = TelemetryFormatting.percent(ratio)
        let usageText = "\(TelemetryFormatting.byteCount(telemetry.memoryUsedBytes)) / \(TelemetryFormatting.byteCount(telemetry.memoryTotalBytes))"
        return BentoMetricCard(
            title: "内存",
            systemImage: DeckBarSymbols.memory,
            tint: DeckBarTheme.violet,
            action: categoryAction(.memory)
        ) {
            HStack(alignment: .firstTextBaseline) {
                Text(ratioText)
                    .font(.system(size: 23, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .deckBarNumericTransition(value: ratioText)
                Spacer()
                DeckBarPill(text: memoryPressureLabel(telemetry.memoryPressure), color: memoryPressureColor(telemetry.memoryPressure))
            }
            DeckBarProgressBar(value: ratio, color: memoryPressureColor(telemetry.memoryPressure), height: 7)
            Text(usageText)
                .help(memoryDetails(telemetry.memoryBreakdown))
                .deckBarSecondaryDigitCaption2()
                .lineLimit(1)
                .deckBarNumericTransition(value: usageText)
        }
    }

    private func diskCard(_ telemetry: SystemSnapshot) -> some View {
        let freeText = TelemetryFormatting.byteCount(telemetry.diskFreeBytes)
        let readText = TelemetryFormatting.bytesPerSecond(telemetry.diskReadBytesPerSec)
        let writeText = TelemetryFormatting.bytesPerSecond(telemetry.diskWriteBytesPerSec)
        return BentoMetricCard(
            title: "磁盘",
            systemImage: DeckBarSymbols.disk,
            tint: DeckBarTheme.amber,
            action: categoryAction(.disk)
        ) {
            VStack(alignment: .leading, spacing: 4) {
                Text(freeText)
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .deckBarNumericTransition(value: freeText)
                Text("剩余可用")
                    .deckBarSecondaryCaption2()
                    .help(diskDetails(telemetry))
            }
            Spacer(minLength: 0)
            HStack {
                Label("读 \(readText)", systemImage: DeckBarSymbols.diskRead)
                    .deckBarNumericTransition(value: readText)
                Spacer()
                Label("写 \(writeText)", systemImage: DeckBarSymbols.diskWrite)
                    .deckBarNumericTransition(value: writeText)
            }
            .deckBarSecondaryDigitCaption2()
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
    }

    private func shouldShowPowerCard(_ battery: BatteryStatus) -> Bool {
        battery.isOnACPower
            || battery.isCharging
            || battery.inputPowerWatts != nil
            || battery.powerWatts != nil
            || battery.timeToFullMinutes != nil
            || battery.timeToEmptyMinutes != nil
    }

    private func categoryAction(_ category: SystemMetricCategory) -> (() -> Void)? {
        guard let onSelectCategory else { return nil }
        return { onSelectCategory(category) }
    }

    private func memoryDetails(_ details: MemoryBreakdown?) -> String {
        guard let details else { return "" }
        let bytes = TelemetryFormatting.byteCount
        return "应用 \(bytes(details.appBytes)) · 固定 \(bytes(details.wiredBytes)) · 压缩 \(bytes(details.compressedBytes)) · 缓存 \(bytes(details.cachedFileBytes))"
    }

    private func diskDetails(_ telemetry: SystemSnapshot) -> String {
        guard let immediate = telemetry.diskImmediatelyAvailableBytes else { return "系统估计可供重要用途使用的空间" }
        let difference = telemetry.diskFreeBytes > immediate ? telemetry.diskFreeBytes - immediate : 0
        return "立即可用 \(TelemetryFormatting.byteCount(immediate)) · 预计额外可用 \(TelemetryFormatting.byteCount(difference))"
    }

    private func memoryRatio(_ telemetry: SystemSnapshot) -> Double {
        guard telemetry.memoryTotalBytes > 0 else { return 0 }
        return Double(telemetry.memoryUsedBytes) / Double(telemetry.memoryTotalBytes)
    }

    private func optionalPercent(_ value: Double?) -> String {
        guard let value else { return "--" }
        return TelemetryFormatting.percent(value)
    }

    private func memoryPressureLabel(_ pressure: MemoryPressureLevel) -> String {
        switch pressure {
        case .normal: "正常"
        case .warning: "偏高"
        case .critical: "紧张"
        case .unknown: "未知"
        }
    }

    private func memoryPressureColor(_ pressure: MemoryPressureLevel) -> Color {
        switch pressure {
        case .normal: DeckBarTheme.green
        case .warning: DeckBarTheme.amber
        case .critical: DeckBarTheme.red
        case .unknown: .gray
        }
    }
}

private struct BentoMetricCard<Content: View>: View {
    let title: String
    let systemImage: String
    let tint: Color
    var action: (() -> Void)? = nil
    @ViewBuilder let content: Content
    @State private var isHovered = false

    var body: some View {
        if let action {
            Button(action: action) {
                cardBody
            }
            .buttonStyle(DeckBarPressButtonStyle())
            .help("点击查看 \(title) 占用进程")
        } else {
            cardBody
        }
    }

    private var cardBody: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(tint)
                    .frame(width: 20, height: 20)
                    .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if action != nil {
                    Image(systemName: DeckBarSymbols.forward)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(isHovered ? Color.primary.opacity(0.72) : Color.secondary.opacity(0.55))
                }
            }
            content
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
        .contentShape(RoundedRectangle(cornerRadius: DeckBarTheme.cardCornerRadius, style: .continuous))
        .deckBarGlass(
            in: RoundedRectangle(cornerRadius: DeckBarTheme.cardCornerRadius, style: .continuous),
            tint: tint.opacity(isHovered ? 0.55 : 0.35),
            interactive: action != nil && isHovered
        )
        .overlay(
            RoundedRectangle(cornerRadius: DeckBarTheme.cardCornerRadius, style: .continuous)
                .strokeBorder(tint.opacity(isHovered && action != nil ? 0.32 : 0), lineWidth: 1)
        )
        .onHover { hovering in
            guard action != nil else { return }
            withAnimation(.easeOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
    }
}

private struct SensorStrip: View {
    let telemetry: SystemSnapshot

    var body: some View {
        HStack(spacing: 7) {
            SensorCapsule(
                title: "温度",
                value: TelemetryFormatting.temperature(telemetry.cpuTempCelsius),
                systemImage: DeckBarSymbols.temperature,
                color: temperatureColor
            )
            SensorCapsule(
                title: "风扇",
                value: fanText,
                systemImage: DeckBarSymbols.fan,
                color: telemetry.fanRpm.isEmpty ? .gray : DeckBarTheme.cyan
            )
            SensorCapsule(
                title: "功耗",
                value: TelemetryFormatting.power(telemetry.systemPowerWatts),
                systemImage: DeckBarSymbols.bolt,
                color: telemetry.systemPowerWatts == nil ? .gray : DeckBarTheme.amber
            )
        }
    }

    private var temperatureColor: Color {
        guard let temperature = telemetry.cpuTempCelsius else { return .gray }
        if temperature >= 85 { return DeckBarTheme.red }
        if temperature >= 70 { return DeckBarTheme.amber }
        return DeckBarTheme.green
    }

    private var fanText: String {
        guard !telemetry.fanRpm.isEmpty else { return "未提供" }
        if telemetry.fanRpm.count == 1, let first = telemetry.fanRpm.first {
            return "\(first) rpm"
        }
        return telemetry.fanRpm.map { "\($0)" }.joined(separator: "/") + " rpm"
    }
}

private struct SensorCapsule: View {
    let title: String
    let value: String
    let systemImage: String
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(color)
            Text(title)
                .deckBarSecondaryCaption2()
            Text(value)
                .font(.caption2.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .deckBarNumericTransition(value: value)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity)
        .deckBarGlass(in: Capsule())
    }
}

private struct PowerSummaryCard: View {
    let battery: BatteryStatus

    var body: some View {
        let tint = stateColor
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: stateSymbol)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(tint)
                    .frame(width: 20, height: 20)
                    .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                Text(stateTitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary.opacity(0.9))
                if let percent = battery.percentage {
                    Text("\(percent.value)%")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .deckBarNumericTransition(value: percent.value)
                }
                Spacer(minLength: 6)
                if let estimate = BatteryFormatting.timeEstimateSummary(for: battery) {
                    DeckBarPill(text: estimate, color: tint)
                }
            }

            HStack(spacing: 10) {
                if let adapterSpec = BatteryFormatting.adapterSpecSummary(for: battery) {
                    metricItem(title: "适配器", value: adapterSpec)
                }
                if let inputWatts = battery.inputPowerWatts {
                    metricItem(title: "实时输入", value: TelemetryFormatting.power(inputWatts))
                }
                if let batteryWatts = battery.powerWatts, abs(batteryWatts) >= 0.1 {
                    let isChargeFlow = battery.isCharging || batteryWatts > 0
                    metricItem(
                        title: isChargeFlow ? "充入电池" : "电池放电",
                        value: TelemetryFormatting.power(abs(batteryWatts))
                    )
                }
                if let loadWatts = battery.systemLoadWatts {
                    metricItem(title: "整机负载", value: TelemetryFormatting.power(loadWatts))
                }
                Spacer(minLength: 0)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .deckBarGlass(
            in: RoundedRectangle(cornerRadius: DeckBarTheme.cardCornerRadius, style: .continuous),
            tint: tint.opacity(0.32)
        )
    }

    private func metricItem(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .deckBarSecondaryCaption2()
            Text(value)
                .font(.caption2.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .deckBarNumericTransition(value: value)
        }
    }

    private var stateTitle: String {
        if battery.isCharging { return "正在充电" }
        if battery.isFullyCharged && battery.isOnACPower { return "电源供电 · 已充满" }
        if battery.isOnACPower { return "电源供电" }
        return "使用电池"
    }

    private var stateSymbol: String {
        if battery.isCharging || battery.isOnACPower { return DeckBarSymbols.bolt }
        guard let value = battery.percentage?.value else { return DeckBarSymbols.battery50 }
        if value >= 75 { return DeckBarSymbols.battery100 }
        if value >= 50 { return DeckBarSymbols.battery75 }
        if value >= 25 { return DeckBarSymbols.battery50 }
        return DeckBarSymbols.battery25
    }

    private var stateColor: Color {
        if battery.isCharging { return DeckBarTheme.green }
        if battery.isOnACPower { return DeckBarTheme.cyan }
        if let value = battery.percentage?.value, value <= 20 { return DeckBarTheme.red }
        return DeckBarTheme.amber
    }
}
#endif
