#if os(macOS)
import DeckBarCore
import SwiftUI

struct SystemTabView: View {
    @ObservedObject var model: DeckBarAppModel

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                if let telemetry = model.state.telemetry {
                    MetricCard(title: "CPU", value: TelemetryFormatting.percent(telemetry.cpuTotal), systemImage: "cpu") {
                        SparklineView(values: model.cpuHistory, color: .accentColor)
                        HStack {
                            Text("性能核 \(optionalPercent(telemetry.cpuPerformanceCores))")
                            Spacer()
                            Text("能效核 \(optionalPercent(telemetry.cpuEfficiencyCores))")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        MetricCard(title: "内存", value: memoryValue(telemetry), systemImage: "memorychip") {
                            SparklineView(values: model.memoryHistory, color: .purple)
                            Text("压力 \(pressureLabel(telemetry.memoryPressure))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        MetricCard(title: "磁盘", value: TelemetryFormatting.byteCount(telemetry.diskFreeBytes), systemImage: "internaldrive") {
                            Text("读 \(TelemetryFormatting.bytesPerSecond(telemetry.diskReadBytesPerSec))")
                            Text("写 \(TelemetryFormatting.bytesPerSecond(telemetry.diskWriteBytesPerSec))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        MetricCard(title: "网络", value: "↓\(TelemetryFormatting.bytesPerSecond(telemetry.netDownBytesPerSec))", systemImage: "network") {
                            SparklineView(values: normalizedNetworkHistory, color: .green)
                            Text("↑\(TelemetryFormatting.bytesPerSecond(telemetry.netUpBytesPerSec))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        MetricCard(title: "传感器", value: TelemetryFormatting.temperature(telemetry.cpuTempCelsius), systemImage: "thermometer.medium") {
                            Text("功耗 \(TelemetryFormatting.power(telemetry.systemPowerWatts))")
                            Text(fanText(telemetry.fanRpm))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    ContentUnavailableView("正在采样", systemImage: "waveform.path.ecg", description: Text("第一份系统快照还没有准备好。"))
                }

                if let error = model.state.telemetryError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 8)
        }
    }

    private var normalizedNetworkHistory: [Double] {
        guard let maximum = model.networkDownHistory.max(), maximum > 0 else { return model.networkDownHistory.map { _ in 0 } }
        return model.networkDownHistory.map { $0 / maximum }
    }

    private func memoryValue(_ telemetry: SystemSnapshot) -> String {
        guard telemetry.memoryTotalBytes > 0 else { return "--" }
        return TelemetryFormatting.percent(Double(telemetry.memoryUsedBytes) / Double(telemetry.memoryTotalBytes))
    }

    private func optionalPercent(_ value: Double?) -> String {
        guard let value else { return "--" }
        return TelemetryFormatting.percent(value)
    }

    private func pressureLabel(_ pressure: MemoryPressureLevel) -> String {
        switch pressure {
        case .normal: "正常"
        case .warning: "偏高"
        case .critical: "严重"
        case .unknown: "未知"
        }
    }

    private func fanText(_ fanRPMs: [Int]) -> String {
        guard !fanRPMs.isEmpty else { return "风扇 --" }
        return "风扇 " + fanRPMs.map { "\($0) rpm" }.joined(separator: " / ")
    }
}

private struct MetricCard<Content: View>: View {
    let title: String
    let value: String
    let systemImage: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Label(title, systemImage: systemImage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(value)
                    .font(.headline.monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            content
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct SparklineView: View {
    let values: [Double]
    let color: Color

    var body: some View {
        GeometryReader { geometry in
            Path { path in
                guard values.count > 1 else { return }
                let maximum = max(values.max() ?? 1, 0.001)
                let width = geometry.size.width
                let height = geometry.size.height
                for (index, value) in values.enumerated() {
                    let x = width * CGFloat(index) / CGFloat(values.count - 1)
                    let normalized = min(1, max(0, value / maximum))
                    let y = height - CGFloat(normalized) * height
                    if index == 0 {
                        path.move(to: CGPoint(x: x, y: y))
                    } else {
                        path.addLine(to: CGPoint(x: x, y: y))
                    }
                }
            }
            .stroke(color, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        }
        .frame(height: 26)
        .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}
#endif
