#if os(macOS)
import AppKit
import DeckBarCore
import SwiftUI

struct OnboardingView: View {
    let model: DeckBarAppModel
    let onFinished: () -> Void

    @State private var step: Int

    init(model: DeckBarAppModel, initialStep: Int = 0, onFinished: @escaping () -> Void) {
        self.model = model
        self.onFinished = onFinished
        _step = State(initialValue: initialStep)
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.bottom, 8)

            Group {
                if step == 0 {
                    welcomeStep
                } else if step == 1 {
                    customizationStep
                } else {
                    permissionStep
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            bottomBar
                .padding(.top, 10)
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
            .animation(.easeInOut(duration: 0.18), value: step)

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
            VStack(spacing: 11) {
                VStack(spacing: 5) {
                    Image(systemName: DeckBarSymbols.verified)
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(DeckBarTheme.green)
                    Text("权限与小贴士")
                        .font(.system(size: 21, weight: .bold, design: .rounded))
                    Text("核心显示控制开箱即用，以下增强权限均为可选，随时可跳过或稍后开启。")
                        .deckBarSecondaryCaption()
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(spacing: 8) {
                    displayControlPermissionRow
                    accessibilityPermissionRow
                    clamshellHelperPermissionRow
                    notificationPermissionRow
                }
            }
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .onAppear {
            model.setOnboardingPermissionsActive(true)
        }
        .onDisappear {
            model.setOnboardingPermissionsActive(false)
        }
    }

    private var displayControlPermissionRow: some View {
        OnboardingPermissionRow(
            title: "亮度、音量和息屏",
            detail: "开箱即用，无需额外权限。外接屏优先走硬件控制，不支持时自动软件调光。",
            systemImage: DeckBarSymbols.brightness,
            color: DeckBarTheme.amber,
            badgeText: "已就绪",
            badgeSystemImage: DeckBarSymbols.checkmarkCircle,
            badgeColor: DeckBarTheme.green,
            isOptional: false
        ) {
            EmptyView()
        }
    }

    private var accessibilityPermissionRow: some View {
        let trusted = model.isAccessibilityTrusted
        return OnboardingPermissionRow(
            title: "辅助功能",
            detail: "用于剪贴板点选自动粘贴和外接鼠标丝滑滚轮。",
            systemImage: DeckBarSymbols.accessibility,
            color: trusted ? DeckBarTheme.green : DeckBarTheme.accent,
            badgeText: trusted ? "已授权" : "未授权",
            badgeSystemImage: trusted ? DeckBarSymbols.checkmarkCircle : nil,
            badgeColor: trusted ? DeckBarTheme.green : DeckBarTheme.amber,
            isOptional: true
        ) {
            if !trusted {
                HStack(spacing: 6) {
                    Button("请求授权") {
                        _ = model.requestAccessibilityPermission()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    .tint(DeckBarTheme.accent)

                    Button("系统设置") {
                        model.openAccessibilitySettings()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
        }
    }

    private var clamshellHelperPermissionRow: some View {
        let status = model.clamshellHelperStatus
        let isReady = status == .ready
        return OnboardingPermissionRow(
            title: "合盖运行助手",
            detail: clamshellHelperDetail(for: status),
            systemImage: DeckBarSymbols.laptop,
            color: isReady ? DeckBarTheme.green : DeckBarTheme.violet,
            badgeText: clamshellHelperBadgeText(for: status),
            badgeSystemImage: isReady ? DeckBarSymbols.checkmarkCircle : nil,
            badgeColor: clamshellHelperBadgeColor(for: status),
            isOptional: true
        ) {
            switch status {
            case .ready:
                EmptyView()
            case .needsApproval:
                HStack(spacing: 6) {
                    Button("登录项设置") {
                        model.openLoginItemsSettings()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    .tint(DeckBarTheme.violet)

                    Button("重新检测") {
                        model.retryClamshellHelperDetection()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            case .unavailable:
                HStack(spacing: 6) {
                    Button("重试检测") {
                        model.retryClamshellHelperDetection()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    .tint(DeckBarTheme.violet)

                    Button("登录项") {
                        model.openLoginItemsSettings()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            case .notInstalled, .none:
                HStack(spacing: 6) {
                    Button("安装助手") {
                        model.installClamshellHelper()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    .tint(DeckBarTheme.violet)

                    Button("登录项") {
                        model.openLoginItemsSettings()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    Button("重新检测") {
                        model.retryClamshellHelperDetection()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
        }
    }

    private var notificationPermissionRow: some View {
        let status = model.notificationAuthorizationStatus
        let isAuthorized = status == .authorized
        return OnboardingPermissionRow(
            title: "额度通知",
            detail: notificationDetail(for: status),
            systemImage: DeckBarSymbols.bell,
            color: isAuthorized ? DeckBarTheme.green : DeckBarTheme.cyan,
            badgeText: notificationBadgeText(for: status),
            badgeSystemImage: isAuthorized ? DeckBarSymbols.checkmarkCircle : nil,
            badgeColor: notificationBadgeColor(for: status),
            isOptional: true
        ) {
            switch status {
            case .authorized:
                EmptyView()
            case .notDetermined:
                HStack(spacing: 6) {
                    Button("开启通知") {
                        model.requestNotificationAuthorization()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    .tint(DeckBarTheme.cyan)
                }
            case .denied:
                HStack(spacing: 6) {
                    Button("通知设置") {
                        model.openNotificationSettings()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    .tint(DeckBarTheme.amber)

                    Button("重新检测") {
                        model.refreshNotificationAuthorizationStatus()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
        }
    }

    private func clamshellHelperBadgeText(for status: ClamshellHelperStatus?) -> String {
        switch status {
        case .ready: "已就绪"
        case .needsApproval: "待批准"
        case .unavailable: "不可用"
        case .notInstalled, .none: "未安装"
        }
    }

    private func clamshellHelperBadgeColor(for status: ClamshellHelperStatus?) -> Color {
        switch status {
        case .ready: DeckBarTheme.green
        case .needsApproval: DeckBarTheme.amber
        case .unavailable: DeckBarTheme.red
        case .notInstalled, .none: DeckBarTheme.violet
        }
    }

    private func clamshellHelperDetail(for status: ClamshellHelperStatus?) -> String {
        switch status {
        case .ready:
            "系统助手已就绪，不插电合盖也能安全保持运行。"
        case .needsApproval:
            "助手已安装，请在「登录项」中批准 DeckBar 助手后重新检测。"
        case .unavailable(let message):
            "暂不可用：\(message)"
        case .notInstalled, .none:
            "不插电合盖运行需安装并批准系统助手。低电量或过热时自动解除保护。"
        }
    }

    private func notificationBadgeText(for status: NotificationAuthorizationState) -> String {
        switch status {
        case .authorized: "已开启"
        case .denied: "已关闭"
        case .notDetermined: "未开启"
        }
    }

    private func notificationBadgeColor(for status: NotificationAuthorizationState) -> Color {
        switch status {
        case .authorized: DeckBarTheme.green
        case .denied: DeckBarTheme.amber
        case .notDetermined: DeckBarTheme.cyan
        }
    }

    private func notificationDetail(for status: NotificationAuthorizationState) -> String {
        switch status {
        case .authorized:
            "Agent 额度低余量或耗尽时，会及时通过系统通知提醒你。"
        case .denied:
            "系统通知权限已关闭。如需接收 Agent 额度告警，请在系统设置中开启。"
        case .notDetermined:
            "用于 Agent 额度低余量告警。仅读取本地公开额度，不上传任何密钥。"
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 9) {
            if step > 0 {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        step -= 1
                    }
                } label: {
                    Text("上一步")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 35)
                        .background(Color.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            Button {
                if step < 2 {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        step += 1
                    }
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
        model.setOnboardingPermissionsActive(false)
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

private struct OnboardingPermissionRow<Actions: View>: View {
    let title: String
    let detail: String
    let systemImage: String
    let color: Color
    let badgeText: String
    let badgeSystemImage: String?
    let badgeColor: Color
    let isOptional: Bool
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            DeckBarIconBadge(systemImage: systemImage, color: color, size: 28, iconSize: 13)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .center, spacing: 5) {
                    Text(title)
                        .font(.caption.weight(.bold))
                        .lineLimit(1)
                    if isOptional {
                        Text("可选")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    DeckBarPill(text: badgeText, systemImage: badgeSystemImage, color: badgeColor)
                }

                Text(detail)
                    .deckBarSecondaryCaption2()
                    .fixedSize(horizontal: false, vertical: true)

                actions()
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .deckBarGlass(in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
#endif
