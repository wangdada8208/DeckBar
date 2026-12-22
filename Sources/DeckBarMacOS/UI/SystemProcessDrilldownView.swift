#if os(macOS)
import AppKit
import DeckBarCore
import SwiftUI

struct ProcessTerminationIdentity: Equatable, Sendable {
    let pid: Int32
    let startAbsTime: UInt64?

    init(pid: Int32, startAbsTime: UInt64?) {
        self.pid = pid
        self.startAbsTime = startAbsTime
    }

    init(entry: ProcessUsageEntry) {
        self.pid = entry.pid
        self.startAbsTime = entry.startAbsTime
    }
}

struct ProcessTerminationArmingState: Equatable, Sendable {
    /// Armed identity is `(pid, startAbsTime)`, never a bare PID: a
    /// reused PID (new instance) must not inherit the armed state.
    private(set) var armedIdentity: ProcessTerminationIdentity?

    init(armedIdentity: ProcessTerminationIdentity? = nil) {
        self.armedIdentity = armedIdentity
    }

    func isArmed(for entry: ProcessUsageEntry) -> Bool {
        armedIdentity == ProcessTerminationIdentity(entry: entry)
    }

    mutating func arm(_ entry: ProcessUsageEntry) {
        armedIdentity = ProcessTerminationIdentity(entry: entry)
    }

    mutating func disarm() {
        armedIdentity = nil
    }

    mutating func confirm(_ entry: ProcessUsageEntry) -> Bool {
        guard isArmed(for: entry) else { return false }
        armedIdentity = nil
        return true
    }

    mutating func handleEscapeKey() -> Bool {
        guard armedIdentity != nil else { return false }
        armedIdentity = nil
        return true
    }

    mutating func handleCategoryChange() {
        armedIdentity = nil
    }

    /// A re-sampled row with the same PID but a new startAbsTime is a
    /// different instance: drop any armed state immediately.
    mutating func reconcile(entries: [ProcessUsageEntry]) {
        guard let armed = armedIdentity else { return }
        let stillSameInstance = entries.contains {
            ProcessTerminationIdentity(entry: $0) == armed
        }
        if !stillSameInstance {
            armedIdentity = nil
        }
    }
}

struct SystemProcessDrilldownView: View {
    let model: DeckBarAppModel
    let category: SystemMetricCategory
    let onBack: () -> Void
    let onSelectCategory: (SystemMetricCategory) -> Void

