#if os(macOS)
import AppKit
import DeckBarCore
import SwiftUI

struct DeckBarPopoverView: View {
    @ObservedObject var model: DeckBarAppModel

    var body: some View {
        VStack(spacing: 10) {
            QuickActionsView(model: model)
            TabView {
                DisplayTabView(model: model)
                    .tabItem { Label("显示", systemImage: "display") }
                SystemTabView(model: model)
                    .tabItem { Label("系统", systemImage: "cpu") }
                PlaceholderTabView(
                    title: "接口",
                    systemImage: "cable.connector",
                    version: "V2",
                    message: "Type-C 协议、速率、供电和视频通道识别将在 V2 启用。V1 不显示猜测数据。"
                )
                .tabItem { Label("接口", systemImage: "cable.connector") }
                PlaceholderTabView(
                    title: "额度",
                    systemImage: "brain.head.profile",
                    version: "V3",
                    message: "本地 Agent 额度面板将在 V3 启用。V1 不读取账号目录，也不显示假数据。"
                )
                .tabItem { Label("额度", systemImage: "brain.head.profile") }
            }
            .frame(minHeight: 390)
            FooterView(model: model)
        }
        .padding(12)
        .frame(width: 380, height: 560)
        .background(VisualEffectBackground())
    }
}

private struct QuickActionsView: View {
    @ObservedObject var model: DeckBarAppModel

    var body: some View {
        HStack(spacing: 8) {
            Button {
                model.sleepDisplaysKeepingSystemAwake()
            } label: {
                Label("一键息屏", systemImage: "display.slash")
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .help("熄灭屏幕，同时保持系统继续运行")

            Menu {
                Button("关闭") { model.setKeepAwakeOff() }
                Divider()
                Button("15 分钟") { model.setKeepAwakeMinutes(15) }
                Button("1 小时") { model.setKeepAwakeMinutes(60) }
                Button("4 小时") { model.setKeepAwakeMinutes(240) }
                Button("永久") { model.setKeepAwakeIndefinite() }
                Divider()
                Button("直到电量低于 20%") { model.setKeepAwakeUntilBatteryBelow(20) }
            } label: {
                Label("永不休眠", systemImage: model.state.powerKeep.preventIdleSleep == .off ? "moon.zzz" : "bolt.fill")
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .menuStyle(.borderlessButton)
            .help("当前：\(model.keepAwakeDescription)")
        }
    }
}

private struct DisplayTabView: View {
    @ObservedObject var model: DeckBarAppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Button("同步亮度") { model.synchronizeBrightness() }
                        .help("把外接屏亮度同步到所有在线显示器")
                    Spacer()
                    Button("刷新") { model.refreshDisplays() }
                }

                if model.state.displays.isEmpty {
                    ContentUnavailableView("未找到显示器", systemImage: "display", description: Text("点刷新重新枚举。"))
                }

                ForEach(model.state.displays) { display in
                    DisplayRow(display: display, model: model)
                }

                Divider()

                Toggle("只用外接屏（黑掉内置屏）", isOn: Binding(
                    get: { model.state.externalOnlyModeRequested },
                    set: { model.setExternalOnlyMode(enabled: $0) }
                ))
                .toggleStyle(.switch)
                Text("拔掉外接屏时会自动恢复内置屏。应用退出时黑色遮罩也会消失。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if let error = model.state.displayError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 8)
        }
    }
}

private struct DisplayRow: View {
    let display: DisplayItem
    @ObservedObject var model: DeckBarAppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: display.isBuiltIn ? "laptopcomputer" : "display")
                Text(display.name)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                Text(controlModeLabel)
                    .font(.caption)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
            }

            CommittedLevelSlider(
                title: "亮度",
                systemImage: "sun.max",
                level: display.brightness,
                onCommit: { model.setBrightness(displayID: display.id, value: $0) }
            )

            if let volume = display.volume {
                CommittedLevelSlider(
                    title: "音量",
                    systemImage: "speaker.wave.2",
                    level: volume,
                    onCommit: { model.setVolume(displayID: display.id, value: $0) }
                )
                Toggle("静音", isOn: Binding(
                    get: { display.isMuted },
                    set: { model.setMuted(displayID: display.id, muted: $0) }
                ))
                .toggleStyle(.checkbox)
                .font(.caption)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var controlModeLabel: String {
        switch display.controlMode {
        case .appleNative: "原生"
        case .ddcHardware: "硬件 DDC"
        case .softwareDimming: "软件调光"
        }
    }
}

private struct CommittedLevelSlider: View {
    let title: String
    let systemImage: String
    let onCommit: (Double) -> Void
    @State private var value: Double

    init(title: String, systemImage: String, level: NormalizedLevel, onCommit: @escaping (Double) -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.onCommit = onCommit
        _value = State(initialValue: level.value)
    }

    var body: some View {
        HStack(spacing: 8) {
            Label(title, systemImage: systemImage)
                .font(.caption)
                .frame(width: 58, alignment: .leading)
            Slider(value: $value, in: 0...1) { editing in
                if !editing {
                    onCommit(value)
                }
            }
            Text("\(Int((value * 100).rounded()))%")
                .font(.caption.monospacedDigit())
                .frame(width: 38, alignment: .trailing)
        }
    }
}

private struct PlaceholderTabView: View {
    let title: String
    let systemImage: String
    let version: String
    let message: String

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: systemImage)
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text("\(title) · \(version) 开发中")
                .font(.headline)
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct FooterView: View {
    @ObservedObject var model: DeckBarAppModel

    var body: some View {
        HStack(spacing: 8) {
            if let battery = model.state.batteryStatus {
                Label(batteryText(battery), systemImage: battery.isCharging ? "battery.100.bolt" : "battery.50")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("DeckBar V1")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let errorMessage = model.errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(1)
                    .help(errorMessage)
            }
            Menu {
                Toggle("开机自启动", isOn: Binding(
                    get: { model.launchAtLogin },
                    set: { model.toggleLaunchAtLogin($0) }
                ))
                Toggle("状态栏摘要", isOn: Binding(
                    get: { model.showsMenuBarSummary },
                    set: { model.setShowsMenuBarSummary($0) }
                ))
                Divider()
                ForEach(MenuBarMetric.allCases, id: \.self) { item in
                    Toggle(item.title, isOn: Binding(
                        get: { isItemEnabled(item) },
                        set: { model.setMenuBarItem(item, enabled: $0) }
                    ))
                }
            } label: {
                Image(systemName: "gearshape")
            }
            .menuStyle(.borderlessButton)
            .frame(width: 28)
        }
    }

    private func batteryText(_ battery: BatteryStatus) -> String {
        guard let percentage = battery.percentage else { return "无内置电池" }
        return battery.isCharging ? "电量 \(percentage.value)% · 充电中" : "电量 \(percentage.value)%"
    }

    private func isItemEnabled(_ item: MenuBarMetric) -> Bool {
        switch item {
        case .cpu: model.menuBarShowsCPU
        case .network: model.menuBarShowsNetwork
        case .memory: model.menuBarShowsMemory
        case .temperature: model.menuBarShowsTemperature
        }
    }
}

private struct VisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
#endif
