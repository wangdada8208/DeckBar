#if os(macOS)
import AppKit
import DeckBarCore
import SwiftUI

enum DeckBarPopoverSurfaceKind: Equatable {
    case main, settings, onboarding
    case processDrilldown(SystemMetricCategory)

    var drilldownCategory: SystemMetricCategory? {
        if case .processDrilldown(let category) = self {
            return category
        }
        return nil
    }
}

enum DeckBarQuickPanelKind {
    case none, keepAwake, clamshell
}

enum DeckBarPopoverTabKind: CaseIterable {
    case display, peripherals, clipboard, system, quota

    var title: String {
        switch self {
        case .display: "显示"
        case .peripherals: "外设"
        case .clipboard: "剪贴板"
        case .system: "系统"
        case .quota: "额度"
        }
    }

    var systemImage: String {
        switch self {
        case .display: DeckBarSymbols.display
        case .peripherals: DeckBarSymbols.ports
        case .clipboard: DeckBarSymbols.clipboard
        case .system: DeckBarSymbols.cpu
        case .quota: DeckBarSymbols.quota
        }
    }

    static func visibleTabs(isAgentQuotaUnlocked: Bool) -> [DeckBarPopoverTabKind] {
        allCases.filter { $0 != .quota || isAgentQuotaUnlocked }
    }
}

enum PopoverHeightRegion: Hashable {
    case quickPanel
}

struct PopoverRegionHeightKey: PreferenceKey {
    static let defaultValue: [PopoverHeightRegion: CGFloat] = [:]

    static func reduce(value: inout [PopoverHeightRegion: CGFloat], nextValue: () -> [PopoverHeightRegion: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: max)
    }
}

enum PopoverCoordinateSpace {
    static let name = "deckbar.popover"
}

enum PopoverLayoutFrameRegion: Hashable, Sendable {
    case tabContent
    case errorToast
    case errorToastText
    case errorToastDismissButton
    case builtInDisplayPill
    case externalDisplayPill
}

struct PopoverLayoutFramesKey: PreferenceKey {
    static let defaultValue: [PopoverLayoutFrameRegion: CGRect] = [:]

    static func reduce(
        value: inout [PopoverLayoutFrameRegion: CGRect],
        nextValue: () -> [PopoverLayoutFrameRegion: CGRect]
    ) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct ReportPopoverLayoutFramesKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var reportPopoverLayoutFrames: Bool {
        get { self[ReportPopoverLayoutFramesKey.self] }
        set { self[ReportPopoverLayoutFramesKey.self] = newValue }
    }
}

private struct PopoverFrameReporterModifier: ViewModifier {
    let region: PopoverLayoutFrameRegion
    @Environment(\.reportPopoverLayoutFrames) private var enabled

    func body(content: Content) -> some View {
        if enabled {
            content.background {
                GeometryReader { geometry in
                    Color.clear.preference(
                        key: PopoverLayoutFramesKey.self,
                        value: [region: geometry.frame(in: .named(PopoverCoordinateSpace.name))]
                    )
                }
            }
        } else {
            content
        }
    }
}

extension View {
    func reportPopoverHeight(_ region: PopoverHeightRegion) -> some View {
        background {
            GeometryReader { geometry in
                Color.clear.preference(key: PopoverRegionHeightKey.self, value: [region: geometry.size.height])
            }
        }
    }

    func reportPopoverFrame(_ region: PopoverLayoutFrameRegion) -> some View {
        modifier(PopoverFrameReporterModifier(region: region))
    }
}

struct DeckBarPopoverView: View {
    let model: DeckBarAppModel
    var onPreferredHeightChange: ((CGFloat) -> Void)?
    private let tabContentBuilder: (@MainActor (DeckBarPopoverTabKind) -> AnyView)?

    @State private var selectedTab: DeckBarPopoverTabKind
    @State private var surface: DeckBarPopoverSurfaceKind
    @State private var measuredHeights: [PopoverHeightRegion: CGFloat] = [:]
    @State private var activeQuickPanel: DeckBarQuickPanelKind = .none
    @Namespace private var tabSelectionAnimation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        model: DeckBarAppModel,
        initialSurface: DeckBarPopoverSurfaceKind? = nil,
        initialTab: DeckBarPopoverTabKind = .display,
        initialQuickPanel: DeckBarQuickPanelKind = .none,
        onPreferredHeightChange: ((CGFloat) -> Void)? = nil,
        tabContentBuilder: (@MainActor (DeckBarPopoverTabKind) -> AnyView)? = nil
    ) {
        self.model = model
        self.onPreferredHeightChange = onPreferredHeightChange
        self.tabContentBuilder = tabContentBuilder
        _surface = State(initialValue: initialSurface ?? (model.hasCompletedOnboarding ? .main : .onboarding))
        let resolvedInitialTab: DeckBarPopoverTabKind = (initialTab == .quota && !model.isFeatureUnlocked(.agentQuota))
            ? .display
            : initialTab
        _selectedTab = State(initialValue: resolvedInitialTab)
        _activeQuickPanel = State(initialValue: initialQuickPanel)
    }

    private var isAgentQuotaUnlocked: Bool {
        model.isFeatureUnlocked(.agentQuota)
    }

    private var visibleTabs: [DeckBarPopoverTabKind] {
        DeckBarPopoverTabKind.visibleTabs(isAgentQuotaUnlocked: isAgentQuotaUnlocked)
    }

    var body: some View {
        ZStack {
            VisualEffectBackground()

            VStack(spacing: 0) {
                Group {
                    switch surface {
                    case .onboarding:
                        OnboardingView(model: model) {
                            animate {
                                surface = .main
                            }
                        }
                        .padding(DeckBarTheme.outerPadding)
                        .transition(.opacity.combined(with: .scale(scale: 0.98)))
                    case .settings:
                        SettingsView(
                            model: model,
                            onBack: {
                                animate {
                                    surface = .main
                                }
                            },
                            onShowOnboarding: {
                                animate {
                                    surface = .onboarding
                                }
                            }
                        )
                        .padding(DeckBarTheme.outerPadding)
                        .transition(.opacity.combined(with: .move(edge: .trailing)))
                    case .main:
                        mainSurface
                            .padding(.top, DeckBarTheme.outerPadding)
                            .padding(.horizontal, DeckBarTheme.outerPadding)
                            .padding(.bottom, model.errorMessage == nil ? DeckBarTheme.outerPadding : 8)
                            .transition(.opacity)
                    case .processDrilldown(let category):
                        SystemProcessDrilldownView(
                            model: model,
                            category: category,
                            onBack: {
                                animate {
                                    surface = .main
                                }
                            },
                            onSelectCategory: { nextCategory in
                                animate {
                                    surface = .processDrilldown(nextCategory)
                                }
                            }
                        )
                        .padding(DeckBarTheme.outerPadding)
                        .transition(.opacity.combined(with: .move(edge: .trailing)))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if let errorMessage = model.errorMessage {
                    ErrorToast(message: errorMessage) {
                        model.clearError()
                    }
                    .reportPopoverFrame(.errorToast)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                    .padding(.horizontal, DeckBarTheme.outerPadding)
                    .padding(.top, 4)
                    .padding(.bottom, DeckBarTheme.outerPadding)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }

            if let promptedFeature = model.promptedProFeature {
                ProUnlockSheetView(
                    model: model,
                    feature: promptedFeature,
                    onDismiss: {
                        animate {
                            model.dismissProPrompt()
                        }
                    }
                )
                .zIndex(10)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(width: DeckBarTheme.windowWidth, height: preferredHeight)
        .coordinateSpace(name: PopoverCoordinateSpace.name)
        .animation(reduceMotion ? nil : DeckBarTheme.spring, value: surface)
        .animation(reduceMotion ? nil : DeckBarTheme.quickSpring, value: model.errorMessage)
        .animation(reduceMotion ? nil : DeckBarTheme.spring, value: model.promptedProFeature)
        .onPreferenceChange(PopoverRegionHeightKey.self) { heights in
            let rounded = heights.mapValues { $0.rounded(.up) }
            if measuredHeights != rounded {
                withAnimation(reduceMotion ? nil : DeckBarTheme.spring) { measuredHeights = rounded }
            }
        }
        .onAppear {
            if !isAgentQuotaUnlocked, selectedTab == .quota {
                selectedTab = .display
            }
            syncModelTabState()
            if model.clamshellError != nil && activeQuickPanel == .none {
                activeQuickPanel = .clamshell
            }
            onPreferredHeightChange?(preferredHeight)
        }
        .onChange(of: model.clamshellError) { _, newError in
            if newError != nil {
                animate {
                    activeQuickPanel = .clamshell
                }
            }
        }
        .onChange(of: isAgentQuotaUnlocked) { _, unlocked in
            if !unlocked, selectedTab == .quota {
                selectedTab = .display
            }
        }
        .onChange(of: selectedTab) { _, tab in
            let showsSystemTab = surface == .main || surface.drilldownCategory != nil
            model.setDisplayedTab(showsSystemTab ? tab : nil)
        }
        .onChange(of: surface) { _, surface in
            syncModelTabState()
        }
        .onChange(of: preferredHeight) { _, newHeight in
            onPreferredHeightChange?(newHeight)
        }
        .onChange(of: model.navigationRequestID) { _, _ in
            let targetTab = model.requestedTab
            guard targetTab != .quota || isAgentQuotaUnlocked else { return }
            animate {
                surface = .main
                selectedTab = targetTab
            }
        }
        .onChange(of: model.openSettingsRequestID) { _, _ in
            animate {
                surface = .settings
            }
        }
    }

    private var preferredHeight: CGFloat {
        switch surface {
        case .onboarding: return 500
        case .settings: return DeckBarTheme.maximumWindowHeight
        case .processDrilldown: return DeckBarTheme.defaultWindowHeight
        case .main:
            let expansion = activeQuickPanel == .none ? 0 : measuredHeights[.quickPanel, default: 0]
            return min(DeckBarTheme.maximumWindowHeight, DeckBarTheme.defaultWindowHeight + expansion)
        }
    }

    private var mainSurface: some View {
        VStack(spacing: DeckBarTheme.cardSpacing) {
            VStack(spacing: DeckBarTheme.cardSpacing) {
                HeaderView(
                    model: model,
                    onShowOnboarding: {
                        animate {
                            surface = .onboarding
                        }
                    },
                    onShowSettings: {
                        animate {
                            surface = .settings
                        }
                    }
                )

                // Expanding a QuickPanel temporarily hides the update banner
                // so the panel gets the full height budget instead of being
                // clamped by the 520pt ceiling over the tab area.
                if model.shouldShowUpdateBanner, activeQuickPanel == .none {
                    UpdateBannerView(model: model)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                QuickActionsRow(model: model, activePanel: $activeQuickPanel)

                if let powerError = model.powerError {
                    InfoBanner(
                        text: powerError,
                        systemImage: DeckBarSymbols.warningFill,
                        color: DeckBarTheme.amber,
                        onRetry: { model.refreshPowerSource() },
                        onDismiss: { model.clearPowerError() }
                    )
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }

                SegmentedTabBar(tabs: visibleTabs, selection: $selectedTab, namespaceID: tabSelectionAnimation)
            }
            .fixedSize(horizontal: false, vertical: true)

            ZStack {
                if model.isPopoverOpen {
                    tabContent(selectedTab)
                        .id(selectedTab)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(tabTransition)
                } else {
                    Color.clear
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityHidden(true)
                }
            }
            .clipped()
            .reportPopoverFrame(.tabContent)
        }
    }

    private var tabTransition: AnyTransition {
        reduceMotion ? .identity : .opacity
    }

    @ViewBuilder
    private func tabContent(_ tab: DeckBarPopoverTabKind) -> some View {
        if let tabContentBuilder {
            tabContentBuilder(tab)
        } else {
            switch tab {
            case .display: DisplayTabView(model: model)
            case .peripherals: PeripheralsTabView(model: model)
            case .clipboard: ClipboardTabView(model: model)
            case .system:
                SystemTabView(model: model) { category in
                    if model.isFeatureUnlocked(.processDrilldown) {
                        animate {
                            surface = .processDrilldown(category)
                        }
                    } else {
                        animate {
                            model.presentProPrompt(for: .processDrilldown)
                        }
                    }
                }
            case .quota: AgentQuotaTabView(model: model)
            }
        }
    }

    private func animate(_ changes: @escaping () -> Void) {
        withAnimation(reduceMotion ? nil : DeckBarTheme.spring, changes)
    }

    private func syncModelTabState() {
        let showsSystemTab = surface == .main || surface.drilldownCategory != nil
        model.setDisplayedTab(showsSystemTab ? selectedTab : nil)
        model.setProcessCategory(surface.drilldownCategory)
    }
}

private struct HeaderView: View {
    let model: DeckBarAppModel
    let onShowOnboarding: () -> Void
    let onShowSettings: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            DeckBarMiniBadge()
            Text("DeckBar")
                .font(.system(size: 15, weight: .bold, design: .rounded))
            if let battery = model.batteryStatus {
                BatteryCapsule(battery: battery)
            }
            Spacer()
            DeckBarGlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    DeckBarIconButton(systemImage: DeckBarSymbols.help, nativeGlass: true, helpText: "使用引导", action: onShowOnboarding)
                    DeckBarIconButton(systemImage: DeckBarSymbols.settings, nativeGlass: true, helpText: "设置", action: onShowSettings)
                    DeckBarIconButton(systemImage: DeckBarSymbols.power, nativeGlass: true, helpText: "退出 DeckBar") {
                        NSApp.terminate(nil)
                    }
                }
            }
        }
        .frame(height: 30)
    }
}

private struct BatteryCapsule: View {
    let battery: BatteryStatus

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: battery.isCharging ? DeckBarSymbols.bolt : batterySymbolName)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(battery.isCharging ? DeckBarTheme.green : .secondary)
            if let percentage = battery.percentage {
                Text("\(percentage.value)%")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.primary.opacity(0.86))
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .deckBarGlass(in: Capsule())
        .help(details)
    }

    private var details: String {
        var values: [String] = []
        if let estimate = BatteryFormatting.timeEstimateSummary(for: battery) {
            values.append(estimate)
        }
        if let adapter = BatteryFormatting.adapterSpecSummary(for: battery) {
            values.append("适配器 \(adapter)")
        }
        if let input = battery.inputPowerWatts {
            values.append("输入 \(TelemetryFormatting.power(input))")
        }
        if let watts = battery.powerWatts, abs(watts) >= 0.1 {
            values.append((battery.isCharging ? "充入 " : "放电 ") + TelemetryFormatting.power(abs(watts)))
        }
        if let health = battery.healthFraction {
            values.append("电池健康 \((health * 100).formatted(.number.precision(.fractionLength(1))))%")
        }
        return values.joined(separator: " · ")
    }

    private var batterySymbolName: String {
        guard let value = battery.percentage?.value else { return DeckBarSymbols.battery25 }
        if value >= 75 { return DeckBarSymbols.battery100 }
        if value >= 50 { return DeckBarSymbols.battery75 }
        if value >= 25 { return DeckBarSymbols.battery50 }
        return DeckBarSymbols.battery25
    }
}

private struct UpdateBannerView: View {
    let model: DeckBarAppModel

    var body: some View {
        Group {
            if case .available(let update) = model.updateState {
                availableBanner(update)
            } else if case .downloading(_, let progress) = model.updateState {
                progressBanner(
                    title: "正在下载 \(Int((progress * 100).rounded()))%",
                    systemImage: DeckBarSymbols.download,
                    progress: progress
                )
            } else if case .verifying = model.updateState {
                progressBanner(
                    title: "正在校验文件完整性…",
                    systemImage: DeckBarSymbols.verified,
                    progress: nil
                )
            } else if case .installing = model.updateState {
                progressBanner(
                    title: "正在安装并重启…",
                    systemImage: DeckBarSymbols.updateInProgress,
                    progress: nil
                )
            }
        }
    }

    private func bannerShell(tint: Color, systemImage: String, @ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 9) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 27, height: 27)
                .background(tint.opacity(0.15), in: Circle())
            content()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .deckBarGlass(in: RoundedRectangle(cornerRadius: 17, style: .continuous), tint: tint)
    }

    private func availableBanner(_ update: AvailableUpdate) -> some View {
        bannerShell(tint: DeckBarTheme.accent, systemImage: DeckBarSymbols.updateAvailable) {
            VStack(alignment: .leading, spacing: 2) {
                Text("发现新版本 v\(update.version)")
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
                Text("更新后会自动校验并重启")
                    .deckBarSecondaryCaption2()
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
                Image(systemName: DeckBarSymbols.close)
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 19, height: 19)
                    .background(Color.primary.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .help("暂时隐藏此版本提示")
        }
    }

    private func progressBanner(title: String, systemImage: String, progress: Double?) -> some View {
        bannerShell(tint: DeckBarTheme.green, systemImage: systemImage) {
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
    }
}

private struct QuickActionsRow: View {
    let model: DeckBarAppModel
    @Binding var activePanel: DeckBarQuickPanelKind
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            DeckBarGlassEffectContainer(spacing: 9) {
                HStack(spacing: 8) {
                    ForEach(tiles, id: \.title) { tile in
                        quickActionButton(
                            title: tile.title,
                            subtitle: tile.subtitle,
                            subtitleColor: tile.subtitleColor,
                            systemImage: tile.systemImage,
                            tint: tile.tint,
                            isActive: tile.isActive,
                            isProLocked: tile.isProLocked,
                            help: tile.help,
                            action: tile.action
                        )
                    }
                }
                .frame(height: 64)
            }

            if activePanel == .keepAwake {
                KeepAwakePresetBar(model: model) {
                    togglePanel(.none)
                }
                .padding(.vertical, 2)
                .padding(.top, DeckBarTheme.cardSpacing)
                .reportPopoverHeight(.quickPanel)
                .transition(.move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.96)))
            } else if activePanel == .clamshell {
                ClamshellHelpPanel(model: model) {
                    model.clearClamshellError()
                    togglePanel(.none)
                }
                .padding(.top, DeckBarTheme.cardSpacing)
                .reportPopoverHeight(.quickPanel)
                .transition(.move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.96)))
            }
        }
    }

    private struct QuickActionTile {
        let title: String
        let subtitle: String
        let subtitleColor: Color?
        let systemImage: String
        let tint: Color
        let isActive: Bool
        var isProLocked: Bool = false
        let help: String
        let action: () -> Void
    }

    private var isClamshellLocked: Bool {
        !model.isFeatureUnlocked(.clamshellKeepAwake)
    }

    private var tiles: [QuickActionTile] {
        [
            QuickActionTile(title: "一键息屏", subtitle: "熄屏不停机", subtitleColor: nil, systemImage: DeckBarSymbols.sleepDisplays,
                            tint: DeckBarTheme.cyan, isActive: false,
                            help: "熄灭屏幕，同时保持系统继续运行") { model.sleepDisplaysKeepingSystemAwake() },
            QuickActionTile(title: "永不休眠", subtitle: keepAwakeSubtitle, subtitleColor: nil,
                            systemImage: keepAwakeIsOff ? DeckBarSymbols.keepAwakeOff : DeckBarSymbols.bolt,
                            tint: DeckBarTheme.amber, isActive: !keepAwakeIsOff || activePanel == .keepAwake,
                            help: "当前：\(model.keepAwakeDescription)。点按展开定时预设。") { togglePanel(.keepAwake) },
            QuickActionTile(title: "合盖运行",
                            subtitle: isClamshellLocked ? "Pro 能力" : clamshellSubtitle,
                            subtitleColor: (!isClamshellLocked && !model.clamshellArmed && !model.clamshellRequested && model.clamshellError != nil) ? DeckBarTheme.amber : nil,
                            systemImage: model.clamshellArmed ? DeckBarSymbols.laptopClosed : DeckBarSymbols.laptop,
                            tint: DeckBarTheme.violet,
                            isActive: !isClamshellLocked && (model.clamshellArmed || model.clamshellRequested || (activePanel == .clamshell && model.clamshellError == nil)),
                            isProLocked: isClamshellLocked,
                            help: isClamshellLocked
                                ? "合盖防休眠为 DeckBar Pro 能力，点按查看解锁方式。"
                                : (model.clamshellError ?? model.clamshellSafetyExplanation ?? "合盖运行需要安装并授权系统助手；低电量或过热时会自动保护。")) { handleClamshellTap() },
        ]
    }

    private func quickActionButton(
        title: String,
        subtitle: String,
        subtitleColor: Color?,
        systemImage: String,
        tint: Color,
        isActive: Bool,
        isProLocked: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            QuickActionTileContent(
                title: title,
                subtitle: subtitle,
                subtitleColor: subtitleColor,
                systemImage: systemImage,
                tint: tint,
                isActive: isActive,
                isProLocked: isProLocked
            )
        }
        .buttonStyle(DeckBarPressButtonStyle())
        .frame(maxWidth: .infinity)
        .help(help)
    }

    private func togglePanel(_ panel: DeckBarQuickPanelKind) {
        withAnimation(reduceMotion ? nil : DeckBarTheme.spring) {
            activePanel = activePanel == panel ? .none : panel
        }
    }

    private func handleClamshellTap() {
        guard model.isFeatureUnlocked(.clamshellKeepAwake) else {
            withAnimation(reduceMotion ? nil : DeckBarTheme.spring) {
                model.presentProPrompt(for: .clamshellKeepAwake)
            }
            return
        }
        if model.clamshellArmed || model.clamshellRequested || model.clamshellHelperStatus == .ready {
            model.toggleClamshell(enabled: !model.clamshellRequested)
        } else {
            togglePanel(.clamshell)
        }
    }

    private var keepAwakeIsOff: Bool {
        if case .off = model.powerKeep.preventIdleSleep {
            return true
        }
        return false
    }

    private var keepAwakeSubtitle: String {
        switch model.powerKeep.preventIdleSleep {
        case .off:
            return "已关闭"
        case .indefinite:
            return "永久"
        case .timed(let until):
            let minutes = max(0, Int((until.timeIntervalSinceNow / 60).rounded(.up)))
            if minutes >= 60 {
                let hours = minutes / 60
                let remainder = minutes % 60
                if remainder == 0 {
                    return "\(hours) 小时"
                }
                return "\(hours) 小时 \(remainder) 分"
            }
            return "\(minutes) 分钟"
        case .untilBatteryBelow(let percent):
            return "> \(percent.value)%"
        }
    }

    private var clamshellSubtitle: String {
        if model.clamshellArmed {
            return "运行中"
        }
        if model.clamshellRequested {
            return "正在启用"
        }
        if model.clamshellError != nil {
            return "启用失败"
        }
        switch model.clamshellHelperStatus {
        case .notInstalled, .needsApproval:
            return "需授权"
        case .unavailable:
            return "点按查看"
        case .ready, .none:
            return "已关闭"
        }
    }
}

private struct QuickActionTileContent: View {
    let title: String
    let subtitle: String
    let subtitleColor: Color?
    let systemImage: String
    let tint: Color
    let isActive: Bool
    var isProLocked: Bool = false

    var body: some View {
        HStack(spacing: 7) {
            ZStack {
                Circle()
                    .fill(isActive ? tint : tint.opacity(0.19))
                Circle()
                    .strokeBorder(.white.opacity(isActive ? 0.34 : 0.18), lineWidth: 0.8)
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(isActive ? Color.black.opacity(0.88) : Color.primary)
            }
            .frame(width: 29, height: 29)
            .shadow(color: tint.opacity(isActive ? 0.35 : 0.16), radius: 5, x: 0, y: 2)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let subtitleColor {
                    Text(subtitle)
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .foregroundStyle(subtitleColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                } else {
                    Text(subtitle)
                        .deckBarSecondaryDigitCaption2()
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.top, isProLocked ? 10 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topTrailing) {
            if isProLocked {
                DeckBarPill(text: "Pro", systemImage: DeckBarSymbols.lock, color: DeckBarTheme.amber, compact: true)
                    .padding(.top, 5)
                    .padding(.trailing, 5)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: DeckBarTheme.tileCornerRadius, style: .continuous))
        .deckBarNativeGlass(
            in: RoundedRectangle(cornerRadius: DeckBarTheme.tileCornerRadius, style: .continuous),
            tint: isActive ? tint : nil,
            interactive: true
        )
    }
}

private struct KeepAwakePresetBar: View {
    let model: DeckBarAppModel
    let close: () -> Void

    private let presets: [(title: String, action: (DeckBarAppModel) -> Void)] = [
        ("关闭", { $0.setKeepAwakeOff() }),
        ("15分", { $0.setKeepAwakeMinutes(15) }),
        ("1小时", { $0.setKeepAwakeMinutes(60) }),
        ("4小时", { $0.setKeepAwakeMinutes(240) }),
        ("永久", { $0.setKeepAwakeIndefinite() }),
        (">20%", { $0.setKeepAwakeUntilBatteryBelow(20) })
    ]

    var body: some View {
        HStack(spacing: 5) {
            ForEach(presets.indices, id: \.self) { index in
                let preset = presets[index]
                Button {
                    preset.action(model)
                    close()
                } label: {
                    Text(preset.title)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.primary.opacity(0.84))
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity)
                        .contentShape(Capsule())
                        .deckBarGlass(in: Capsule(), interactive: true)
                }
                .buttonStyle(DeckBarPressButtonStyle())
            }
        }
        .padding(.horizontal, 4)
        .deckBarGlass(in: Capsule())
    }
}

private struct ClamshellHelpPanel: View {
    let model: DeckBarAppModel
    let onDismiss: () -> Void

    private var iconTint: Color {
        model.clamshellError != nil ? DeckBarTheme.amber : DeckBarTheme.violet
    }

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: DeckBarSymbols.laptop)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(iconTint)
                .frame(width: 32, height: 32)
                .background(iconTint.opacity(0.16), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .center, spacing: 6) {
                    Text(statusTitle)
                        .font(.caption.weight(.bold))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button(action: onDismiss) {
                        Image(systemName: DeckBarSymbols.close)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .background(Color.primary.opacity(0.08), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("关闭提示")
                }

                Text(statusDetail)
                    .deckBarSecondaryCaption2()
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 6) {
                    helpButton(title: "重试检测", systemImage: DeckBarSymbols.refresh) {
                        model.retryClamshellHelperDetection()
                    }
                    helpButton(
                        title: helperActionTitle,
                        systemImage: DeckBarSymbols.verified
                    ) {
                        model.installClamshellHelper()
                    }
                    helpButton(title: "登录项设置", systemImage: DeckBarSymbols.settings) {
                        model.openClamshellApprovalGuide()
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .deckBarGlass(in: RoundedRectangle(cornerRadius: 17, style: .continuous), tint: DeckBarTheme.violet)
    }

    private var statusDetail: String {
        if let clamshellError = model.clamshellError {
            return clamshellError
        }
        if model.clamshellHelperStatus == .needsApproval {
            return "请在“系统设置 → 通用 → 登录项与扩展 → 允许在后台”中开启 DeckBar，然后点按“重试检测”。"
        }
        return "插电并接外接屏时，macOS 原生支持合盖运行。不插电合盖需要授权 DeckBar 特权助手。"
    }

    private var helperActionTitle: String {
        switch model.clamshellHelperStatus {
        case .needsApproval:
            return "重新注册"
        case .ready:
            return "修复助手"
        case .notInstalled, .unavailable, .none:
            return "安装助手"
        }
    }

    private var statusTitle: String {
        if model.clamshellError != nil {
            return "合盖运行启用失败"
        }
        switch model.clamshellHelperStatus {
        case .needsApproval:
            return "助手已安装，等待系统批准"
        case .notInstalled:
            return "尚未安装合盖运行助手"
        case .unavailable(let message):
            return "助手暂不可用：\(message)"
        case .ready, .none:
            return "合盖运行助手尚未启用"
        }
    }

    private func helpButton(title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: systemImage)
                    .font(.system(size: 8, weight: .bold))
                Text(title)
                    .font(.caption2.weight(.semibold))
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .contentShape(Capsule())
            .deckBarGlass(in: Capsule(), interactive: true)
        }
        .buttonStyle(DeckBarPressButtonStyle())
    }
}

private struct SegmentedTabBar: View {
    let tabs: [DeckBarPopoverTabKind]
    @Binding var selection: DeckBarPopoverTabKind
    let namespaceID: Namespace.ID
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(tabs, id: \.self) { tab in
                Button {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.88)) {
                        selection = tab
                    }
                } label: {
                    ZStack {
                        if selection == tab {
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
                                .deckBarNativeGlass(in: Capsule())
                                .matchedGeometryEffect(id: "selected-tab", in: namespaceID)
                        }
                        HStack(spacing: 3) {
                            Image(systemName: tab.systemImage)
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(tab.title)
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .foregroundStyle(selection == tab ? Color.primary : Color.primary.opacity(0.62))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 6)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Capsule())
                }
                .buttonStyle(DeckBarPressButtonStyle())
            }
        }
        .padding(3)
        .deckBarGlass(in: Capsule())
        .frame(height: 32)
    }
}

struct ErrorToast: View {
    let message: String
    let dismiss: () -> Void

    private static let surfaceColor = Color(red: 0.10, green: 0.11, blue: 0.15)
    private let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: DeckBarSymbols.warningFill)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(DeckBarTheme.amber)
                .frame(width: 24, height: 24)
                .background(
                    DeckBarTheme.amber.opacity(0.20),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )

            Text(message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.95))
                .lineSpacing(3)
                .lineLimit(nil)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .reportPopoverFrame(.errorToastText)

            Button(action: dismiss) {
                Image(systemName: DeckBarSymbols.close)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.88))
                    .frame(width: 22, height: 22)
                    .background(Color.white.opacity(0.14), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭错误提示")
            .help("关闭提示")
            .reportPopoverFrame(.errorToastDismissButton)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Self.surfaceColor, in: shape)
        .overlay(shape.strokeBorder(DeckBarTheme.amber.opacity(0.48), lineWidth: 1))
        .shadow(color: Color.black.opacity(0.42), radius: 14, x: 0, y: 6)
    }
}
#endif