    @State private var terminationState: ProcessTerminationArmingState
    @Namespace private var categoryAnimation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        model: DeckBarAppModel,
        category: SystemMetricCategory,
        initialArmedTermination: ProcessTerminationIdentity? = nil,
        onBack: @escaping () -> Void,
        onSelectCategory: @escaping (SystemMetricCategory) -> Void
    ) {
        self.model = model
        self.category = category
        self.onBack = onBack
        self.onSelectCategory = onSelectCategory
        self._terminationState = State(
            initialValue: ProcessTerminationArmingState(armedIdentity: initialArmedTermination)
        )
    }

    private var controller: SystemProcessDrilldownController {
        model.processDrilldown
    }

    private var rankedEntries: [ProcessUsageEntry] {
        controller.rankedEntries(for: category)
    }

    private var tint: Color {
        categoryTint(category)
    }

    var body: some View {
        VStack(spacing: DeckBarTheme.cardSpacing) {
            header
                .fixedSize(horizontal: false, vertical: true)

            CategorySwitcherBar(
                selection: category,
                namespaceID: categoryAnimation,
                onSelect: { next in
                    disarmTermination()
                    onSelectCategory(next)
                }
            )
            .fixedSize(horizontal: false, vertical: true)

            if let banner = controller.feedbackBanner {
                ProcessFeedbackPill(banner: banner) {
                    controller.clearFeedback()
                }
                .fixedSize(horizontal: false, vertical: true)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            contentArea
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            if controller.snapshot.isPartialVisibility {
                Text("仅统计当前可读取的进程")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary.opacity(0.85))
                    .lineLimit(1)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .animation(reduceMotion ? nil : DeckBarTheme.quickSpring, value: controller.feedbackBanner)
        .onKeyPress(.escape) {
            guard terminationState.handleEscapeKey() else {
                return .ignored
            }
            return .handled
        }
        // A re-sampled row with the same PID but a new startAbsTime is a
        // different instance: drop any armed state immediately.
        .onChange(of: rankedEntries) { _, newEntries in
            terminationState.reconcile(entries: newEntries)
        }
        .onChange(of: category) { _, _ in
            terminationState.handleCategoryChange()
        }
        .onDisappear {
            disarmTermination()
        }
    }

    private var header: some View {
        HStack(spacing: 7) {
            Button(action: onBack) {
                HStack(spacing: 4) {
                    Image(systemName: DeckBarSymbols.back)
                        .font(.system(size: 10, weight: .bold))
                    Text("返回")
                        .font(.caption.weight(.semibold))
                }
                .fixedSize()
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .contentShape(Capsule())
                .deckBarGlass(in: Capsule(), interactive: true)
            }
            .buttonStyle(DeckBarPressButtonStyle())

            HStack(spacing: 6) {
                Text(category.detailTitle)
                    .font(.subheadline.weight(.bold))
                    .lineLimit(1)
                    .fixedSize()
                if let summary = summaryBadgeText {
                    DeckBarPill(text: summary, color: tint)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
            }

            Spacer(minLength: 4)

            DeckBarGlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    DeckBarIconButton(
                        systemImage: DeckBarSymbols.refresh,
                        nativeGlass: true,
                        helpText: "立即刷新"
                    ) {
                        controller.refreshNow()
                    }
                    DeckBarIconButton(
                        systemImage: DeckBarSymbols.waveform,
                        nativeGlass: true,
                        helpText: "打开活动监视器"
                    ) {
                        controller.openActivityMonitor()
                    }
                }
            }
        }
        .frame(height: 30)
    }

    @ViewBuilder
    private var contentArea: some View {
        let entries = rankedEntries
        // Precompute the bar maximum once per render instead of every
        // row rescanning the ranking (O(n^2) -> O(n)).
        let maxValue = ProcessMetricsCalculator.maxPrimaryValue(in: entries, category: category)
        if !entries.isEmpty {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(entries) { entry in
                        ProcessUsageRow(
                            entry: entry,
                            category: category,
                            tint: tint,
                            icon: controller.icon(for: entry.pid),
                            fraction: ProcessMetricsCalculator.relativeBarFraction(
                                for: entry,
                                maxValue: maxValue,
                                category: category
                            ),
                            canTerminate: controller.canTerminate(entry),
                            isArmed: terminationState.isArmed(for: entry),
                            onArmTerminate: { armTermination(for: entry) },
                            onConfirmTerminate: {
                                guard terminationState.confirm(entry) else { return }
                                controller.terminate(entry)
                            },
                            onCancelTerminate: { disarmTermination() }
                        )
                    }
                }
                .padding(6)
            }
            .scrollIndicators(.hidden)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .deckBarGlass(in: RoundedRectangle(cornerRadius: DeckBarTheme.cardCornerRadius, style: .continuous))
        } else if category == .network {
            switch controller.snapshot.networkStatus {
            case .unavailable(let reason):
                EmptyStateCard(
                    title: "实时网速暂不可用",
                    message: reason,
                    systemImage: category.symbolName,
                    buttonTitle: "重试"
                ) {
                    controller.refreshNow()
                }
            case .idle, .sampling:
                ProcessSamplingCard(message: category.samplingMessage, tint: tint)
            case .ready:
                EmptyStateCard(
                    title: category.emptyStateTitle,
                    message: category.emptyStateMessage,
                    systemImage: category.symbolName
                )
            }
        } else if category != .memory && !controller.snapshot.hasRateBaseline {
            ProcessSamplingCard(message: category.samplingMessage, tint: tint)
        } else {
            EmptyStateCard(
                title: category.emptyStateTitle,
                message: category.emptyStateMessage,
                systemImage: category.symbolName
            )
        }
    }

    private var summaryBadgeText: String? {
        guard let telemetry = model.telemetry.snapshot else { return nil }
        switch category {
        case .cpu:
            return TelemetryFormatting.percent(telemetry.cpuTotal)
        case .network:
            return "↓ \(TelemetryFormatting.bytesPerSecond(telemetry.netDownBytesPerSec))"
        case .memory:
            return TelemetryFormatting.byteCount(telemetry.memoryUsedBytes)
        case .disk:
            let read = TelemetryFormatting.bytesPerSecond(telemetry.diskReadBytesPerSec)
            let write = TelemetryFormatting.bytesPerSecond(telemetry.diskWriteBytesPerSec)
            return "读 \(read) · 写 \(write)"
        }
    }

    private func categoryTint(_ category: SystemMetricCategory) -> Color {
        switch category {
        case .cpu: DeckBarTheme.accent
        case .network: DeckBarTheme.green
        case .memory: DeckBarTheme.violet
        case .disk: DeckBarTheme.amber
        }
    }

    private func armTermination(for entry: ProcessUsageEntry) {
        terminationState.arm(entry)
    }

    private func disarmTermination() {
        terminationState.disarm()
    }
}

