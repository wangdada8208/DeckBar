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
                    languageSection
                    startupSection
                    menuBarSection
                    protectionIndicatorSection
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
                    Text(L10n.commonBack)
                        .font(.caption.weight(.semibold))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .contentShape(Capsule())
                .deckBarGlass(in: Capsule(), interactive: true)
            }
            .buttonStyle(DeckBarPressButtonStyle())

            Spacer()
            Text(L10n.commonSettings)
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
                        title: model.isProUnlocked ? L10n.settingsProUnlocked : L10n.settingsProFree,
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
                            Button(L10n.settingsProDeactivate) {
                                model.deactivateProLicense()
                                licenseKeyInput = ""
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            Spacer()
                        }
                    }
                } else {
                    TextField(L10n.settingsProKeyPlaceholder, text: $licenseKeyInput)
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
                        Button(L10n.settingsProActivate, action: activateLicense)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .tint(DeckBarTheme.accent)
                            .disabled(licenseKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Button(L10n.settingsProBuyButton) {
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
            return L10n.settingsProDetailLicensed(license.maskedEmail)
        }
        if !model.licenseController.isGateEnforced {
            return L10n.settingsProDetailSourceBuild
        }
        return L10n.settingsProDetailFree
    }

    private func activateLicense() {
        let key = licenseKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        if model.activateProLicense(key) {
            licenseKeyInput = ""
        }
    }

    private var languageSection: some View {
        SettingsSection(title: L10n.settingsSectionLanguage, systemImage: "globe", color: DeckBarTheme.accent) {
            VStack(alignment: .leading, spacing: 8) {
                DeckBarTextPair(
                    title: L10n.settingsLanguageTitle,
                    detail: L10n.settingsLanguageDetail,
                    prominent: true
                )
                Picker(L10n.settingsLanguageTitle, selection: Binding(
                    get: { model.appLanguage },
                    set: { model.setAppLanguage($0) }
                )) {
                    ForEach(DeckBarLanguage.allCases, id: \.self) { language in
                        Text(L10n.settingsLanguageName(language)).tag(language)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
        }
    }

    private var startupSection: some View {
        SettingsSection(title: L10n.settingsSectionStartup, systemImage: DeckBarSymbols.power, color: DeckBarTheme.green) {
            DeckBarSettingToggle(
                title: L10n.settingsStartupLaunchTitle,
                detail: L10n.settingsStartupLaunchDetail,
                isOn: Binding(get: { model.launchAtLogin }, set: { model.toggleLaunchAtLogin($0) })
            )
        }
    }

    private var menuBarSection: some View {
        SettingsSection(title: L10n.settingsSectionMenuBar, systemImage: DeckBarSymbols.appMenuBar, color: DeckBarTheme.accent) {
            VStack(alignment: .leading, spacing: 9) {
                DeckBarSettingToggle(
                    title: L10n.settingsMenuBarSummaryTitle,
                    detail: L10n.settingsMenuBarSummaryDetail,
                    isOn: Binding(get: { model.showsMenuBarSummary }, set: { model.setShowsMenuBarSummary($0) })
                )

                Divider()
                    .opacity(0.35)

                Toggle(L10n.settingsMenuBarShowIcon, isOn: Binding(
                    get: { model.menuBarShowsIcon },
                    set: { model.setMenuBarShowsIcon($0) }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.subheadline)
                .disabled(!model.showsMenuBarSummary || model.enabledMenuBarMetrics.isEmpty)

                MenuBarMetricToggles(model: model)
            }
        }
    }

    private var protectionIndicatorSection: some View {
        SettingsSection(title: L10n.settingsSectionProtection, systemImage: DeckBarSymbols.eyeSlash, color: DeckBarTheme.cyan) {
            ProtectionIndicatorCard(controller: model.protectionIndicator)
        }
    }

    private var clipboardSection: some View {
        SettingsSection(title: L10n.settingsSectionClipboard, systemImage: DeckBarSymbols.clipboard, color: DeckBarTheme.cyan) {
            VStack(alignment: .leading, spacing: 9) {
                DeckBarSettingToggle(
                    title: L10n.settingsClipboardEnableTitle,
                    detail: L10n.settingsClipboardEnableDetail,
                    isOn: Binding(get: { model.clipboardSettings.isRecordingEnabled }, set: { model.setClipboardRecordingEnabled($0) })
                )

                Divider().opacity(0.35)

                DeckBarSettingToggle(
                    title: L10n.settingsClipboardHotkeyTitle,
                    detail: L10n.settingsClipboardHotkeyDetail,
                    isOn: Binding(get: { model.clipboardSettings.hotKeyEnabled }, set: { model.setClipboardHotKeyEnabled($0) })
                )

                Divider().opacity(0.35)

                VStack(alignment: .leading, spacing: 6) {
                    DeckBarSettingToggle(
                        title: L10n.settingsClipboardPasteTitle,
                        detail: L10n.settingsClipboardPasteDetail,
                        isOn: Binding(get: { model.clipboardSettings.pasteOnSelectEnabled }, set: { model.setClipboardPasteOnSelectEnabled($0) })
                    )

                    if model.clipboardSettings.pasteOnSelectEnabled && !model.isAccessibilityTrusted {
                        HStack(spacing: 8) {
                            Text(L10n.settingsClipboardNoAccessibility)
                                .font(.caption2)
                                .foregroundStyle(DeckBarTheme.amber)
                            Spacer()
                            Button(L10n.settingsClipboardGrantButton) {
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
        SettingsSection(title: L10n.settingsSectionUpdates, systemImage: DeckBarSymbols.update, color: DeckBarTheme.green) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 9) {
                    DeckBarTextPair(title: L10n.settingsUpdatesCurrentVersion, detail: model.currentVersionDisplay, prominent: true, monospacedDetail: true)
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
                            Text(L10n.settingsUpdatesCheckButton)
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
                        .deckBarSecondaryCaption()
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                }

                if case .available(let update) = model.updateState {
                    VStack(alignment: .leading, spacing: 7) {
                        Divider()
                            .opacity(0.35)
                        HStack {
                            Text(L10n.settingsUpdatesNewVersion(update.version))
                                .font(.subheadline.weight(.bold))
                            Spacer()
                            Button(L10n.popoverUpdateButton) {
                                model.installAvailableUpdate()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .tint(DeckBarTheme.accent)
                        }
                        Text(update.releaseNotes.isEmpty ? L10n.settingsUpdatesNoNotes : update.releaseNotes)
                            .deckBarSecondaryCaption()
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if case .downloading(_, let progress) = model.updateState {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(L10n.popoverUpdateDownloading(Int((progress * 100).rounded())))
                            .font(.caption.weight(.semibold))
                        ProgressView(value: min(1, max(0, progress)))
                            .progressViewStyle(.linear)
                            .tint(DeckBarTheme.accent)
                    }
                } else if case .verifying = model.updateState {
                    inProgressRow(text: L10n.popoverUpdateVerifying)
                } else if case .installing = model.updateState {
                    inProgressRow(text: L10n.popoverUpdateInstalling)
                }

                Divider()
                    .opacity(0.35)

                DeckBarSettingToggle(
                    title: L10n.settingsUpdatesAutoCheckTitle,
                    detail: L10n.settingsUpdatesAutoCheckDetail,
                    isOn: Binding(get: { model.autoCheckUpdates }, set: { model.setAutoCheckUpdates($0) })
                )

                Divider()
                    .opacity(0.35)

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        DeckBarIconBadge(systemImage: DeckBarSymbols.key, color: DeckBarTheme.violet, size: 20, iconSize: 10)
                        DeckBarTextPair(title: L10n.settingsUpdatesPrivateRepoTitle, detail: L10n.settingsUpdatesPrivateRepoDetail, prominent: true)
                        Spacer()
                        DeckBarPill(text: updateAuthBadgeText, color: updateAuthBadgeColor)
                    }

                    DisclosureGroup(isExpanded: $showsTokenEditor) {
                        VStack(alignment: .leading, spacing: 7) {
                            SecureField(L10n.settingsUpdatesTokenPlaceholder, text: $gitHubTokenInput)
                                .textFieldStyle(.roundedBorder)
                                .font(.caption)
                                .onSubmit(saveGitHubToken)
                            HStack(spacing: 8) {
                                Button(L10n.settingsUpdatesSaveKeychain, action: saveGitHubToken)
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(gitHubTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                                Button(L10n.settingsUpdatesClearToken) {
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
                        Text(L10n.settingsUpdatesTokenOptional)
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
            return L10n.settingsUpdatesStatusIdle
        case .checking:
            return L10n.settingsUpdatesStatusChecking
        case .upToDate(let checkedAt):
            return L10n.settingsUpdatesStatusUpToDate(checkedAt.formatted(date: .omitted, time: .shortened))
        case .available(let update):
            return L10n.settingsUpdatesStatusAvailable(update.version)
        case .downloading(_, let progress):
            return L10n.settingsUpdatesStatusDownloading(Int((progress * 100).rounded()))
        case .verifying:
            return L10n.settingsUpdatesStatusVerifying
        case .installing:
            return L10n.settingsUpdatesStatusInstalling
        case .failed(let message):
            return message
        }
    }

    private var updateAuthBadgeText: String {
        switch model.updateAuthSource {
        case .ghCLI:
            return L10n.settingsUpdatesSourceGhCli
        case .keychainToken:
            return L10n.settingsUpdatesSourceKeychain
        case .fileToken:
            return L10n.settingsUpdatesSourceFile
        case .environmentToken:
            return L10n.settingsUpdatesSourceEnv
        case .none:
            return L10n.settingsUpdatesSourcePublic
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
        SettingsSection(title: L10n.settingsSectionHelp, systemImage: DeckBarSymbols.help, color: DeckBarTheme.violet) {
            HStack(spacing: 10) {
                DeckBarTextPair(title: L10n.settingsHelpOnboardingTitle, detail: L10n.settingsHelpOnboardingDetail, prominent: true)
                Spacer()
                Button(L10n.commonOpen) {
                    model.resetOnboarding()
                    onShowOnboarding()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private var aboutSection: some View {
        SettingsSection(title: L10n.settingsSectionAbout, systemImage: DeckBarSymbols.info, color: DeckBarTheme.amber) {
            VStack(spacing: 9) {
                HStack {
                    DeckBarMiniBadge(size: 30)
                    DeckBarTextPair(title: "DeckBar", detail: model.currentVersionDisplay, prominent: true, monospacedDetail: true)
                    Spacer()
                }

                Divider()
                    .opacity(0.35)

                HStack {
                    Text(L10n.settingsAboutQuitDetail)
                        .deckBarSecondaryCaption()
                    Spacer()
                    Button(L10n.settingsAboutQuitButton) {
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
