#if os(macOS)
import DeckBarCore
import SwiftUI

struct AirPodsHighStereoCard: View {
    let controller: MacAirPodsHighStereoController
    var isProUnlocked: Bool = true
    var onUnlockPro: (() -> Void)? = nil
    var isOptionsExpanded: Binding<Bool>? = nil
    @State private var localShowsOptions = false

    var body: some View {
        let snapshot = controller.snapshot
        DeckBarCard(padding: 10) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: DeckBarSymbols.airpodsPro)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(DeckBarTheme.cyan)
                        .accessibilityHidden(true)
                    Text("耳机高音质与麦克风")
                        .font(.caption.weight(.bold))
                        .fixedSize()
                    Spacer(minLength: 2)
                    DeckBarPill(text: snapshot.state.badge, color: badgeColor(snapshot.state))
                    Toggle("高清开麦", isOn: binding(\.isEnabled))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .disabled(!controller.isSupported || !isProUnlocked)
                        .help("在支持的蓝牙耳机上启用高清开麦；麦克风输入调度适用于蓝牙、有线 3.5mm 及 USB-C/USB 耳机。")
                }

                Picker("麦克风输入", selection: Binding(get: { controller.routingMode }, set: { mode in
                    if isProUnlocked {
                        controller.setRoutingMode(mode)
                    } else {
                        onUnlockPro?()
                    }
                })) {
                    Text("跟随系统").tag(MicrophoneInputRoutingMode.followSystem)
                    Text("始终电脑麦").tag(MicrophoneInputRoutingMode.preferBuiltIn)
                    Text("始终耳机麦").tag(MicrophoneInputRoutingMode.preferHeadset)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .disabled(!isProUnlocked)

                if !isProUnlocked {
                    HStack(spacing: 6) {
                        DeckBarPill(text: "Pro", color: DeckBarTheme.amber)
                        Text("升级 Pro 解锁高音质保护与三档麦克风调度")
                            .deckBarSecondaryCaption2()
                        Spacer()
                        Button("激活") {
                            onUnlockPro?()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("当前输入：\(controller.inputName ?? "暂无可用麦克风")")
                        .lineLimit(1)
                    Text(controller.routeFailed ? "切换失败，请检查系统声音设置。" : routingHint)
                        .foregroundStyle(controller.routeFailed ? DeckBarTheme.amber : Color.secondary)
                }
                .font(.caption2)

                if let selected = snapshot.devices.first(where: { $0.id == snapshot.selectedUID }) {
                    HStack(spacing: 8) {
                        if snapshot.devices.count > 1 {
                            Picker("耳机", selection: Binding(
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
                        Text(selected.sampleRate ?? "采样率未知").monospacedDigit()
                    }
                    .deckBarSecondaryCaption2()
                } else if let name = controller.headsetName {
                    Text(name).lineLimit(1).deckBarSecondaryCaption2()
                }

                if let detail = snapshot.state.detail {
                    message(detail, amber: badgeColor(snapshot.state) == DeckBarTheme.amber)
                } else if let wiredName = controller.wiredHeadsetName, snapshot.devices.isEmpty,
                          snapshot.state == .off || snapshot.state == .unavailable {
                    message("已连接 \(wiredName)，无需蓝牙高清保护，仅支持麦克风切换。", amber: false)
                }

                if controller.microphonePermission == .needsPermission {
                    VStack(alignment: .leading, spacing: 5) {
                        message("允许 DeckBar 使用麦克风后，即可预热耳机的麦克风链路。", amber: true)
                        Button("打开系统设置 · 麦克风", action: controller.openMicrophoneSettings)
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                    }
                } else if controller.microphonePermission == .requesting {
                    message("请在 macOS 弹窗中选择是否允许访问麦克风。", amber: false)
                } else if snapshot.micWarmupFailed {
                    message("麦克风预热暂未就绪。请重新连接耳机后再试。", amber: true)
                }

                DisclosureGroup("更多选项", isExpanded: isOptionsExpanded ?? $localShowsOptions) {
                    VStack(alignment: .leading, spacing: 7) {
                        option("极速开麦", \.instantMicEnabled)
                            .disabled(controller.routingMode == .preferBuiltIn)
                        Picker("空闲自动暂停", selection: binding(\.idlePauseMinutes)) {
                            ForEach(AirPodsHighStereoPreferences.idleOptions, id: \.self) { minutes in
                                Text(minutes == 0 ? "关闭" : "\(minutes) 分钟").tag(minutes)
                            }
                        }
                        .controlSize(.small)
                        option("播放音频时保持开启", \.keepActiveWhilePlaying)
                        option("连接耳机自动开启", \.autoEnableOnConnect)
                        option("休眠时暂停", \.pauseOnSleep)
                        option("锁屏时暂停", \.pauseOnScreenLock)
                        Text("输入调度适用于蓝牙、有线 3.5mm 及 USB-C/USB 耳机。高清开麦需苹果芯片、macOS 26 及支持该格式的蓝牙耳机。")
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
        case .followSystem: "系统选择输入。使用电脑麦可避免通话时耳机降质。"
        case .preferBuiltIn: "优先内置麦克风，保持耳机播放音质。"
        case .preferHeadset: "耳机麦优先于音质，断开后尝试使用电脑麦。"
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
