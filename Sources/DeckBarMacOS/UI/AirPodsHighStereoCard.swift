#if os(macOS)
import DeckBarCore
import SwiftUI

struct AirPodsHighStereoCard: View {
    let controller: MacAirPodsHighStereoController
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
                    Text("AirPods 高清开麦")
                        .font(.caption.weight(.bold))
                        .fixedSize()
                    Spacer(minLength: 2)
                    DeckBarPill(text: snapshot.state.badge, color: badgeColor(snapshot.state))
                    Toggle("AirPods 高清开麦", isOn: binding(\.isEnabled))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .disabled(!controller.isSupported)
                }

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
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }

                if let detail = snapshot.state.detail {
                    message(detail, amber: badgeColor(snapshot.state) == DeckBarTheme.amber)
                }

                if controller.microphonePermission == .needsPermission {
                    VStack(alignment: .leading, spacing: 5) {
                        message("允许 DeckBar 使用麦克风后，即可预热 AirPods 的麦克风链路。", amber: true)
                        Button("打开系统设置 · 麦克风", action: controller.openMicrophoneSettings)
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                    }
                } else if controller.microphonePermission == .requesting {
                    message("请在 macOS 弹窗中选择是否允许访问麦克风。", amber: false)
                } else if snapshot.micWarmupFailed {
                    message("麦克风预热暂未就绪。请重新连接耳机后再试。", amber: true)
                }

                DisclosureGroup("更多选项", isExpanded: $showsOptions) {
                    VStack(alignment: .leading, spacing: 7) {
                        option("极速开麦（<100ms）", \.instantMicEnabled)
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
                        Text("适用于搭载苹果芯片且运行 macOS 26 或更新版本的 Mac，以及 AirPods Pro 2 或更新机型、AirPods 4。")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 7)
                    .disabled(!controller.isSupported)
                }
                .font(.caption2)
            }
        }
    }

    private func binding<Value: Equatable>(_ keyPath: WritableKeyPath<AirPodsHighStereoPreferences, Value>) -> Binding<Value> {
        Binding(get: { controller.preferences[keyPath: keyPath] }, set: { controller.set(keyPath, to: $0) })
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
