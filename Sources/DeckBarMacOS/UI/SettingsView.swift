#if os(macOS)
import AppKit
import DeckBarCore
import SwiftUI

struct SettingsView: View {
    let model: DeckBarAppModel
    let onBack: () -> Void
    let onShowOnboarding: () -> Void
    @State private var gitHubTokenInput = ""
    @State private var showsTokenEditor = false

    var body: some View {
        VStack(spacing: DeckBarTheme.cardSpacing) {
            header
                .fixedSize(horizontal: false, vertical: true)

            ScrollView {
                VStack(alignment: .leading, spacing: DeckBarTheme.cardSpacing) {
                    startupSection
                    menuBarSection
                    clipboardSection
                    updateSection
                    helpSection
                    aboutSection
                }
                .padding(.horizontal, 1)
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
        }
        .onAppear {
            model.refreshUpdateAuthenticationStatus()
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button(action: onBack) {
                HStack(spacing: 4) {
                    Image(systemName: DeckBarSymbols.back)
                        .font(.system(size: 10, weight: .bold))
                    Text("返回")
                        .font(.caption.weight(.semibold))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .contentShape(Capsule())
                .deckBarGlass(in: Capsule(), interactive: true)
            }
            .buttonStyle(DeckBarPressButtonStyle())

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
        SettingsSection(title: "启动", systemImage: DeckBarSymbols.power, color: DeckBarTheme.green) {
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
        SettingsSection(title: "菜单栏信息", systemImage: DeckBarSymbols.appMenuBar, color: DeckBarTheme.accent) {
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

                Toggle("显示 DeckBar 图标", isOn: Binding(
                    get: { model.menuBarShowsIcon },
                    set: { model.setMenuBarShowsIcon($0) }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.subheadline)
                .disabled(!model.showsMenuBarSummary || model.enabledMenuBarMetrics.isEmpty)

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

    private var clipboardSection: some View {
        SettingsSection(title: "剪贴板与快捷键", systemImage: DeckBarSymbols.clipboard, color: DeckBarTheme.cyan) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("启用剪贴板历史记录")
                            .font(.subheadline.weight(.semibold))
                        Text("自动跳过密码应用与隐私标记内容。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { model.clipboardSettings.isRecordingEnabled },
                        set: { model.setClipboardRecordingEnabled($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }

                Divider().opacity(0.35)

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("全局快捷键呼出剪贴板（⌘⇧V）")
                            .font(.subheadline.weight(.semibold))
                        Text("无需辅助功能权限即可打开剪贴板页。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { model.clipboardSettings.hotKeyEnabled },
                        set: { model.setClipboardHotKeyEnabled($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }

                Divider().opacity(0.35)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("点击条目后直接粘贴")
                                .font(.subheadline.weight(.semibold))
                            Text("已授权辅助功能时自动粘贴；未授权则仅复制。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { model.clipboardSettings.pasteOnSelectEnabled },
                            set: { model.setClipboardPasteOnSelectEnabled($0) }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }

                    if model.clipboardSettings.pasteOnSelectEnabled && !model.isAccessibilityTrusted {
                        HStack(spacing: 8) {
                            Text("尚未获得辅助功能权限，当前仅复制到剪贴板")
                                .font(.caption2)
                                .foregroundStyle(DeckBarTheme.amber)
                            Spacer()
                            Button("前往授权") {
                                model.openAccessibilitySettings()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                }
            }
        }
    }

    private var updateSection: some View {
        SettingsSection(title: "应用更新", systemImage: DeckBarSymbols.update, color: DeckBarTheme.green) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 9) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("当前版本")
                            .font(.subheadline.weight(.semibold))
                        Text(model.currentVersionDisplay)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        model.checkForUpdates(manual: true)
                    } label: {
                        HStack(spacing: 5) {
                            if case .checking = model.updateState {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: DeckBarSymbols.refresh)
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            Text("检查更新")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isCheckingForUpdates)
                }

                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: updateStatusSymbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(updateStatusColor)
                        .frame(width: 18)
                    Text(updateStatusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                }

                if case .available(let update) = model.updateState {
                    VStack(alignment: .leading, spacing: 7) {
                        Divider()
                            .opacity(0.35)
                        HStack {
                            Text("新版本 v\(update.version)")
                                .font(.subheadline.weight(.bold))
                            Spacer()
                            Button("一键更新") {
                                model.installAvailableUpdate()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .tint(DeckBarTheme.accent)
                        }
                        Text(update.releaseNotes.isEmpty ? "暂无更新说明。" : update.releaseNotes)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if case .downloading(_, let progress) = model.updateState {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("正在下载 \(Int((progress * 100).rounded()))%")
                            .font(.caption.weight(.semibold))
                        ProgressView(value: min(1, max(0, progress)))
                            .progressViewStyle(.linear)
                            .tint(DeckBarTheme.accent)
                    }
                } else if case .verifying = model.updateState {
                    inProgressRow(text: "正在校验文件完整性…")
                } else if case .installing = model.updateState {
                    inProgressRow(text: "正在安装并重启…")
                }

                Divider()
                    .opacity(0.35)

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("启动时自动检查更新")
                            .font(.subheadline.weight(.semibold))
                        Text("每 6 小时安静检查一次。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { model.autoCheckUpdates },
                        set: { model.setAutoCheckUpdates($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }

                Divider()
                    .opacity(0.35)

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: DeckBarSymbols.key)
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(DeckBarTheme.violet)
                            .frame(width: 20, height: 20)
                            .background(DeckBarTheme.violet.opacity(0.13), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            Text("私有仓库凭据")
                                .font(.subheadline.weight(.semibold))
                            Text("只用于访问 GitHub 更新，不会写入日志。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        DeckBarPill(text: updateAuthBadgeText, color: updateAuthBadgeColor)
                    }

                    DisclosureGroup(isExpanded: $showsTokenEditor) {
                        VStack(alignment: .leading, spacing: 7) {
                            SecureField("粘贴个人访问令牌", text: $gitHubTokenInput)
                                .textFieldStyle(.roundedBorder)
                                .font(.caption)
                            HStack(spacing: 8) {
                                Button("保存到钥匙串") {
                                    model.saveGitHubToken(gitHubTokenInput)
                                    gitHubTokenInput = ""
                                    showsTokenEditor = false
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(gitHubTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                                Button("清除已存令牌") {
                                    model.clearGitHubToken()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                Spacer()
                            }
                        }
                        .padding(.top, 5)
                    } label: {
                        Text("个人访问令牌（可选）")
                            .font(.caption.weight(.medium))
                    }
                    .tint(.secondary)
                }
            }
        }
    }

    private var isCheckingForUpdates: Bool {
        if case .checking = model.updateState { return true }
        return false
    }

    private func inProgressRow(text: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(text)
                .font(.caption.weight(.semibold))
            ProgressView()
                .progressViewStyle(.linear)
                .tint(DeckBarTheme.accent)
        }
    }

    private var updateStatusSymbol: String {
        switch model.updateState {
        case .idle: DeckBarSymbols.refresh
        case .checking: DeckBarSymbols.refresh
        case .upToDate: DeckBarSymbols.checkmarkCircle
        case .available: DeckBarSymbols.updateAvailable
        case .downloading: DeckBarSymbols.download
        case .verifying: DeckBarSymbols.verified
        case .installing: DeckBarSymbols.updateInProgress
        case .failed: DeckBarSymbols.warningFill
        }
    }

    private var updateStatusColor: Color {
        switch model.updateState {
        case .upToDate: DeckBarTheme.green
        case .available, .downloading, .verifying, .installing: DeckBarTheme.accent
        case .failed: DeckBarTheme.amber
        case .idle, .checking: .secondary
        }
    }

    private var updateStatusText: String {
        switch model.updateState {
        case .idle:
            return "尚未检查更新。"
        case .checking:
            return "正在检查更新…"
        case .upToDate(let checkedAt):
            return "已是最新版本。上次检查 \(checkedAt.formatted(date: .omitted, time: .shortened))。"
        case .available(let update):
            return "发现新版本 v\(update.version)。"
        case .downloading(_, let progress):
            return "正在下载更新，已完成 \(Int((progress * 100).rounded()))%。"
        case .verifying:
            return "正在校验文件完整性。"
        case .installing:
            return "正在安装并准备重启。"
        case .failed(let message):
            return message
        }
    }

    private var updateAuthBadgeText: String {
        switch model.updateAuthSource {
        case .ghCLI:
            return "已自动检测到本机 gh 登录"
        case .keychainToken:
            return "已使用钥匙串令牌"
        case .environmentToken:
            return "已使用环境令牌"
        case .none:
            return "公开仓库模式"
        }
    }

    private var updateAuthBadgeColor: Color {
        switch model.updateAuthSource {
        case .ghCLI, .keychainToken, .environmentToken:
            return DeckBarTheme.green
        case .none:
            return .secondary
        }
    }

    private var helpSection: some View {
        SettingsSection(title: "帮助", systemImage: DeckBarSymbols.help, color: DeckBarTheme.violet) {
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
        SettingsSection(title: "关于", systemImage: DeckBarSymbols.info, color: DeckBarTheme.amber) {
            VStack(spacing: 9) {
                HStack {
                    DeckBarMiniBadge(size: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("DeckBar")
                            .font(.subheadline.weight(.bold))
                        Text(model.currentVersionDisplay)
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
