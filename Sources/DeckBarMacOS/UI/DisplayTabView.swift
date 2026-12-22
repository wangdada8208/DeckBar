#if os(macOS)
import DeckBarCore
import SwiftUI

struct DisplayTabView: View {
    let model: DeckBarAppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DeckBarTheme.cardSpacing) {
                toolbar

                if let error = model.displayError {
                    InfoBanner(text: error, systemImage: DeckBarSymbols.warning, color: DeckBarTheme.amber)
                }

                if model.displays.cards.isEmpty {
                    EmptyStateCard(
                        title: L10n.displayEmptyTitle,
                        message: L10n.displayEmptyMessage,
                        systemImage: DeckBarSymbols.displayWarning,
                        buttonTitle: L10n.displayEmptyButton
                    ) {
                        model.refreshDisplays()
                    }
                } else {
                    ForEach(model.displays.cards) { display in
                        DisplayControlCard(card: display, model: model)
                    }
                }

                ExternalOnlyCard(model: model)
            }
            .padding(.horizontal, 1)
            .padding(.vertical, 2)
        }
        .scrollIndicators(.hidden)
    }

    private var toolbar: some View {
        HStack(spacing: 7) {
            DeckBarSmallActionButton(title: L10n.displayActionSyncBrightness, systemImage: DeckBarSymbols.update) {
                model.synchronizeBrightness()
            }
            Spacer()
            DeckBarSmallActionButton(title: L10n.displayActionRescan, systemImage: DeckBarSymbols.display) {
                model.refreshDisplays()
            }
        }
    }
}

private struct DisplayControlCard: View {
    let card: DisplayPresentation
    private var display: DisplayItem { card.item }
    let model: DeckBarAppModel

    /// While external-only suppression is in effect the built-in slider
    /// must stay read-only, otherwise it writes hardware brightness behind
    /// the blackout overlay and diverges from the saved restore value.
    private var builtInPanelSuppressed: Bool {
        display.isBuiltIn && model.externalOnlyModeRequested
            && model.displays.cards.contains { !$0.item.isBuiltIn && $0.item.isOnline }
    }

    var body: some View {
        DeckBarCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: display.isBuiltIn ? DeckBarSymbols.laptop : DeckBarSymbols.display)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(display.isBuiltIn ? DeckBarTheme.cyan : DeckBarTheme.accent)
                        .frame(width: 31, height: 31)
                        .background((display.isBuiltIn ? DeckBarTheme.cyan : DeckBarTheme.accent).opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(display.name)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Text(display.isOnline ? L10n.displayStatusOnline : L10n.displayStatusOffline)
                            .font(.caption2)
                            .foregroundStyle(display.isOnline ? .secondary : DeckBarTheme.amber)
                    }

                    Spacer(minLength: 6)
                    DeckBarPill(text: controlModeLabel, color: controlModeColor)
                }

                ControlCenterSlider(
                    systemImage: DeckBarSymbols.brightness,
                    level: display.brightness.value,
                    tint: Color(red: 1.0, green: 0.79, blue: 0.35),
                    minimumLabel: L10n.displaySliderBlackout,
                    onLiveChange: { value in
                        guard !builtInPanelSuppressed else { return }
                        model.setBrightness(displayID: display.id, value: value)
                    },
                    onCommit: { value in
                        guard !builtInPanelSuppressed else { return }
                        model.setBrightness(displayID: display.id, value: value)
                    }
                )
                .opacity(builtInPanelSuppressed ? 0.45 : 1)

                if let volume = display.volume {
                    HStack(spacing: 7) {
                        ControlCenterSlider(
                            systemImage: DeckBarSymbols.speaker,
                            level: volume.value,
                            tint: Color(red: 0.48, green: 0.69, blue: 1.0),
                            onLiveChange: { value in
                                model.setVolume(displayID: display.id, value: value)
                            },
                            onCommit: { value in
                                model.setVolume(displayID: display.id, value: value)
                            }
                        )

                        Button {
                            model.setMuted(displayID: display.id, muted: !display.isMuted)
                        } label: {
                            Image(systemName: display.isMuted ? DeckBarSymbols.speakerMuted : DeckBarSymbols.speaker)
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(display.isMuted ? DeckBarTheme.red : .secondary)
                                .frame(width: 28, height: 28)
                                .contentShape(Circle())
                                .deckBarGlass(in: Circle(), interactive: true)
                        }
                        .buttonStyle(DeckBarPressButtonStyle())
                        .help(display.isMuted ? L10n.displayAudioUnmute : L10n.displayAudioMute)
                    }
                }
            }
            .opacity(display.isOnline ? 1 : 0.62)
        }
    }

    private var controlModeLabel: String {
        switch display.controlMode {
        case .appleNative:
            return L10n.displayModeNative
        case .ddcHardware:
            return L10n.displayModeDDC
        case .softwareDimming:
            return L10n.displayModeSoftware
        }
    }

    private var controlModeColor: Color {
        switch display.controlMode {
        case .appleNative:
            return DeckBarTheme.green
        case .ddcHardware:
            return DeckBarTheme.accent
        case .softwareDimming:
            return DeckBarTheme.amber
        }
    }
}

private struct ExternalOnlyCard: View {
    let model: DeckBarAppModel

    var body: some View {
        DeckBarCard {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: DeckBarSymbols.externalOnly)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DeckBarTheme.violet)
                    .frame(width: 31, height: 31)
                    .background(DeckBarTheme.violet.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(L10n.displayBlackoutTitle)
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        DeckBarSwitch(isOn: Binding(get: { model.externalOnlyModeRequested }, set: { model.setExternalOnlyMode(enabled: $0) }))
                    }
                    Text(L10n.displayBlackoutDetail)
                        .deckBarSecondaryCaption()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
#endif
