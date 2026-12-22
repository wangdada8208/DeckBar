#if os(macOS)
import AppKit
import DeckBarCore
import SwiftUI

struct OnboardingView: View {
    let model: DeckBarAppModel
    let onFinished: () -> Void

    @State private var step = 0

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

            Button(L10n.onboardingSkip) {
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
                    Text(L10n.onboardingStep1Title)
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                    Text(L10n.onboardingStep1Detail)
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
                    Text(L10n.onboardingStep2Title)
                        .font(.system(size: 21, weight: .bold, design: .rounded))
                    Text(L10n.onboardingStep2Detail)
                        .deckBarSecondaryCaption()
                }

                DeckBarCard {
                    HStack(spacing: 10) {
                        DeckBarIconBadge(systemImage: DeckBarSymbols.power, color: DeckBarTheme.green, size: 30)
                        DeckBarTextPair(title: L10n.onboardingStep2LaunchTitle, detail: L10n.onboardingStep2LaunchDetail, prominent: true)
                        Spacer()
                        DeckBarSwitch(isOn: Binding(get: { model.launchAtLogin }, set: { model.toggleLaunchAtLogin($0) }))
                    }
                }

                DeckBarCard {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            DeckBarIconBadge(systemImage: DeckBarSymbols.appMenuBar, color: DeckBarTheme.accent, size: 30)
                            DeckBarTextPair(title: L10n.onboardingStep2MetricsTitle, detail: L10n.onboardingStep2MetricsDetail, prominent: true)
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
                    Text(L10n.onboardingStep3Title)
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                    Text(L10n.onboardingStep3Detail)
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
                    withAnimation(.easeInOut(duration: 0.18)) {
                        step -= 1
                    }
                } label: {
                    Text(L10n.onboardingPrevious)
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
                Text(step < 2 ? L10n.onboardingNext : L10n.onboardingFinish)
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
            Text(L10n.onboardingPreviewTitle)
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
        guard !metrics.isEmpty else { return L10n.onboardingPreviewNone }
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
                Text(L10n.onboardingPreviewLocation)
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

    static var defaults: [CapabilityTile] {
        [
            CapabilityTile(title: L10n.onboardingTileDisplayTitle, detail: L10n.onboardingTileDisplayDetail, systemImage: DeckBarSymbols.display, color: DeckBarTheme.accent),
            CapabilityTile(title: L10n.onboardingTilePeripheralsTitle, detail: L10n.onboardingTilePeripheralsDetail, systemImage: DeckBarSymbols.ports, color: DeckBarTheme.violet),
            CapabilityTile(title: L10n.onboardingTileClipboardTitle, detail: L10n.onboardingTileClipboardDetail, systemImage: DeckBarSymbols.clipboard, color: DeckBarTheme.cyan),
            CapabilityTile(title: L10n.onboardingTileSystemTitle, detail: L10n.onboardingTileSystemDetail, systemImage: DeckBarSymbols.quota, color: DeckBarTheme.amber)
        ]
    }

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

    static var defaults: [PermissionRow] {
        [
            PermissionRow(title: L10n.onboardingPermDisplayTitle, detail: L10n.onboardingPermDisplayDetail, systemImage: DeckBarSymbols.brightness, color: DeckBarTheme.amber),
            PermissionRow(title: L10n.onboardingPermClamshellTitle, detail: L10n.onboardingPermClamshellDetail, systemImage: DeckBarSymbols.laptop, color: DeckBarTheme.violet),
            PermissionRow(title: L10n.onboardingPermQuotaTitle, detail: L10n.onboardingPermQuotaDetail, systemImage: DeckBarSymbols.lock, color: DeckBarTheme.green)
        ]
    }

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
