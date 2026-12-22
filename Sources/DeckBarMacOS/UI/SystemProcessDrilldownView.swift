#if os(macOS)
import AppKit
import DeckBarCore
import SwiftUI

struct SystemProcessDrilldownView: View {
    let model: DeckBarAppModel
    let category: SystemMetricCategory
    let onBack: () -> Void
    let onSelectCategory: (SystemMetricCategory) -> Void

    /// Armed identity is `(pid, startAbsTime)`, never a bare PID: a
    /// reused PID (new instance) must not inherit the armed state.
    @State private var armedTerminationIdentity: (pid: Int32, startAbsTime: UInt64?)?
    @State private var isArmedRowInteracting = false
    @Namespace private var categoryAnimation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct ArmedDisarmTaskKey: Equatable {
        let pid: Int32?
        let startAbsTime: UInt64?
        let shouldAutoDisarm: Bool
    }

    private var shouldAutoDisarmArmedTermination: Bool {
        BannerAutoDismissPolicy.shouldAutoDisarmTermination(
            autoDismissEnabled: model.autoDismissBanners,
            isVoiceOverEnabled: model.isVoiceOverActive,
            isRowFocusedOrHovered: isArmedRowInteracting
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
                ProcessFeedbackPill(
                    banner: banner,
                    dismiss: {
                        controller.clearFeedback()
                    },
                    onInteractionChanged: { interacting in
                        controller.setFeedbackPaused(interacting)
                    }
                )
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
        .task(id: ArmedDisarmTaskKey(
            pid: armedTerminationIdentity?.pid,
            startAbsTime: armedTerminationIdentity?.startAbsTime,
            shouldAutoDisarm: shouldAutoDisarmArmedTermination
        )) {
            guard let armed = armedTerminationIdentity, shouldAutoDisarmArmedTermination else { return }
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled, shouldAutoDisarmArmedTermination else { return }
            if armedTerminationIdentity?.pid == armed.pid,
               armedTerminationIdentity?.startAbsTime == armed.startAbsTime {
                armedTerminationIdentity = nil
                isArmedRowInteracting = false
            }
        }
        // A re-sampled row with the same PID but a new startAbsTime is a
        // different instance: drop any armed state immediately.
        .onChange(of: rankedEntries) { _, newEntries in
            guard let armed = armedTerminationIdentity else { return }
            let stillSameInstance = newEntries.contains {
                $0.pid == armed.pid && $0.startAbsTime == armed.startAbsTime
            }
            if !stillSameInstance {
                disarmTermination()
            }
        }
        .onChange(of: category) { _, _ in
            disarmTermination()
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
                        let isRowArmed = armedTerminationIdentity?.pid == entry.pid
                            && armedTerminationIdentity?.startAbsTime == entry.startAbsTime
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
                            isArmed: isRowArmed,
                            isVoiceOverActive: model.isVoiceOverActive,
                            onArmTerminate: { armTermination(for: entry) },
                            onConfirmTerminate: {
                                disarmTermination()
                                controller.terminate(entry)
                            },
                            onArmedInteractionChanged: { interacting in
                                if isRowArmed {
                                    isArmedRowInteracting = interacting
                                }
                            }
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
        armedTerminationIdentity = (pid: entry.pid, startAbsTime: entry.startAbsTime)
        isArmedRowInteracting = false
    }

    private func disarmTermination() {
        armedTerminationIdentity = nil
        isArmedRowInteracting = false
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

private struct ProcessUsageRow: View {
    let entry: ProcessUsageEntry
    let category: SystemMetricCategory
    let tint: Color
    let icon: NSImage?
    let fraction: Double
    let canTerminate: Bool
    let isArmed: Bool
    let isVoiceOverActive: Bool
    let onArmTerminate: () -> Void
    let onConfirmTerminate: () -> Void
    let onArmedInteractionChanged: (Bool) -> Void

    @State private var isHovered = false
    @FocusState private var isTerminateButtonFocused: Bool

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

                    if canTerminate && (isHovered || isArmed || isTerminateButtonFocused || isVoiceOverActive) {
                        Button(isArmed ? "确认结束" : "结束") {
                            if isArmed {
                                onConfirmTerminate()
                            } else {
                                onArmTerminate()
                            }
                        }
                        .buttonStyle(DeckBarPressButtonStyle())
                        .focused($isTerminateButtonFocused)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(isArmed ? .white : .secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            isArmed ? DeckBarTheme.red : Color.primary.opacity(0.10),
                            in: Capsule()
                        )
                        .transition(.opacity.combined(with: .scale(scale: 0.94)))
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
                .fill(isHovered ? Color.primary.opacity(0.06) : Color.clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                isHovered = hovering
            }
            if isArmed {
                onArmedInteractionChanged(hovering || isTerminateButtonFocused)
            }
        }
        .onChange(of: isTerminateButtonFocused) { _, focused in
            if isArmed {
                onArmedInteractionChanged(isHovered || focused)
            }
        }
        .onChange(of: isArmed) { _, armed in
            if armed {
                onArmedInteractionChanged(isHovered || isTerminateButtonFocused)
            } else {
                onArmedInteractionChanged(false)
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
    let onInteractionChanged: (Bool) -> Void

    @State private var isHovered = false
    @FocusState private var isDismissFocused: Bool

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
            .focused($isDismissFocused)
            .accessibilityLabel("关闭进程提示")
            .help("关闭提示")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(color.opacity(0.22), lineWidth: 0.7)
        )
        .accessibilityElement(children: .contain)
        .onHover { hovering in
            isHovered = hovering
            onInteractionChanged(hovering || isDismissFocused)
        }
        .onChange(of: isDismissFocused) { _, focused in
            onInteractionChanged(isHovered || focused)
        }
        .onDisappear {
            onInteractionChanged(false)
        }
    }
}
#endif