private struct CategorySwitcherBar: View {
    let selection: SystemMetricCategory
    let namespaceID: Namespace.ID
    let onSelect: (SystemMetricCategory) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(SystemMetricCategory.allCases) { category in
                let isSelected = selection == category
                Button {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.88)) {
                        onSelect(category)
                    }
                } label: {
                    ZStack {
                        if isSelected {
                            Capsule()
                                .fill(Color.primary.opacity(0.14))
                                .overlay(
                                    Capsule()
                                        .strokeBorder(
                                            LinearGradient(
                                                colors: [.white.opacity(0.30), .white.opacity(0.07)],
                                                startPoint: .top,
                                                endPoint: .bottom
                                            ),
                                            lineWidth: 0.8
                                        )
                                )
                                .deckBarNativeGlass(in: Capsule(), tint: categoryTint(category).opacity(0.35))
                                .matchedGeometryEffect(id: "selected-process-category", in: namespaceID)
                        }
                        HStack(spacing: 4) {
                            Image(systemName: category.symbolName)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(isSelected ? categoryTint(category) : .secondary)
                            Text(category.shortTitle)
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.64))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 5)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Capsule())
                }
                .buttonStyle(DeckBarPressButtonStyle())
            }
        }
        .padding(3)
        .deckBarGlass(in: Capsule())
        .frame(height: 30)
    }

    private func categoryTint(_ category: SystemMetricCategory) -> Color {
        switch category {
        case .cpu: DeckBarTheme.accent
        case .network: DeckBarTheme.green
        case .memory: DeckBarTheme.violet
        case .disk: DeckBarTheme.amber
        }
    }
}

struct ProcessUsageRow: View {
    private enum ControlFocus: Hashable {
        case terminate
        case cancel
    }

    let entry: ProcessUsageEntry
    let category: SystemMetricCategory
    let tint: Color
    let icon: NSImage?
    let fraction: Double
    let canTerminate: Bool
    let isArmed: Bool
    let onArmTerminate: () -> Void
    let onConfirmTerminate: () -> Void
    let onCancelTerminate: () -> Void

    @State private var isHovered = false
    @FocusState private var focusedControl: ControlFocus?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isControlFocused: Bool {
        focusedControl != nil
    }

    private var isActionProminent: Bool {
        isHovered || isArmed || isControlFocused
    }

