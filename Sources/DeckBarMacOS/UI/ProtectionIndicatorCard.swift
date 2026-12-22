#if os(macOS)
import DeckBarCore
import SwiftUI

struct ProtectionIndicatorCard: View {
    let controller: MacProtectionIndicatorController

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("隐藏“系统与App保护覆盖”图标")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        DeckBarPill(text: "macOS 27.3+ · 免费", color: DeckBarTheme.cyan)
                    }
                    Text("原生隐藏 AXVisualSupportAgent 实时活动药丸与常驻图标，无需关 SIP 或完全磁盘访问权限。")
                        .deckBarSecondaryCaption()
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Toggle(
                    "隐藏“系统与App保护覆盖”图标",
                    isOn: Binding(
                        get: { controller.isEnabled },
                        set: { controller.setEnabled($0) }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(!controller.isSupported || (!controller.status.isAuthorized && !controller.isEnabled))
            }

            HStack(spacing: 8) {
                DeckBarPill(text: controller.status.badgeText, color: badgeColor)
                Text(controller.statusDetail)
                    .font(.caption2)
                    .foregroundStyle(detailColor)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)

                if controller.isBusy {
                    ProgressView()
                        .controlSize(.small)
                } else if controller.isSupported && !controller.status.isAuthorized {
                    Button("授权偏好文件…") {
                        controller.requestAuthorization()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    .tint(DeckBarTheme.accent)
                } else if case .error = controller.status, controller.isEnabled {
                    Button("重试") {
                        controller.reapplyNow()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
        }
        .onAppear {
            controller.refreshStatus()
        }
    }

    private var badgeColor: Color {
        switch controller.status {
        case .unsupported: .secondary
        case .needsAuthorization: DeckBarTheme.amber
        case .ready: DeckBarTheme.cyan
        case .active: DeckBarTheme.green
        case .restored: DeckBarTheme.green
        case .error: DeckBarTheme.amber
        }
    }

    private var detailColor: Color {
        switch controller.status {
        case .error, .needsAuthorization: DeckBarTheme.amber
        case .active, .restored: .secondary
        case .ready, .unsupported: .secondary
        }
    }
}
#endif
