#if os(macOS)
import AppKit
import DeckBarCore
import SwiftUI

struct OnboardingView: View {
    @ObservedObject var model: DeckBarAppModel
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
        VStack(spacing: 15) {
            Spacer(minLength: 2)
            MenuBarHint()
            OnboardingAppIcon()

            VStack(spacing: 6) {
                Text("欢迎使用 DeckBar")
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                Text("显示器、系统状态、接口和 Agent 额度，都收进一个清爽的菜单栏控制中心。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                CapabilityTile(title: "显示控制", detail: "亮度、音量、息屏", systemImage: "display", color: DeckBarTheme.accent)
                CapabilityTile(title: "系统仪表盘", detail: "CPU、内存、网速", systemImage: "cpu", color: DeckBarTheme.green)
                CapabilityTile(title: "接口体检", detail: "速率、供电、视频", systemImage: "cable.connector", color: DeckBarTheme.violet)
                CapabilityTile(title: "额度中心", detail: "本地 Agent 余量", systemImage: "brain.head.profile", color: DeckBarTheme.amber)
            }
            Spacer(minLength: 2)
        }
    }

    private var customizationStep: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DeckBarTheme.cardSpacing) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("先调成你喜欢的样子")
                        .font(.system(size: 21, weight: .bold, design: .rounded))
                    Text("这些设置以后随时可以在齿轮页里修改。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                DeckBarCard {
                    HStack(spacing: 10) {
                        Image(systemName: "power")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(DeckBarTheme.green)
                            .frame(width: 30, height: 30)
                            .background(DeckBarTheme.green.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("开机自动启动")
                                .font(.subheadline.weight(.semibold))
                            Text("登录 Mac 后自动常驻菜单栏。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { model.launchAtLogin },
                            set: { model.toggleLaunchAtLogin($0) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }
                }

                DeckBarCard {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Image(systemName: "menubar.rectangle")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(DeckBarTheme.accent)
                                .frame(width: 30, height: 30)
                                .background(DeckBarTheme.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("菜单栏实时信息")
                                    .font(.subheadline.weight(.semibold))
                                Text("选择要常驻显示的指标。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { model.showsMenuBarSummary },
                                set: { model.setShowsMenuBarSummary($0) }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                        }

                        Divider()
                            .opacity(0.35)

                        ForEach(MenuBarMetric.allCases, id: \.defaultsKey) { item in
                            Toggle(item.title, isOn: menuBarMetricBinding(item))
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .font(.subheadline)
                                .disabled(!model.showsMenuBarSummary)
                        }

                        menuBarPreview
                    }
                }
            }
            .padding(.vertical, 2)
        }
        .scrollIndicators(.hidden)
    }

    private var permissionStep: some View {
        VStack(spacing: 13) {
            Spacer(minLength: 5)
            VStack(spacing: 6) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(DeckBarTheme.green)
                Text("权限与小贴士")
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                Text("DeckBar 默认只做必要的事，并把敏感操作说清楚。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            VStack(spacing: 8) {
                PermissionRow(
                    title: "亮度、音量和息屏",
                    detail: "开箱即用。外接屏优先走硬件控制，不支持时才会用软件调光。",
                    systemImage: "sun.max.fill",
                    color: DeckBarTheme.amber
                )
                PermissionRow(
                    title: "合盖运行",
                    detail: "需要安装并授权系统助手。低电量或过热时会自动解除保护。",
                    systemImage: "laptopcomputer",
                    color: DeckBarTheme.violet
                )
                PermissionRow(
                    title: "Agent 额度",
                    detail: "只读取本地客户端公开显示的额度信息，不读取、不上传任何密钥。",
                    systemImage: "lock.fill",
                    color: DeckBarTheme.green
                )
            }
            Spacer(minLength: 5)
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
                .font(.caption2)
                .foregroundStyle(.secondary)
            HStack {
                Image(systemName: "menubar.rectangle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
        let liveText = model.menuBarSummaryText
        if !liveText.isEmpty {
            return liveText
        }
        var parts: [String] = []
        if model.showsMenuBarSummary {
            if model.menuBarShowsCPU { parts.append("CPU 12%") }
            if model.menuBarShowsNetwork { parts.append("↓128 KB/s") }
            if model.menuBarShowsMemory { parts.append("M 46%") }
            if model.menuBarShowsTemperature { parts.append("52°C") }
            if model.menuBarShowsQuota { parts.append("🤖 86%") }
        }
        return parts.isEmpty ? "未选择常驻指标" : parts.joined(separator: " ")
    }

    private func menuBarMetricBinding(_ item: MenuBarMetric) -> Binding<Bool> {
        Binding(
            get: {
                switch item {
                case .cpu: model.menuBarShowsCPU
                case .network: model.menuBarShowsNetwork
                case .memory: model.menuBarShowsMemory
                case .temperature: model.menuBarShowsTemperature
                case .quota: model.menuBarShowsQuota
                }
            },
            set: { enabled in
                model.setMenuBarItem(item, enabled: enabled)
            }
        )
    }

    private func finish() {
        model.completeOnboarding()
        onFinished()
    }
}


private struct OnboardingAppIcon: View {
    var body: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .aspectRatio(1, contentMode: .fit)
            .frame(width: 66, height: 66)
            .shadow(color: DeckBarTheme.accent.opacity(0.28), radius: 10, x: 0, y: 4)
    }
}

private struct MenuBarHint: View {
    var body: some View {
        VStack(spacing: 2) {
            Image(systemName: "arrowtriangle.up.fill")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(DeckBarTheme.accent)
            HStack(spacing: 5) {
                Spacer()
                Text("我常驻在右上角菜单栏")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                Image(systemName: "menubar.rectangle")
                    .font(.caption)
                    .foregroundStyle(DeckBarTheme.accent)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.07), in: Capsule())
        }
    }
}

private struct CapabilityTile: View {
    let title: String
    let detail: String
    let systemImage: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 28, height: 28)
                .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            Text(title)
                .font(.caption.weight(.bold))
            Text(detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(DeckBarTheme.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(DeckBarTheme.cardStroke, lineWidth: 0.8)
        )
    }
}

private struct PermissionRow: View {
    let title: String
    let detail: String
    let systemImage: String
    let color: Color

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(color)
                .frame(width: 29, height: 29)
                .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.weight(.bold))
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DeckBarTheme.cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(DeckBarTheme.cardStroke, lineWidth: 0.8)
        )
    }
}
#endif
