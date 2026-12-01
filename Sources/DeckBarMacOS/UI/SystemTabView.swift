#if os(macOS)
import DeckBarCore
import SwiftUI

struct SystemTabView: View {
    @ObservedObject var model: DeckBarAppModel

    private let columns = [
        GridItem(.flexible(), spacing: DeckBarTheme.cardSpacing),
        GridItem(.flexible(), spacing: DeckBarTheme.cardSpacing)
    ]

    var body: some View {
        ScrollView {
            VStack(spacing: DeckBarTheme.cardSpacing) {
                if let telemetry = model.state.telemetry {
                    LazyVGrid(columns: columns, spacing: DeckBarTheme.cardSpacing) {
                        cpuCard(telemetry)
                        networkCard(telemetry)
                        memoryCard(telemetry)
                        diskCard(telemetry)
                    }
                    SensorStrip(telemetry: telemetry)
                } else {
                    EmptyStateCard(
                        title: "正在采样",
                        message: "第一份系统快照还没有准备好，通常只需要几秒钟。",
                        systemImage: "waveform.path.ecg"
                    )
                }

                if let error = model.state.telemetryError {
                    InfoBanner(text: error, systemImage: "exclamationmark.triangle", color: DeckBarTheme.amber)
                }
            }
            .padding(.horizontal, 1)
            .padding(.vertical, 2)
        }
        .scrollIndicators(.hidden)
    }

    private func cpuCard(_ telemetry: SystemSnapshot) -> some View {
        BentoMetricCard(title: "CPU", systemImage: "cpu", tint: DeckBarTheme.accent) {
            HStack(alignment: .firstTextBaseline) {
                Text(TelemetryFormatting.percent(telemetry.cpuTotal))
                    .font(.system(size: 25, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("P 核 \(optionalPercent(telemetry.cpuPerformanceCores))")
                    Text("E 核 \(optionalPercent(telemetry.cpuEfficiencyCores))")
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            LiveAreaChart(values: model.cpuHistory, color: DeckBarTheme.accent, height: 36)
        }
    }

    private func networkCard(_ telemetry: SystemSnapshot) -> some View {
        BentoMetricCard(title: "实时网速", systemImage: "network", tint: DeckBarTheme.green) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Label(TelemetryFormatting.bytesPerSecond(telemetry.netDownBytesPerSec), systemImage: "arrow.down")
                        .foregroundStyle(DeckBarTheme.cyan)
                }
                Spacer()
                Label(TelemetryFormatting.bytesPerSecond(telemetry.netUpBytesPerSec), systemImage: "arrow.up")
                    .foregroundStyle(DeckBarTheme.violet)
            }
            .font(.caption.weight(.semibold).monospacedDigit())
            .labelStyle(.titleAndIcon)
            LiveAreaChart(values: model.networkDownHistory, color: DeckBarTheme.cyan, height: 36)
        }
    }

    private func memoryCard(_ telemetry: SystemSnapshot) -> some View {
        let ratio = memoryRatio(telemetry)
        return BentoMetricCard(title: "内存", systemImage: "memorychip", tint: DeckBarTheme.violet) {
            HStack(alignment: .firstTextBaseline) {
                Text(TelemetryFormatting.percent(ratio))
                    .font(.system(size: 23, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Spacer()
                DeckBarPill(text: memoryPressureLabel(telemetry.memoryPressure), color: memoryPressureColor(telemetry.memoryPressure))
            }
            DeckBarProgressBar(value: ratio, color: memoryPressureColor(telemetry.memoryPressure), height: 7)
            Text("\(TelemetryFormatting.byteCount(telemetry.memoryUsedBytes)) / \(TelemetryFormatting.byteCount(telemetry.memoryTotalBytes))")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private func diskCard(_ telemetry: SystemSnapshot) -> some View {
        BentoMetricCard(title: "磁盘", systemImage: "internaldrive", tint: DeckBarTheme.amber) {
            VStack(alignment: .leading, spacing: 4) {
                Text(TelemetryFormatting.byteCount(telemetry.diskFreeBytes))
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text("剩余可用")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            HStack {
                Label("读 \(TelemetryFormatting.bytesPerSecond(telemetry.diskReadBytesPerSec))", systemImage: "arrow.down.doc")
                Spacer()
                Label("写 \(TelemetryFormatting.bytesPerSecond(telemetry.diskWriteBytesPerSec))", systemImage: "arrow.up.doc")
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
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
    @ViewBuilder let content: Content

    var body: some View {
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
            }
            content
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: DeckBarTheme.cardCornerRadius, style: .continuous)
                .fill(DeckBarTheme.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DeckBarTheme.cardCornerRadius, style: .continuous)
                .strokeBorder(DeckBarTheme.cardStroke, lineWidth: 1)
        )
    }
}

private struct SensorStrip: View {
    let telemetry: SystemSnapshot

    var body: some View {
        HStack(spacing: 7) {
            SensorCapsule(
                title: "温度",
                value: TelemetryFormatting.temperature(telemetry.cpuTempCelsius),
                systemImage: "thermometer.medium",
                color: temperatureColor
            )
            SensorCapsule(
                title: "风扇",
                value: fanText,
                systemImage: "fan",
                color: telemetry.fanRpm.isEmpty ? .gray : DeckBarTheme.cyan
            )
            SensorCapsule(
                title: "功耗",
                value: TelemetryFormatting.power(telemetry.systemPowerWatts),
                systemImage: "bolt.fill",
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
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption2.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity)
        .background(DeckBarTheme.cardFill, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(DeckBarTheme.cardStroke, lineWidth: 0.8)
        )
    }
}
#endif
