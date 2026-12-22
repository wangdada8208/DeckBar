#if os(macOS)
import AppKit
import DeckBarCore
import SwiftUI

struct OnboardingView: View {
    enum StepDirection: Equatable {
        case forward
        case backward

        static func between(from current: Int, to next: Int) -> StepDirection {
            next >= current ? .forward : .backward
        }

        var edges: (insertion: Edge, removal: Edge) {
            switch self {
            case .forward:
                return (.trailing, .leading)
            case .backward:
                return (.leading, .trailing)
            }
        }
    }

    let model: DeckBarAppModel
    let onFinished: () -> Void

    @State private var step = 0
    @State private var navigationDirection: StepDirection = .forward
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.bottom, 8)

            ZStack {
                if step == 0 {
                    welcomeStep
                        .transition(stepTransition)
                } else if step == 1 {
                    customizationStep
                        .transition(stepTransition)
                } else {
                    permissionStep
                        .transition(stepTransition)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            bottomBar
                .padding(.top, 10)
        }
    }

    private var stepTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        let edges = navigationDirection.edges
        return .asymmetric(
            insertion: .move(edge: edges.insertion).combined(with: .opacity),
            removal: .move(edge: edges.removal).combined(with: .opacity)
        )
    }

    private func navigate(to nextStep: Int) {
        let clamped = min(2, max(0, nextStep))
        guard clamped != step else { return }
        navigationDirection = StepDirection.between(from: step, to: clamped)
        withAnimation(DeckBarTheme.enterAnimation(reduceMotion: reduceMotion, spring: DeckBarTheme.spring)) {
            step = clamped
        }
    }

    private var topBar: some View {
        HStack {
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { index in
                    Capsule()
                        .fill(index == step ? DeckBarTheme.accent : Color.primary.opacity(0.16))
                        .frame(width: index == step ? 20 : 7, height: 7)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: step)

            Spacer()

            Button("跳过") {
                finish()
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .buttonStyle(.plain)
        }
        .frame(height: 24)
    }

    private var welcomeStep: some View {
        ScrollView {
            VStack(spacing: 15) {
                Spacer(minLength: 2)
                MenuBarHint()
                OnboardingAppIcon()

                VStack(spacing: 6) {
                    Text("欢迎使用 DeckBar")
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                    Text("显示器、外设、剪贴板、系统状态和 Agent 额度，都收进一个清爽的菜单栏控制中心。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(CapabilityTile.defaults, id: \.title) { tile in
                        tile
                    }
                }
                Spacer(minLength: 2)
            }
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
    }

    private var customizationStep: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DeckBarTheme.cardSpacing) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("先调成你喜欢的样子")
                        .font(.system(size: 21, weight: .bold, design: .rounded))
                    Text("这些设置以后随时可以在齿轮页里修改。")
                        .deckBarSecondaryCaption()
                }

                DeckBarCard {
                    HStack(spacing: 10) {
                        DeckBarIconBadge(systemImage: DeckBarSymbols.power, color: DeckBarTheme.green, size: 30)
                        DeckBarTextPair(title: "开机自动启动", detail: "登录 Mac 后自动常驻菜单栏。", prominent: true)
                        Spacer()
                        DeckBarSwitch(isOn: Binding(get: { model.launchAtLogin }, set: { model.toggleLaunchAtLogin($0) }))
                    }
                }

                DeckBarCard {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            DeckBarIconBadge(systemImage: DeckBarSymbols.appMenuBar, color: DeckBarTheme.accent, size: 30)
                            DeckBarTextPair(title: "菜单栏实时信息", detail: "选择要常驻显示的指标。", prominent: true)
                            Spacer()
                            DeckBarSwitch(isOn: Binding(get: { model.showsMenuBarSummary }, set: { model.setShowsMenuBarSummary($0) }))
                        }

                        Divider()
                            .opacity(0.35)

                        MenuBarMetricToggles(model: model)

                        menuBarPreview
                    }
                }
            }
            .padding(.vertical, 2)
        }
        .scrollIndicators(.hidden)
    }

    private var permissionStep: some View {
        ScrollView {
            VStack(spacing: 13) {
                Spacer(minLength: 5)
                VStack(spacing: 6) {
                    Image(systemName: DeckBarSymbols.verified)
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(DeckBarTheme.green)
                    Text("权限与小贴士")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                    Text("DeckBar 默认只做必要的事，并把敏感操作说清楚。")
                        .deckBarSecondaryCaption()
                        .multilineTextAlignment(.center)
                }

                VStack(spacing: 8) {
                    ForEach(PermissionRow.defaults, id: \.title) { row in
                        row
                    }
                }
                Spacer(minLength: 5)
            }
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
    }

    private var bottomBar: some View {
        HStack(spacing: 9) {
            if step > 0 {
                Button {
                    navigate(to: step - 1)
                } label: {
                    Text("上一步")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 35)
                        .background(Color.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)
                .transition(.opacity)
            }

            Button {
                if step < 2 {
                    navigate(to: step + 1)
                } else {
                    finish()
                }
            } label: {
                Text(step < 2 ? "下一步" : "开始使用")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 35)
                    .background(
                        LinearGradient(
                            colors: [DeckBarTheme.accent, DeckBarTheme.violet],
                            startPoint: .leading,
                            endPoint: .trailing
                        ),
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
        }
    }

    private var menuBarPreview: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("状态栏预览")
                .deckBarSecondaryCaption2()
            HStack {
                Image(systemName: DeckBarSymbols.appMenuBar)
                    .deckBarSecondaryCaption()
                Text(previewText)
                    .font(.caption.monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                Spacer()
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
    }

    private var previewText: String {
        let liveText = model.menuBarSummaryText(for: model.showsMenuBarSummary ? model.enabledMenuBarMetrics : [], tracksTelemetry: true)
        if !liveText.isEmpty {
            return liveText
        }
        return Self.previewPlaceholder(for: model.showsMenuBarSummary ? model.enabledMenuBarMetrics : [])
    }

    static func previewPlaceholder(for metrics: Set<MenuBarMetric>) -> String {
        guard !metrics.isEmpty else { return "未选择常驻指标" }
        return MenuBarSummaryFormatter.text(
            input: .init(cpuFraction: 0.12, networkDownBytesPerSecond: 128_000,
                         memoryFraction: 0.46, temperatureCelsius: 52, quotaRemainingPercent: 86),
            enabledMetrics: metrics
        )
    }


    private func finish() {
        model.completeOnboarding()
        onFinished()
    }
}


private struct OnboardingAppIcon: View {
    var body: some View {
        DeckBarMiniBadge(size: 66)
    }
}

private struct MenuBarHint: View {
    var body: some View {
        VStack(spacing: 2) {
            Image(systemName: DeckBarSymbols.menuBarHintArrow)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(DeckBarTheme.accent)
            HStack(spacing: 5) {
                Spacer()
                Text("我常驻在右上角菜单栏")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                Image(systemName: DeckBarSymbols.appMenuBar)
                    .font(.caption)
                    .foregroundStyle(DeckBarTheme.accent)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .deckBarGlass(in: Capsule())
        }
    }
}

private struct CapabilityTile: View {
    let title: String
    let detail: String
    let systemImage: String
    let color: Color

    static let defaults = [
        CapabilityTile(title: "显示控制", detail: "亮度、音量、息屏", systemImage: DeckBarSymbols.display, color: DeckBarTheme.accent),
        CapabilityTile(title: "外设与接口", detail: "硬盘推出、蓝牙、滚轮", systemImage: DeckBarSymbols.ports, color: DeckBarTheme.violet),
        CapabilityTile(title: "轻量剪贴板", detail: "⌘⇧V 呼出、隐私过滤", systemImage: DeckBarSymbols.clipboard, color: DeckBarTheme.cyan),
        CapabilityTile(title: "系统与额度", detail: "性能遥测、Agent 余量", systemImage: DeckBarSymbols.quota, color: DeckBarTheme.amber)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            DeckBarIconBadge(systemImage: systemImage, color: color)
            Text(title)
                .font(.caption.weight(.bold))
            Text(detail)
                .deckBarSecondaryCaption2()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .deckBarGlass(in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct PermissionRow: View {
    let title: String
    let detail: String
    let systemImage: String
    let color: Color

    static let defaults = [
        PermissionRow(title: "亮度、音量和息屏", detail: "开箱即用。外接屏优先走硬件控制，不支持时才会用软件调光。", systemImage: DeckBarSymbols.brightness, color: DeckBarTheme.amber),
        PermissionRow(title: "合盖运行", detail: "需要安装并授权系统助手。低电量或过热时会自动解除保护。", systemImage: DeckBarSymbols.laptop, color: DeckBarTheme.violet),
        PermissionRow(title: "Agent 额度", detail: "只读取本地客户端公开显示的额度信息，不读取、不上传任何密钥。", systemImage: DeckBarSymbols.lock, color: DeckBarTheme.green)
    ]

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            DeckBarIconBadge(systemImage: systemImage, color: color, size: 29, iconSize: 13)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.weight(.bold))
                Text(detail)
                    .deckBarSecondaryCaption2()
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .deckBarGlass(in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
#endif
