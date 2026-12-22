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
                    InfoBanner(
                        text: error,
                        systemImage: DeckBarSymbols.warningFill,
                        color: DeckBarTheme.amber,
                        onRetry: { model.refreshDisplays() },
                        onDismiss: { model.clearDisplayError() }
                    )
                }

                if model.displays.cards.isEmpty {
                    EmptyStateCard(
                        title: "未找到显示器",
                        message: "点右上角“重新识别”，DeckBar 会重新检查内置屏和外接屏。",
                        systemImage: DeckBarSymbols.displayWarning,
                        buttonTitle: "重新识别"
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
            DeckBarSmallActionButton(
                title: "同步全部亮度",
                systemImage: DeckBarSymbols.update,
                busy: model.isSynchronizingBrightness,
                disabled: model.isSynchronizingBrightness
            ) {
                model.synchronizeBrightness()
            }
            Spacer()
            DeckBarSmallActionButton(
                title: "重新识别",
                systemImage: DeckBarSymbols.display,
                busy: model.isRefreshingDisplays,
                disabled: model.isRefreshingDisplays
            ) {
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
                        Text(display.isOnline ? "已连接" : "已离线")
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
                    minimumLabel: "黑屏",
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
                        .help(display.isMuted ? "取消静音" : "静音")
                    }
                }
            }
            .opacity(display.isOnline ? 1 : 0.62)
        }
    }

    private var controlModeLabel: String {
        switch display.controlMode {
        case .appleNative:
            return "原生"
        case .ddcHardware:
            return "硬件 DDC"
        case .softwareDimming:
            return "软件调光"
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

    private var isToggleDisabled: Bool {
        !model.canEnableExternalOnlyMode && !model.externalOnlyModeRequested
    }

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
                        Text("内置屏一键黑屏")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        DeckBarSwitch(isOn: Binding(
                            get: { model.externalOnlyModeRequested },
                            set: { enabled in
                                guard !enabled || model.canEnableExternalOnlyMode else { return }
                                model.setExternalOnlyMode(enabled: enabled)
                            }
                        ))
                        .disabled(isToggleDisabled)
                    }
                    Text(isToggleDisabled
                         ? "需连接外接显示器后才能启用内置屏黑屏"
                         : "关闭内置屏背光，只使用外接屏。拔掉外接屏或退出 DeckBar 时会自动恢复。")
                        .deckBarSecondaryCaption()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
#endif
