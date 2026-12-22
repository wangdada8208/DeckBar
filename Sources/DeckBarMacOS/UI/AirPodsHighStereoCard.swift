#if os(macOS)
import DeckBarCore
import SwiftUI

struct AirPodsHighStereoCard: View {
    let controller: MacAirPodsHighStereoController
    var isProUnlocked: Bool = true
    var onUnlockPro: (() -> Void)? = nil
    @State private var showsOptions = false

    var body: some View {
        let snapshot = controller.snapshot
        DeckBarCard(padding: 10) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: DeckBarSymbols.airpodsPro)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DeckBarTheme.cyan)
                        .accessibilityHidden(true)
                    Text(L10n.airpodsCardTitle)
                        .font(.caption.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 2)
                    DeckBarPill(text: snapshot.state.badge, color: badgeColor(snapshot.state))
                    Toggle(L10n.airpodsCardToggle, isOn: binding(\.isEnabled))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .disabled(!controller.isSupported || !isProUnlocked)
                        .help(L10n.airpodsCardToggleHelp)
                }

                Picker(L10n.airpodsCardMicInput, selection: Binding(get: { controller.routingMode }, set: { mode in
                    if isProUnlocked {
                        controller.setRoutingMode(mode)
                    } else {
                        onUnlockPro?()
                    }
                })) {
                    Text(L10n.airpodsCardRoutingFollowSystem).tag(MicrophoneInputRoutingMode.followSystem)
                    Text(L10n.airpodsCardRoutingBuiltIn).tag(MicrophoneInputRoutingMode.preferBuiltIn)
                    Text(L10n.airpodsCardRoutingHeadset).tag(MicrophoneInputRoutingMode.preferHeadset)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .disabled(!isProUnlocked)

                if !isProUnlocked {
                    HStack(spacing: 6) {
                        DeckBarPill(text: "Pro", color: DeckBarTheme.amber)
                        Text(L10n.airpodsCardProPrompt)
                            .deckBarSecondaryCaption2()
                        Spacer()
                        Button(L10n.airpodsCardActivate) {
                            onUnlockPro?()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.airpodsCardCurrentInput(controller.inputName ?? L10n.airpodsCardNoMic))
                        .lineLimit(1)
                    Text(controller.routeFailed ? L10n.airpodsCardRouteFailed : routingHint)
                        .foregroundStyle(controller.routeFailed ? DeckBarTheme.amber : Color.secondary)
                }
                .font(.caption2)

                if let selected = snapshot.devices.first(where: { $0.id == snapshot.selectedUID }) {
                    HStack(spacing: 8) {
                        if snapshot.devices.count > 1 {
                            Picker(L10n.airpodsCardHeadsetPicker, selection: Binding(
                                get: { snapshot.selectedUID },
                                set: { controller.set(\.selectedHeadsetUID, to: $0) }
                            )) {
                                ForEach(snapshot.devices) { device in
                                    Text(device.name).tag(Optional(device.id))
                                }
                            }
                            .labelsHidden()
                            .controlSize(.small)
                        } else {
                            Text(selected.name).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Text(selected.sampleRate ?? L10n.airpodsCardSampleRateUnknown).monospacedDigit()
                    }
                    .deckBarSecondaryCaption2()
                } else if let name = controller.headsetName {
                    Text(name).lineLimit(1).deckBarSecondaryCaption2()
                }

                if let detail = snapshot.state.detail {
                    message(detail, amber: badgeColor(snapshot.state) == DeckBarTheme.amber)
                }

                if controller.microphonePermission == .needsPermission {
                    VStack(alignment: .leading, spacing: 5) {
                        message(L10n.airpodsCardMicPermissionNeeded, amber: true)
                        Button(L10n.airpodsCardOpenMicSettings, action: controller.openMicrophoneSettings)
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                    }
                } else if controller.microphonePermission == .requesting {
                    message(L10n.airpodsCardMicPermissionPrompt, amber: false)
                } else if snapshot.micWarmupFailed {
                    message(L10n.airpodsCardMicNotReady, amber: true)
                }

                DisclosureGroup(L10n.airpodsCardMoreOptions, isExpanded: $showsOptions) {
                    VStack(alignment: .leading, spacing: 7) {
                        option(L10n.airpodsCardInstantMic, \.instantMicEnabled)
                            .disabled(controller.routingMode == .preferBuiltIn)
                        Picker(L10n.airpodsCardIdlePause, selection: binding(\.idlePauseMinutes)) {
                            ForEach(AirPodsHighStereoPreferences.idleOptions, id: \.self) { minutes in
                                Text(minutes == 0 ? L10n.commonOff : L10n.commonMinutes(minutes)).tag(minutes)
                            }
                        }
                        .controlSize(.small)
                        option(L10n.airpodsCardKeepActivePlaying, \.keepActiveWhilePlaying)
                        option(L10n.airpodsCardAutoEnableConnect, \.autoEnableOnConnect)
                        option(L10n.airpodsCardPauseOnSleep, \.pauseOnSleep)
                        option(L10n.airpodsCardPauseOnLock, \.pauseOnScreenLock)
                        Text(L10n.airpodsCardFooterNote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 7)
                    .disabled(!controller.isSupported || !isProUnlocked)
                }
                .font(.caption2)
            }
        }
    }

    private var routingHint: String {
        switch controller.routingMode {
        case .followSystem: L10n.airpodsCardHintFollowSystem
        case .preferBuiltIn: L10n.airpodsCardHintBuiltIn
        case .preferHeadset: L10n.airpodsCardHintHeadset
        }
    }

    private func binding<Value: Equatable>(_ keyPath: WritableKeyPath<AirPodsHighStereoPreferences, Value>) -> Binding<Value> {
        Binding(
            get: { controller.preferences[keyPath: keyPath] },
            set: { newValue in
                guard isProUnlocked else {
                    onUnlockPro?()
                    return
                }
                controller.set(keyPath, to: newValue)
            }
        )
    }

    private func option(_ title: String, _ keyPath: WritableKeyPath<AirPodsHighStereoPreferences, Bool>) -> some View {
        Toggle(title, isOn: binding(keyPath))
            .toggleStyle(.switch)
            .controlSize(.small)
    }

    private func badgeColor(_ state: AirPodsHighStereoState) -> Color {
        switch state {
        case .highStereo: DeckBarTheme.green
        case .blockedByBluetoothHID, .lowStereo, .mono, .transitionFailed: DeckBarTheme.amber
        case .waitingForPlayback, .waitingForMic, .preparing: DeckBarTheme.cyan
        default: .secondary
        }
    }

    private func message(_ text: String, amber: Bool) -> some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(amber ? DeckBarTheme.amber : .secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background((amber ? DeckBarTheme.amber : Color.secondary).opacity(0.11),
                        in: RoundedRectangle(cornerRadius: 7))
    }
}
#endif
