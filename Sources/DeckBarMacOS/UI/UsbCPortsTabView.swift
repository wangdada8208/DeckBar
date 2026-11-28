#if os(macOS)
import SwiftUI
import Combine
import DeckBarCore

public final class UsbCPortsViewModel: ObservableObject, @unchecked Sendable {
    @Published public private(set) var ports: [UsbCPortStatus] = []
    @Published public private(set) var errorDescription: String?

    private let service: UsbCInspectorService
    private var observationTask: Task<Void, Never>?

    public init(service: UsbCInspectorService) {
        self.service = service
    }

    public convenience init() {
        self.init(service: UsbCInspectorService(backend: MacUsbCBackend()))
    }

    deinit {
        observationTask?.cancel()
    }

    public func start() {
        guard observationTask == nil else { return }
        observationTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await statuses in self.service.observe() {
                    if Task.isCancelled { break }
                    await MainActor.run {
                        self.ports = statuses
                        self.errorDescription = nil
                    }
                }
            } catch {
                await MainActor.run {
                    self.errorDescription = error.localizedDescription
                }
            }
        }
    }

    public func stop() {
        observationTask?.cancel()
        observationTask = nil
    }
}

public struct UsbCPortsTabView: View {
    @ObservedObject private var model: UsbCPortsViewModel

    public init(model: UsbCPortsViewModel) {
        _model = ObservedObject(wrappedValue: model)
    }

    public init() {
        self.init(model: UsbCPortsViewModel())
    }

    public var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                honestyBanner
                if let errorDescription = model.errorDescription {
                    errorBanner(errorDescription)
                }
                if model.ports.isEmpty {
                    emptyState
                } else {
                    ForEach(model.ports) { port in
                        UsbCPortCardView(port: port)
                    }
                }
            }
            .padding(12)
        }
        .frame(width: 380)
        .background(.regularMaterial)
        .onAppear {
            model.start()
        }
        .onDisappear {
            model.stop()
        }
    }

    private var honestyBanner: some View {
        Label("仅显示已连接设备的当前协商规格，不推断线材未触发档位的标称上限。", systemImage: "info.circle")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func errorBanner(_ message: String) -> some View {
        Label("接口信息暂时不可用：\(message)", systemImage: "exclamationmark.triangle")
            .font(.caption)
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("正在读取接口信息", systemImage: "cable.connector")
                .font(.headline)
            Text("如果没有接入设备，空接口也会按物理口列出；不会编造线材或设备规格。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct UsbCPortCardView: View {
    let port: UsbCPortStatus

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(portTitle)
                        .font(.headline)
                    Text(port.connectedDeviceName ?? "未连接设备")
                        .font(.subheadline)
                        .foregroundStyle(port.connectedDeviceName == nil ? .secondary : .primary)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                protocolBadge
            }

            if let warning = port.bottleneckWarning {
                warningBanner(warning)
            }

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
                GridRow {
                    metricLabel("协商速率")
                    metricValue(UsbCSpeedParser.displaySpeed(port.negotiatedSpeedMbps) ?? "未报告")
                }
                GridRow {
                    metricLabel("PD 供电")
                    metricValue(powerText)
                }
                GridRow {
                    metricLabel("视频通道")
                    metricValue(port.dpAltModeActive ? "DP Alt Mode 已启用" : "未启用或未报告")
                }
            }

            if let powerSummary = powerSummary {
                Text(powerSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var portTitle: String {
        if port.id.hasPrefix("port-"), let number = Int(port.id.dropFirst(5)) {
            return "USB-C / 雷雳接口 \(number)"
        }
        return "USB-C / 雷雳接口 \(port.id)"
    }

    private var protocolBadge: some View {
        Text(port.linkProtocol)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.accentColor.opacity(0.14), in: Capsule())
            .foregroundStyle(Color.accentColor)
            .lineLimit(1)
    }

    private func warningBanner(_ warning: String) -> some View {
        let isCritical = warning.contains("480 Mbps")
        return Label(warning, systemImage: "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundStyle(isCritical ? Color.red : Color.orange)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background((isCritical ? Color.red : Color.orange).opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .fixedSize(horizontal: false, vertical: true)
    }

    private var powerText: String {
        guard let watts = port.pdPowerWatts else { return "未报告" }
        return "\(UsbCSpeedParser.formatNumber(watts))W"
    }

    private var powerSummary: String? {
        UsbCBottleneckAnalyzer.powerDeliverySummary(
            voltageVolts: port.pdVoltageVolts,
            currentAmps: port.pdCurrentAmps,
            watts: port.pdPowerWatts
        )
    }

    private func metricLabel(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private func metricValue(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.medium))
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif
