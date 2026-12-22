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
        case .display: L10n.tabDisplay
        case .peripherals: L10n.tabPeripherals
        case .clipboard: L10n.tabClipboard
        case .system: L10n.tabSystem
        case .quota: L10n.tabQuota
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

extension View {
    func reportPopoverHeight(_ region: PopoverHeightRegion) -> some View {
        background {
            GeometryReader { geometry in
                Color.clear.preference(key: PopoverRegionHeightKey.self, value: [region: geometry.size.height])
            }
        }
    }
}

struct DeckBarPopoverView: View {
    let model: DeckBarAppModel
    var onPreferredHeightChange: ((CGFloat) -> Void)?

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
        onPreferredHeightChange: ((CGFloat) -> Void)? = nil
    ) {
        self.model = model
        self.onPreferredHeightChange = onPreferredHeightChange
        _surface = State(initialValue: initialSurface ?? (model.hasCompletedOnboarding ? .main : .onboarding))
        _selectedTab = State(initialValue: initialTab)
        _activeQuickPanel = State(initialValue: initialQuickPanel)
    }

    var body: some View {
        ZStack {
            VisualEffectBackground()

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
                        .padding(DeckBarTheme.outerPadding)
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
            .id(model.appLanguage)
        }
        .environment(\.locale, model.appLanguage.locale)
        .frame(width: DeckBarTheme.windowWidth, height: preferredHeight)
        .animation(reduceMotion ? nil : DeckBarTheme.spring, value: surface)
        .animation(reduceMotion ? nil : DeckBarTheme.quickSpring, value: model.errorMessage)
        .onPreferenceChange(PopoverRegionHeightKey.self) { heights in
            let rounded = heights.mapValues { $0.rounded(.up) }
            if measuredHeights != rounded {
                withAnimation(reduceMotion ? nil : DeckBarTheme.spring) { measuredHeights = rounded }
            }
        }
        .onAppear {
            syncModelTabState()
            onPreferredHeightChange?(preferredHeight)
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
            animate {
                surface = .main
                selectedTab = model.requestedTab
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

                SegmentedTabBar(selection: $selectedTab, namespaceID: tabSelectionAnimation)
            }
            .fixedSize(horizontal: false, vertical: true)

            ZStack {
                ForEach(DeckBarPopoverTabKind.allCases, id: \.self) { tab in
                    let index = DeckBarPopoverTabKind.allCases.firstIndex(of: tab) ?? 0
                    let selected = selectedTab == tab
                    let selectedIndex = DeckBarPopoverTabKind.allCases.firstIndex(of: selectedTab) ?? 0
                    tabContent(tab)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .offset(x: reduceMotion || selected ? 0 : (index < selectedIndex ? -18 : 18))
                        .opacity(selected ? 1 : 0)
                        .allowsHitTesting(selected)
                        .accessibilityHidden(!selected)
                }
            }
            .clipped()
        }
    }

    @ViewBuilder
    private func tabContent(_ tab: DeckBarPopoverTabKind) -> some View {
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
                        surface = .settings
                    }
                }
            }
        case .quota: AgentQuotaTabView(model: model)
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
                    DeckBarIconButton(systemImage: DeckBarSymbols.help, nativeGlass: true, helpText: L10n.popoverHelpOnboarding, action: onShowOnboarding)
                    DeckBarIconButton(systemImage: DeckBarSymbols.settings, nativeGlass: true, helpText: L10n.popoverHelpSettings, action: onShowSettings)
                    DeckBarIconButton(systemImage: DeckBarSymbols.power, nativeGlass: true, helpText: L10n.popoverHelpQuit) {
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
            values.append(L10n.popoverBatteryAdapter(adapter))
        }
        if let input = battery.inputPowerWatts {
            values.append(L10n.popoverBatteryInput(TelemetryFormatting.power(input)))
        }
        if let watts = battery.powerWatts, abs(watts) >= 0.1 {
            let power = TelemetryFormatting.power(abs(watts))
            values.append(battery.isCharging ? L10n.popoverBatteryChargingFlow(power) : L10n.popoverBatteryDischargingFlow(power))
        }
        if let health = battery.healthFraction {
            values.append(L10n.popoverBatteryHealth((health * 100).formatted(.number.precision(.fractionLength(1)))))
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
                    title: L10n.popoverUpdateDownloading(Int((progress * 100).rounded())),
                    systemImage: DeckBarSymbols.download,
                    progress: progress
                )
            } else if case .verifying = model.updateState {
                progressBanner(
                    title: L10n.popoverUpdateVerifying,
                    systemImage: DeckBarSymbols.verified,
                    progress: nil
                )
            } else if case .installing = model.updateState {
                progressBanner(
                    title: L10n.popoverUpdateInstalling,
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
                Text(L10n.popoverUpdateAvailableTitle(update.version))
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
                Text(L10n.popoverUpdateAvailableDetail)
                    .deckBarSecondaryCaption2()
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button(L10n.popoverUpdateButton) {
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
            .help(L10n.popoverUpdateDismissHelp)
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
                            systemImage: tile.systemImage,
                            tint: tile.tint,
                            isActive: tile.isActive,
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
                ClamshellHelpPanel(model: model)
                    .padding(.top, DeckBarTheme.cardSpacing)
                    .reportPopoverHeight(.quickPanel)
                    .transition(.move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.96)))
            }
        }
    }

    private struct QuickActionTile {
        let title: String
        let subtitle: String
        let systemImage: String
        let tint: Color
        let isActive: Bool
        let help: String
        let action: () -> Void
    }

    private var tiles: [QuickActionTile] {
        [
            QuickActionTile(title: L10n.quickSleepTitle, subtitle: L10n.quickSleepSubtitle, systemImage: DeckBarSymbols.sleepDisplays,
                            tint: DeckBarTheme.cyan, isActive: false,
                            help: L10n.quickSleepHelp) { model.sleepDisplaysKeepingSystemAwake() },
            QuickActionTile(title: L10n.quickKeepAwakeTitle, subtitle: keepAwakeSubtitle,
                            systemImage: keepAwakeIsOff ? DeckBarSymbols.keepAwakeOff : DeckBarSymbols.bolt,
                            tint: DeckBarTheme.amber, isActive: !keepAwakeIsOff || activePanel == .keepAwake,
                            help: L10n.quickKeepAwakeHelp(model.keepAwakeDescription)) { togglePanel(.keepAwake) },
            QuickActionTile(title: L10n.quickClamshellTitle, subtitle: clamshellSubtitle,
                            systemImage: model.clamshellArmed ? DeckBarSymbols.laptopClosed : DeckBarSymbols.laptop,
                            tint: DeckBarTheme.violet,
                            isActive: model.clamshellArmed || model.clamshellRequested || activePanel == .clamshell,
                            help: model.clamshellSafetyExplanation ?? L10n.quickClamshellHelpDefault) { handleClamshellTap() },
        ]
    }

    private func quickActionButton(
        title: String,
        subtitle: String,
        systemImage: String,
        tint: Color,
        isActive: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            QuickActionTileContent(
                title: title,
                subtitle: subtitle,
                systemImage: systemImage,
                tint: tint,
                isActive: isActive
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
            return L10n.quickStatusOff
        case .indefinite:
            return L10n.commonIndefinite
        case .timed(let until):
            let minutes = max(0, Int((until.timeIntervalSinceNow / 60).rounded(.up)))
            if minutes >= 60 {
                let hours = minutes / 60
                let remainder = minutes % 60
                if remainder == 0 {
                    return L10n.commonHours(hours)
                }
                return L10n.commonHoursMinutes(hours, remainder)
            }
            return L10n.commonMinutes(minutes)
        case .untilBatteryBelow(let percent):
            return "> \(percent.value)%"
        }
    }

    private var clamshellSubtitle: String {
        if model.clamshellArmed {
            return L10n.quickStatusActive
        }
        if model.clamshellRequested {
            return L10n.quickStatusArming
        }
        switch model.clamshellHelperStatus {
        case .notInstalled, .needsApproval:
            return L10n.quickStatusNeedsApproval
        case .unavailable:
            return L10n.quickStatusTapToView
        case .ready, .none:
            return L10n.quickStatusOff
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
                Text(subtitle)
                    .deckBarSecondaryDigitCaption2()
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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

    private var presets: [(title: String, action: (DeckBarAppModel) -> Void)] {
        [
            (L10n.quickPresetOff, { $0.setKeepAwakeOff() }),
            (L10n.quickPreset15m, { $0.setKeepAwakeMinutes(15) }),
            (L10n.quickPreset1h, { $0.setKeepAwakeMinutes(60) }),
            (L10n.quickPreset4h, { $0.setKeepAwakeMinutes(240) }),
            (L10n.quickPresetIndefinite, { $0.setKeepAwakeIndefinite() }),
            (">20%", { $0.setKeepAwakeUntilBatteryBelow(20) })
        ]
    }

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

    var body: some View {
        HStack(alignment: .center, spacing: 9) {
            Image(systemName: DeckBarSymbols.laptop)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(DeckBarTheme.violet)
                .frame(width: 34, height: 34)
                .background(DeckBarTheme.violet.opacity(0.16), in: Circle())

            VStack(alignment: .leading, spacing: 4) {
                Text(statusTitle)
                    .font(.caption.weight(.bold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(L10n.quickClamshellGuide)
                    .deckBarSecondaryCaption2()
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    helpButton(title: L10n.quickClamshellRetryCheck, systemImage: DeckBarSymbols.refresh) {
                        model.retryClamshellHelperDetection()
                    }
                    helpButton(title: L10n.quickClamshellInstallHelper, systemImage: DeckBarSymbols.verified) {
                        model.installClamshellHelper()
                    }
                    helpButton(title: L10n.quickClamshellLoginItems, systemImage: DeckBarSymbols.settings) {
                        model.openLoginItemsSettings()
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .deckBarGlass(in: RoundedRectangle(cornerRadius: 17, style: .continuous), tint: DeckBarTheme.violet)
    }

    private var statusTitle: String {
        switch model.clamshellHelperStatus {
        case .needsApproval:
            return L10n.quickClamshellStatusAwaitingApproval
        case .notInstalled:
            return L10n.quickClamshellStatusNotInstalled
        case .unavailable(let message):
            return L10n.quickClamshellStatusUnavailable(message)
        case .ready, .none:
            return L10n.quickClamshellStatusNotEnabled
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
    @Binding var selection: DeckBarPopoverTabKind
    let namespaceID: Namespace.ID
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(DeckBarPopoverTabKind.allCases, id: \.self) { tab in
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

private struct ErrorToast: View {
    let message: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: DeckBarSymbols.warningFill)
                .font(.caption)
                .foregroundStyle(DeckBarTheme.amber)
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .help(message)
            Spacer(minLength: 4)
            Button(action: dismiss) {
                Image(systemName: DeckBarSymbols.close)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .background(Color.primary.opacity(0.09), in: Circle())
            }
            .buttonStyle(.plain)
            .help(L10n.commonCloseNotice)
        }
        .padding(10)
        .deckBarGlass(in: RoundedRectangle(cornerRadius: 13, style: .continuous), tint: DeckBarTheme.amber)
    }
}
#endif
