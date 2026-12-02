#if os(macOS)
import AppKit
import DeckBarCore
import SwiftUI

private enum DeckBarSurface: Equatable {
    case main
    case settings
    case onboarding
}

private enum DeckBarTab: CaseIterable, Hashable {
    case display
    case system
    case ports
    case quota

    var title: String {
        switch self {
        case .display: "显示"
        case .system: "系统"
        case .ports: "接口"
        case .quota: "额度"
        }
    }

    var systemImage: String {
        switch self {
        case .display: "display"
        case .system: "cpu"
        case .ports: "cable.connector"
        case .quota: "brain.head.profile"
        }
    }
}

struct DeckBarPopoverView: View {
    @ObservedObject var model: DeckBarAppModel
    @State private var selectedTab: DeckBarTab = .display
    @State private var surface: DeckBarSurface = .main
    @Namespace private var tabSelectionAnimation

    var body: some View {
        ZStack {
            VisualEffectBackground(material: .popover)

            switch surface {
            case .onboarding:
                OnboardingView(model: model) {
                    withAnimation(.easeInOut(duration: 0.22)) {
                        surface = .main
                    }
                }
                .padding(DeckBarTheme.outerPadding)
                .transition(.opacity.combined(with: .scale(scale: 0.98)))
            case .settings:
                SettingsView(
                    model: model,
                    onBack: {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            surface = .main
                        }
                    },
                    onShowOnboarding: {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            surface = .onboarding
                        }
                    }
                )
                .padding(DeckBarTheme.outerPadding)
                .transition(.opacity.combined(with: .move(edge: .trailing)))
            case .main:
                mainSurface
                    .padding(DeckBarTheme.outerPadding)
                    .transition(.opacity)
            }

