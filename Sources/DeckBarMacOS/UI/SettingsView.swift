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
    @State private var licenseKeyInput = ""

    var body: some View {
        VStack(spacing: DeckBarTheme.cardSpacing) {
            header
                .fixedSize(horizontal: false, vertical: true)

            ScrollView {
                VStack(alignment: .leading, spacing: DeckBarTheme.cardSpacing) {
                    proLicenseSection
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
            model.refreshLaunchAtLoginStatus()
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

    private var proLicenseSection: some View {
        SettingsSection(title: "DeckBar Pro", systemImage: DeckBarSymbols.key, color: model.isProUnlocked ? DeckBarTheme.green : DeckBarTheme.amber) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    DeckBarTextPair(
                        title: model.isProUnlocked ? "已激活 DeckBar Pro" : "当前为免费版",
                        detail: proStatusDetail,
                        prominent: true
                    )
                    Spacer()
                    DeckBarPill(
                        text: model.isProUnlocked ? "Pro" : "Free",
                        color: model.isProUnlocked ? DeckBarTheme.green : .secondary
                    )
                }

                if model.isProUnlocked {
                    if model.licenseController.currentLicense != nil {
                        HStack(spacing: 8) {
                            Button("注销本机密钥") {
                                model.deactivateProLicense()
                                licenseKeyInput = ""
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            Spacer()
                        }
                    }
                } else {
                    TextField("粘贴 DECKBAR-PRO- 密钥", text: $licenseKeyInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption.monospaced())
                        .onSubmit(activateLicense)

                    if let error = model.licenseController.activationError {
                        Text(error)
                            .font(.caption2)
                            .foregroundStyle(DeckBarTheme.amber)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: 8) {
                        Button("激活", action: activateLicense)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .tint(DeckBarTheme.accent)
                            .disabled(licenseKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Button("前往官网 ¥30 买断") {
                            model.openProPurchasePage()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        Spacer()
                    }
                }
            }
        }
    }

    private var proStatusDetail: String {
        if let license = model.licenseController.currentLicense {
            return "授权邮箱：\(license.maskedEmail) · 永久解锁全部功能"
        }
        if !model.licenseController.isGateEnforced {
            return "源码自编译模式，已启用全部功能。"
        }
        return "免费版包含基础监控、软件调光、20 条剪贴板与一键更新。"
    }

    private func activateLicense() {
        let key = licenseKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        if model.activateProLicense(key) {
            licenseKeyInput = ""
        }
    }

    private var startupSection: some View {
        SettingsSection(title: "启动", systemImage: DeckBarSymbols.power, color: DeckBarTheme.green) {
            DeckBarSettingToggle(
                title: "开机自动启动",
                detail: "登录这台 Mac 后自动打开 DeckBar（首次安装默认开启，可随时关闭）。",
                isOn: Binding(get: { model.launchAtLogin }, set: { model.toggleLaunchAtLogin($0) })
            )
        }
    }

    private var menuBarSection: some View {
        SettingsSection(title: "菜单栏信息", systemImage: DeckBarSymbols.appMenuBar, color: DeckBarTheme.accent) {
            VStack(alignment: .leading, spacing: 9) {
                DeckBarSettingToggle(
                    title: "显示实时摘要",
                    detail: "关闭后只保留 DeckBar 图标。",
                    isOn: Binding(get: { model.showsMenuBarSummary }, set: { model.setShowsMenuBarSummary($0) })
                )

                Divider()
                    .opacity(0.35)

                Toggle("显示 DeckBar 图标", isOn: Binding(
                    get: { model.menuBarShowsIcon },
                    set: { model.setMenuBarShowsIcon($0) }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.subheadline)
                .disabled(!model.showsMenuBarSummary || model.effectiveEnabledMenuBarMetrics.isEmpty)

                MenuBarMetricToggles(model: model)
            }
        }
    }

    private var clipboardSection: some View {
        SettingsSection(title: "剪贴板与快捷键", systemImage: DeckBarSymbols.clipboard, color: DeckBarTheme.cyan) {
            VStack(alignment: .leading, spacing: 9) {
                DeckBarSettingToggle(
                    title: "启用剪贴板历史记录",
                    detail: "自动跳过密码应用与隐私标记内容。",
                    isOn: Binding(get: { model.clipboardSettings.isRecordingEnabled }, set: { model.setClipboardRecordingEnabled($0) })
                )

                Divider().opacity(0.35)

                DeckBarSettingToggle(
                    title: "全局快捷键呼出剪贴板（⌘⇧V）",
                    detail: "无需辅助功能权限即可打开剪贴板页。",
                    isOn: Binding(get: { model.clipboardSettings.hotKeyEnabled }, set: { model.setClipboardHotKeyEnabled($0) })
                )

                Divider().opacity(0.35)

                VStack(alignment: .leading, spacing: 6) {
                    DeckBarSettingToggle(
                        title: "点击条目后直接粘贴",
                        detail: "已授权辅助功能时自动粘贴；未授权则仅复制。",
                        isOn: Binding(get: { model.clipboardSettings.pasteOnSelectEnabled }, set: { model.setClipboardPasteOnSelectEnabled($0) }),
                        proLockedFeature: model.isFeatureUnlocked(.clipboardProFeatures) ? nil : .clipboardProFeatures,
                        onProPrompt: { model.presentProPrompt(for: $0) }
                    )

                    if model.isFeatureUnlocked(.clipboardProFeatures) && model.clipboardSettings.pasteOnSelectEnabled && !model.isAccessibilityTrusted {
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
                    DeckBarTextPair(title: "当前版本", detail: model.currentVersionDisplay, prominent: true, monospacedDetail: true)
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
                    .disabled(isUpdateBusy)
                }

                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: updateStatusSymbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(updateStatusColor)
                        .frame(width: 18)
                    Text(updateStatusText)
                        .deckBarSecondaryCaption()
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
                            .deckBarSecondaryCaption()
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else if case .readyToInstall(let update) = model.updateState {
                    VStack(alignment: .leading, spacing: 7) {
                        Divider()
                            .opacity(0.35)
                        HStack {
                            Text("新版本 v\(update.version) 已就绪")
                                .font(.subheadline.weight(.bold))
                            Spacer()
                            Button("立即安装并重启") {
                                model.installAvailableUpdate()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .tint(DeckBarTheme.accent)
                        }
                        Text(update.releaseNotes.isEmpty ? "暂无更新说明。" : update.releaseNotes)
                            .deckBarSecondaryCaption()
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

                DeckBarSettingToggle(
                    title: "自动检查并静默更新",
                    detail: "每 24 小时自动检查并更新，空闲时静默安装重启。",
                    isOn: Binding(get: { model.autoCheckUpdates }, set: { model.setAutoCheckUpdates($0) })
                )

                Divider()
                    .opacity(0.35)

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        DeckBarIconBadge(systemImage: DeckBarSymbols.key, color: DeckBarTheme.violet, size: 20, iconSize: 10)
                        DeckBarTextPair(title: "私有仓库凭据", detail: "只用于访问 GitHub 更新，不会写入日志。", prominent: true)
                        Spacer()
                        DeckBarPill(text: updateAuthBadgeText, color: updateAuthBadgeColor)
                    }

                    DisclosureGroup(isExpanded: $showsTokenEditor) {
                        VStack(alignment: .leading, spacing: 7) {
                            SecureField("粘贴个人访问令牌", text: $gitHubTokenInput)
                                .textFieldStyle(.roundedBorder)
                                .font(.caption)
                                .onSubmit(saveGitHubToken)
                            HStack(spacing: 8) {
                                Button("保存到钥匙串", action: saveGitHubToken)
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(gitHubTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                                Button("清除已存令牌") {
                                    model.clearGitHubToken()
                                    gitHubTokenInput = ""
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

    private func saveGitHubToken() {
        let token = gitHubTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return }
        model.saveGitHubToken(token)
        gitHubTokenInput = ""
        showsTokenEditor = false
    }

    private var isUpdateBusy: Bool {
        switch model.updateState {
        case .checking, .downloading, .verifying, .installing:
            return true
        case .idle, .upToDate, .available, .readyToInstall, .failed:
            return false
        }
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
        case .readyToInstall: DeckBarSymbols.verified
        case .installing: DeckBarSymbols.updateInProgress
        case .failed: DeckBarSymbols.warningFill
        }
    }

    private var updateStatusColor: Color {
        switch model.updateState {
        case .upToDate, .readyToInstall: DeckBarTheme.green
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
        case .readyToInstall(let update):
            return "新版本 v\(update.version) 已准备就绪，将在空闲时自动安装并重启。"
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
        case .fileToken:
            return "已使用本地文件令牌"
        case .environmentToken:
            return "已使用环境令牌"
        case .none:
            return "公开仓库模式"
        }
    }

    private var updateAuthBadgeColor: Color {
        switch model.updateAuthSource {
        case .ghCLI, .keychainToken, .fileToken, .environmentToken:
            return DeckBarTheme.green
        case .none:
            return .secondary
        }
    }

    private var helpSection: some View {
        SettingsSection(title: "帮助", systemImage: DeckBarSymbols.help, color: DeckBarTheme.violet) {
            HStack(spacing: 10) {
                DeckBarTextPair(title: "重新查看使用引导", detail: "重新介绍菜单栏入口、常用设置和权限说明。", prominent: true)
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
                    DeckBarTextPair(title: "DeckBar", detail: model.currentVersionDisplay, prominent: true, monospacedDetail: true)
                    Spacer()
                }

                Divider()
                    .opacity(0.35)

                HStack {
                    Text("不再使用 DeckBar 时，可以在这里退出。")
                        .deckBarSecondaryCaption()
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

}

private struct SettingsSection<Content: View>: View {
    let title: String
    let systemImage: String
    let color: Color
    @ViewBuilder let content: Content

    var body: some View {
        DeckBarCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    DeckBarSectionTitle(title: title, systemImage: systemImage, tint: color)
                    Spacer()
                }
                content
            }
        }
    }
}
#endif