    nonisolated static func terminateAccessibilityLabel(for entry: ProcessUsageEntry, isArmed: Bool) -> String {
        isArmed ? "确认结束进程 \(entry.name)" : "结束进程 \(entry.name)"
    }

    nonisolated static func cancelAccessibilityLabel(for entry: ProcessUsageEntry) -> String {
        "取消结束进程 \(entry.name)"
    }

    var body: some View {
        HStack(spacing: 8) {
            processIcon

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(entry.name)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 4)

                    if canTerminate {
                        HStack(spacing: 4) {
                            if isArmed {
                                Button("取消") {
                                    onCancelTerminate()
                                }
                                .buttonStyle(DeckBarPressButtonStyle())
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(
                                    focusedControl == .cancel || isHovered
                                        ? Color.primary.opacity(0.88)
                                        : Color.secondary
                                )
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: true)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    Color.primary.opacity(focusedControl == .cancel || isHovered ? 0.14 : 0.08),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule()
                                        .strokeBorder(
                                            DeckBarTheme.accent.opacity(focusedControl == .cancel ? 0.9 : 0),
                                            lineWidth: 1.5
                                        )
                                )
                                .focused($focusedControl, equals: .cancel)
                                .accessibilityLabel(Self.cancelAccessibilityLabel(for: entry))
                            }

                            Button(isArmed ? "确认结束" : "结束") {
                                if isArmed {
                                    onConfirmTerminate()
                                } else {
                                    onArmTerminate()
                                }
                            }
                            .buttonStyle(DeckBarPressButtonStyle())
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(
                                isArmed
                                    ? Color.white
                                    : (isActionProminent ? Color.primary.opacity(0.86) : Color.secondary.opacity(0.68))
                            )
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: true)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                isArmed
                                    ? DeckBarTheme.red
                                    : Color.primary.opacity(isActionProminent ? 0.12 : 0.05),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule()
                                    .strokeBorder(
                                        DeckBarTheme.accent.opacity(focusedControl == .terminate ? 0.9 : 0),
                                        lineWidth: 1.5
                                    )
                            )
                            .focused($focusedControl, equals: .terminate)
                            .accessibilityLabel(Self.terminateAccessibilityLabel(for: entry, isArmed: isArmed))
                        }
                    }

                    Text(ProcessMetricFormatter.metricValue(for: entry, category: category))
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.primary.opacity(0.88))
                        .lineLimit(1)
                        .layoutPriority(1)
                }

                GeometryReader { geometry in
                    let fillWidth = max(2, geometry.size.width * CGFloat(min(1, max(0, fraction))))
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.08))
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [tint.opacity(0.32), tint.opacity(0.68)],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: fillWidth)
                    }
                }
                .frame(height: 3)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isActionProminent ? Color.primary.opacity(0.06) : Color.clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
    }

    @ViewBuilder
    private var processIcon: some View {
        if let icon {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(1, contentMode: .fit)
                .frame(width: 20, height: 20)
                .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
        } else {
            Image(systemName: DeckBarSymbols.processFallback)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
    }
}

private struct ProcessSamplingCard: View {
    let message: String
    let tint: Color

    var body: some View {
        DeckBarCard {
            VStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                    .tint(tint)
                Text(message)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
        }
    }
}

private struct ProcessFeedbackPill: View {
    let banner: SystemProcessDrilldownController.FeedbackBanner
    let dismiss: () -> Void

    var body: some View {
        let color = banner.isError ? DeckBarTheme.amber : DeckBarTheme.green
        HStack(spacing: 6) {
            Image(systemName: banner.isError ? DeckBarSymbols.warning : DeckBarSymbols.checkmarkCircle)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(color)
            Text(banner.message)
                .font(.caption2.weight(.medium))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            Button(action: dismiss) {
                Image(systemName: DeckBarSymbols.close)
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 16)
                    .background(Color.primary.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(color.opacity(0.22), lineWidth: 0.7)
        )
    }
}
#endif
