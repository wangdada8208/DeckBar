#if os(macOS)
import AppKit
import DeckBarCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: DeckBarAppModel
    let onBack: () -> Void
    let onShowOnboarding: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            header

            ScrollView {
                VStack(alignment: .leading, spacing: DeckBarTheme.cardSpacing) {
                    startupSection
                    menuBarSection
                    helpSection
                    aboutSection
                }
                .padding(.horizontal, 1)
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button(action: onBack) {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 10, weight: .bold))
                    Text("返回")
                        .font(.caption.weight(.semibold))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(DeckBarTheme.quietFill, in: Capsule())
            }
            .buttonStyle(.plain)

            Spacer()
            Text("设置")
                .font(.headline)
            Spacer()
            Color.clear
                .frame(width: 54, height: 24)
        }
        .frame(height: 30)
    }

    private var startupSection: some View {
        SettingsSection(title: "启动", systemImage: "power", color: DeckBarTheme.green) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("开机自动启动")
                        .font(.subheadline.weight(.semibold))
                    Text("登录这台 Mac 后自动打开 DeckBar。")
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
    }

    private var menuBarSection: some View {
        SettingsSection(title: "菜单栏信息", systemImage: "menubar.rectangle", color: DeckBarTheme.accent) {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("显示实时摘要")
                            .font(.subheadline.weight(.semibold))
                        Text("关闭后只保留 DeckBar 图标。")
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
            }
        }
    }

    private var helpSection: some View {
        SettingsSection(title: "帮助", systemImage: "questionmark.circle", color: DeckBarTheme.violet) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("重新查看使用引导")
                        .font(.subheadline.weight(.semibold))
                    Text("重新介绍菜单栏入口、常用设置和权限说明。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("打开") {
                    model.resetOnboarding()
                    onShowOnboarding()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private var aboutSection: some View {
        SettingsSection(title: "关于", systemImage: "info.circle", color: DeckBarTheme.amber) {
            VStack(spacing: 9) {
                HStack {
                    DeckBarMiniBadge(size: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("DeckBar")
                            .font(.subheadline.weight(.bold))
                        Text("v0.2.0（build 2）")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                Divider()
                    .opacity(0.35)

                HStack {
                    Text("不再使用 DeckBar 时，可以在这里退出。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("退出 DeckBar") {
                        NSApp.terminate(nil)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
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
}

private struct SettingsSection<Content: View>: View {
    let title: String
    let systemImage: String
    let color: Color
    @ViewBuilder let content: Content

    var body: some View {
        DeckBarCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: systemImage)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(color)
                        .frame(width: 20, height: 20)
                        .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    Text(title)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                content
            }
        }
    }
}
#endif
