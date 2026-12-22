#if os(macOS)
import DeckBarCore
import SwiftUI

struct FirstRunSetupStrip: View {
    enum ClamshellChipAction: Equatable {
        case installHelper
        case openLoginItems
    }

    struct PermissionChipPresentation: Equatable {
        let title: String
        let systemImage: String
        let isSatisfied: Bool
        let helpText: String
    }

    let model: DeckBarAppModel
    let onOpenMenuBarSettings: () -> Void
    let onDismiss: () -> Void

    static func shouldDisplay(
        hasCompletedOnboarding: Bool,
        activeQuickPanel: DeckBarQuickPanelKind,
        shouldShowUpdateBanner: Bool
    ) -> Bool {
        !hasCompletedOnboarding && activeQuickPanel == .none && !shouldShowUpdateBanner
    }

    static func accessibilityPresentation(isTrusted: Bool) -> PermissionChipPresentation {
        PermissionChipPresentation(
            title: isTrusted ? "辅助功能 · 已授权" : "辅助功能 · 前往授权",
            systemImage: isTrusted ? DeckBarSymbols.checkmarkCircle : DeckBarSymbols.accessibility,
            isSatisfied: isTrusted,
            helpText: isTrusted
                ? "已获得辅助功能权限，点按可前往系统设置查看。"
                : "用于剪贴板直接粘贴与鼠标平滑滚轮，点按前往系统设置授权。"
        )
    }

    static func clamshellPresentation(
        status: ClamshellHelperStatus?
    ) -> (presentation: PermissionChipPresentation, action: ClamshellChipAction) {
        switch status {
        case .ready:
            return (
                PermissionChipPresentation(
                    title: "合盖助手 · 已就绪",
                    systemImage: DeckBarSymbols.checkmarkCircle,
                    isSatisfied: true,
                    helpText: "合盖运行助手已就绪，点按可前往登录项设置查看。"
                ),
                .openLoginItems
            )
        case .needsApproval:
            return (
                PermissionChipPresentation(
                    title: "合盖助手 · 前往批准",
                    systemImage: DeckBarSymbols.laptop,
                    isSatisfied: false,
                    helpText: "合盖运行助手已安装，点按前往系统设置登录项批准。"
                ),
                .openLoginItems
            )
        case .notInstalled, .unavailable, .none:
            return (
                PermissionChipPresentation(
                    title: "合盖助手 · 安装助手",
                    systemImage: DeckBarSymbols.laptop,
                    isSatisfied: false,
                    helpText: "不插电合盖运行需要安装特权助手，点按立即安装。"
                ),
                .installHelper
            )
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text("首次使用快速设置")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(DeckBarTheme.cyan)
                Spacer(minLength: 4)
                Button(action: onDismiss) {
                    Image(systemName: DeckBarSymbols.close)
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 19, height: 19)
                        .background(Color.primary.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .help("关闭首次使用快速设置")
                .accessibilityLabel("关闭")
            }

            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Text("开机自动启动")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    DeckBarSwitch(isOn: Binding(
                        get: { model.launchAtLogin },
                        set: { model.toggleLaunchAtLogin($0) }
                    ))
                }
                Spacer(minLength: 4)
                Button(action: onOpenMenuBarSettings) {
                    Text("菜单栏设置")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(DeckBarTheme.cyan)
                }
                .buttonStyle(.plain)
                .help("前往设置调整菜单栏实时指标")
            }

            HStack(spacing: 8) {
                let accessibility = Self.accessibilityPresentation(isTrusted: model.isAccessibilityTrusted)
                permissionChip(
                    title: accessibility.title,
                    systemImage: accessibility.systemImage,
                    tint: accessibility.isSatisfied ? DeckBarTheme.green : DeckBarTheme.amber,
                    helpText: accessibility.helpText
                ) {
                    model.openAccessibilitySettings()
                }

                let clamshell = Self.clamshellPresentation(status: model.clamshellHelperStatus)
                permissionChip(
                    title: clamshell.presentation.title,
                    systemImage: clamshell.presentation.systemImage,
                    tint: clamshell.presentation.isSatisfied
                        ? DeckBarTheme.green
                        : (clamshell.action == .openLoginItems ? DeckBarTheme.amber : DeckBarTheme.violet),
                    helpText: clamshell.presentation.helpText
                ) {
                    switch clamshell.action {
                    case .installHelper:
                        model.installClamshellHelper()
                    case .openLoginItems:
                        model.openLoginItemsSettings()
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .deckBarGlass(in: RoundedRectangle(cornerRadius: 15, style: .continuous), tint: DeckBarTheme.cyan)
        .onAppear {
            model.refreshAccessibilityStatus()
        }
    }

    private func permissionChip(
        title: String,
        systemImage: String,
        tint: Color,
        helpText: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.primary.opacity(0.9))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .deckBarGlass(in: RoundedRectangle(cornerRadius: 9, style: .continuous), interactive: true)
        }
        .buttonStyle(DeckBarPressButtonStyle())
        .help(helpText)
    }
}
#endif