            if let errorMessage = model.errorMessage {
                VStack {
                    Spacer()
                    ErrorToast(message: errorMessage) {
                        model.clearError()
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(width: DeckBarTheme.windowWidth, height: DeckBarTheme.windowHeight)
        .animation(.easeInOut(duration: 0.2), value: surface)
        .animation(.easeInOut(duration: 0.2), value: model.errorMessage)
        .onAppear {
            if !model.hasCompletedOnboarding {
                surface = .onboarding
            }
        }
    }

    private var mainSurface: some View {
        VStack(spacing: DeckBarTheme.cardSpacing) {
            HeaderView(
                model: model,
                onShowOnboarding: {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        surface = .onboarding
                    }
                },
                onShowSettings: {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        surface = .settings
                    }
                }
            )

            if model.shouldShowUpdateBanner {
                UpdateBannerView(model: model)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            QuickActionsRow(model: model)

            SegmentedTabBar(selection: $selectedTab, namespaceID: tabSelectionAnimation)

            Group {
                switch selectedTab {
                case .display:
                    DisplayTabView(model: model)
                case .system:
                    SystemTabView(model: model)
                case .ports:
                    UsbCPortsTabView(model: model)
                case .quota:
                    AgentQuotaTabView(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
    }
}

private struct HeaderView: View {
    @ObservedObject var model: DeckBarAppModel
    let onShowOnboarding: () -> Void
    let onShowSettings: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            DeckBarMiniBadge()
            Text("DeckBar")
                .font(.system(size: 15, weight: .bold, design: .rounded))
            if let battery = model.state.batteryStatus {
                BatteryCapsule(battery: battery)
            }
            Spacer()
            DeckBarIconButton(systemImage: "questionmark.circle", helpText: "使用引导", action: onShowOnboarding)
            DeckBarIconButton(systemImage: "gearshape", helpText: "设置", action: onShowSettings)
            DeckBarIconButton(systemImage: "power", helpText: "退出 DeckBar") {
                NSApp.terminate(nil)
            }
        }
        .frame(height: 30)
    }
}

private struct BatteryCapsule: View {
    let battery: BatteryStatus

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: battery.isCharging ? "bolt.fill" : batterySymbolName)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(battery.isCharging ? DeckBarTheme.green : .secondary)
            if let percentage = battery.percentage {
                Text("\(percentage.value)%")
                    .font(.caption2.weight(.semibold).monospacedDigit())
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(DeckBarTheme.quietFill, in: Capsule())
    }

    private var batterySymbolName: String {
        guard let value = battery.percentage?.value else { return "battery.25" }
        if value >= 75 { return "battery.100" }
        if value >= 50 { return "battery.75" }
        if value >= 25 { return "battery.50" }
        return "battery.25"
    }
}

private struct UpdateBannerView: View {
    @ObservedObject var model: DeckBarAppModel

    var body: some View {
        Group {
            if case .available(let update) = model.updateState {
                availableBanner(update)
            } else if case .downloading(_, let progress) = model.updateState {
                progressBanner(
                    title: "正在下载 \(Int((progress * 100).rounded()))%",
                    systemImage: "arrow.down.circle.fill",
                    progress: progress
                )
            } else if case .verifying = model.updateState {
                progressBanner(
                    title: "正在校验文件完整性…",
                    systemImage: "checkmark.shield.fill",
                    progress: nil
                )
            } else if case .installing = model.updateState {
                progressBanner(
                    title: "正在安装并重启…",
                    systemImage: "arrow.triangle.2.circlepath.circle.fill",
                    progress: nil
                )
            }
        }
    }

    private func availableBanner(_ update: AvailableUpdate) -> some View {
        HStack(spacing: 9) {
            Image(systemName: "sparkles")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(DeckBarTheme.accent)
                .frame(width: 27, height: 27)
                .background(DeckBarTheme.accent.opacity(0.15), in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text("发现新版本 v\(update.version)")
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
                Text("更新后会自动校验并重启")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button("一键更新") {
                model.installAvailableUpdate()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .tint(DeckBarTheme.accent)

            Button(action: { model.dismissUpdateBanner() }) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 19, height: 19)
                    .background(Color.primary.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .help("暂时隐藏此版本提示")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 17, style: .continuous)
                .strokeBorder(DeckBarTheme.accent.opacity(0.22), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.12), radius: 9, x: 0, y: 3)
    }

    private func progressBanner(title: String, systemImage: String, progress: Double?) -> some View {
        HStack(spacing: 9) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(DeckBarTheme.green)
                .frame(width: 27, height: 27)
                .background(DeckBarTheme.green.opacity(0.15), in: Circle())

            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
                if let progress {
                    ProgressView(value: min(1, max(0, progress)))
                        .progressViewStyle(.linear)
                        .tint(DeckBarTheme.accent)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(DeckBarTheme.accent)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 17, style: .continuous)
                .strokeBorder(DeckBarTheme.green.opacity(0.2), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.12), radius: 9, x: 0, y: 3)
    }
}

private struct QuickActionsRow: View {
    @ObservedObject var model: DeckBarAppModel

    var body: some View {
        HStack(spacing: 8) {
            Button {
                model.sleepDisplaysKeepingSystemAwake()
            } label: {
                QuickActionTileContent(
                    title: "一键息屏",
                    subtitle: "熄屏不停机",
                    systemImage: "display.slash",
                    tint: DeckBarTheme.cyan,
                    isActive: false
                )
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .help("熄灭屏幕，同时保持系统继续运行")

            Menu {
                Button("关闭") { model.setKeepAwakeOff() }
                Divider()
                Button("15 分钟") { model.setKeepAwakeMinutes(15) }
                Button("1 小时") { model.setKeepAwakeMinutes(60) }
                Button("4 小时") { model.setKeepAwakeMinutes(240) }
                Button("永久") { model.setKeepAwakeIndefinite() }
                Divider()
                Button("电量高于 20%") { model.setKeepAwakeUntilBatteryBelow(20) }
            } label: {
                QuickActionTileContent(
                    title: "永不休眠",
                    subtitle: keepAwakeSubtitle,
                    systemImage: keepAwakeIsOff ? "moon.zzz" : "bolt.fill",
                    tint: DeckBarTheme.amber,
                    isActive: !keepAwakeIsOff
                )
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(maxWidth: .infinity)
            .help("当前：\(model.keepAwakeDescription)")

            Button {
                model.toggleClamshell(enabled: !model.state.clamshellRequested)
            } label: {
                QuickActionTileContent(
                    title: "合盖运行",
                    subtitle: clamshellSubtitle,
                    systemImage: model.state.clamshellArmed ? "laptopcomputer.slash" : "laptopcomputer",
                    tint: DeckBarTheme.violet,
                    isActive: model.state.clamshellArmed || model.state.clamshellRequested
                )
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .help(model.state.clamshellSafetyExplanation ?? "合盖运行需要安装并授权系统助手；低电量或过热时会自动保护。")
        }
        .frame(height: 64)
    }

    private var keepAwakeIsOff: Bool {
        if case .off = model.state.powerKeep.preventIdleSleep {
            return true
        }
        return false
    }

    private var keepAwakeSubtitle: String {
        switch model.state.powerKeep.preventIdleSleep {
        case .off:
            return "已关闭"
        case .indefinite:
            return "已开启 · 永久"
        case .timed(let until):
            let minutes = max(0, Int((until.timeIntervalSinceNow / 60).rounded(.up)))
            if minutes >= 60 {
                let hours = minutes / 60
                let remainder = minutes % 60
                if remainder == 0 {
                    return "已开启 · \(hours) 小时"
                }
                return "已开启 · \(hours) 小时 \(remainder) 分"
            }
            return "已开启 · \(minutes) 分钟"
        case .untilBatteryBelow(let percent):
            return "已开启 · 电量高于 \(percent.value)%"
        }
    }

    private var clamshellSubtitle: String {
        if model.state.clamshellArmed {
            return "运行中"
        }
        if model.state.clamshellRequested {
            return "正在启用"
        }
        switch model.state.clamshellHelperStatus {
        case .notInstalled, .needsApproval:
            return "需授权助手"
        case .unavailable:
            return "不可用"
        case .ready, .none:
            return "已关闭"
        }
    }
}

private struct QuickActionTileContent: View {
    let title: String
    let subtitle: String
    let systemImage: String
    let tint: Color
    let isActive: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(isActive ? .white : tint)
                .frame(width: 28, height: 28)
                .background(
                    Circle()
                        .fill(isActive ? tint : tint.opacity(0.18))
                )
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: DeckBarTheme.tileCornerRadius, style: .continuous)
                .fill(isActive ? tint.opacity(0.20) : DeckBarTheme.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DeckBarTheme.tileCornerRadius, style: .continuous)
                .strokeBorder(isActive ? tint.opacity(0.33) : DeckBarTheme.cardStroke, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: DeckBarTheme.tileCornerRadius, style: .continuous))
    }
}

private struct SegmentedTabBar: View {
    @Binding var selection: DeckBarTab
    let namespaceID: Namespace.ID

    var body: some View {
        HStack(spacing: 3) {
            ForEach(DeckBarTab.allCases, id: \.self) { tab in
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        selection = tab
                    }
                } label: {
                    ZStack {
                        if selection == tab {
                            Capsule()
                                .fill(Color.primary.opacity(0.14))
                                .matchedGeometryEffect(id: "selected-tab", in: namespaceID)
                        }
                        HStack(spacing: 5) {
                            Image(systemName: tab.systemImage)
                                .font(.system(size: 11, weight: .semibold))
                            Text(tab.title)
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(selection == tab ? .primary : .secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Color.primary.opacity(0.075), in: Capsule())
        .frame(height: 32)
    }
}

private struct ErrorToast: View {
    let message: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(DeckBarTheme.amber)
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .background(Color.primary.opacity(0.09), in: Circle())
            }
            .buttonStyle(.plain)
            .help("关闭提示")
        }
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.11), lineWidth: 0.8)
        )
        .shadow(color: .black.opacity(0.18), radius: 12, x: 0, y: 5)
    }
}
#endif
