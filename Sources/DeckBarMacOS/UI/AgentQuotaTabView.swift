#if os(macOS)
import DeckBarCore
import SwiftUI

struct AgentQuotaTabView: View {
    let model: DeckBarAppModel

    private var snapshots: [AgentQuotaSnapshot] {
        AgentQuotaHub.sorted(model.agentQuotaSnapshots)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DeckBarTheme.cardSpacing) {
                header

                if !model.isFeatureUnlocked(.agentQuota) {
                    ProFeatureLockCard(
                        feature: .agentQuota,
                        detail: "聚合 Claude Code、Codex、Cursor、Devin 与 Antigravity 的实时额度与低额提醒。",
                        onBuyPro: { model.openProPurchasePage() }
                    ) {
                        model.presentProPrompt(for: .agentQuota)
                    }
                } else {
                    if let error = model.agentQuotaError {
                        InfoBanner(
                            text: error,
                            systemImage: DeckBarSymbols.warningFill,
                            color: DeckBarTheme.amber,
                            onRetry: { model.refreshAgentQuota() },
                            onDismiss: { model.clearAgentQuotaError() }
                        )
                    }

                    if snapshots.isEmpty && (!model.hasLoadedQuota || model.isRefreshingQuota) {
                        AgentQuotaLoadingRow()
                    } else if snapshots.isEmpty {
                        EmptyStateCard(
                            title: "未检测到本地 Agent",
                            message: "安装并登录 Claude Code、Codex、Gemini、Devin 或 Cursor 后，这里会自动显示额度。打开“显示未安装”也能查看未安装项。",
                            systemImage: DeckBarSymbols.quota,
                            buttonTitle: "立即刷新"
                        ) {
                            model.refreshAgentQuota()
                        }
                    } else {
                        ForEach(snapshots) { snapshot in
                            AgentQuotaCardView(snapshot: snapshot)
                        }
                    }
                }
            }
            .padding(.horizontal, 1)
            .padding(.vertical, 2)
        }
        .scrollIndicators(.hidden)
        .task(id: model.isFeatureUnlocked(.agentQuota)) {
            guard model.isFeatureUnlocked(.agentQuota) else { return }
            let initialValue = await model.agentQuotaHub.isShowingUninstalled()
            await MainActor.run {
                if model.showUninstalledAgentQuotas != initialValue {
                    model.showUninstalledAgentQuotas = initialValue
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("额度中心")
                    .font(.subheadline.weight(.bold))
                if model.isFeatureUnlocked(.agentQuota) {
                    Text("已检测 \(snapshots.count) 个")
                        .deckBarSecondaryDigitCaption2()
                }
            }
            Spacer()
            if model.isFeatureUnlocked(.agentQuota) {
                CompactCapsuleToggle(isOn: model.showUninstalledAgentQuotas) {
                    updateShowUninstalled(!model.showUninstalledAgentQuotas)
                }
                refreshButton
            }
        }
    }

    private var refreshButton: some View {
        Button {
            model.refreshAgentQuota()
        } label: {
            ZStack {
                if model.isRefreshingQuota {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.72)
                } else {
                    Image(systemName: DeckBarSymbols.refresh)
                        .font(.system(size: 12, weight: .bold))
                }
            }
            .frame(width: 28, height: 28)
            .contentShape(Circle())
            .deckBarGlass(in: Circle(), interactive: true)
        }
        .buttonStyle(DeckBarPressButtonStyle())
        .disabled(model.isRefreshingQuota)
        .help("刷新全部额度")
    }

    private func updateShowUninstalled(_ newValue: Bool) {
        guard model.isFeatureUnlocked(.agentQuota) else { return }
        model.showUninstalledAgentQuotas = newValue
        Task { @MainActor in
            await model.agentQuotaHub.setShowUninstalled(newValue)
            model.refreshAgentQuota()
        }
    }
}

private struct AgentQuotaLoadingRow: View {
    var body: some View {
        DeckBarCard(padding: 10) {
            HStack(spacing: 9) {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.75)
                    .frame(width: 28, height: 28)
                    .background(DeckBarTheme.accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 28 * 0.28, style: .continuous))
                DeckBarTextPair(
                    title: "正在检测本地 Agent…",
                    detail: "正在读取本地已安装工具的实时额度"
                )
                Spacer(minLength: 0)
            }
        }
    }
}

private struct CompactCapsuleToggle: View {
    let isOn: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text("显示未安装")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(isOn ? .primary : .secondary)
                ZStack(alignment: isOn ? .trailing : .leading) {
                    Capsule()
                        .fill(isOn ? DeckBarTheme.accent.opacity(0.75) : Color.primary.opacity(0.14))
                        .frame(width: 26, height: 16)
                    Circle()
                        .fill(.white)
                        .frame(width: 12, height: 12)
                        .padding(2)
                        .shadow(color: .black.opacity(0.15), radius: 1, x: 0, y: 0.5)
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .contentShape(Capsule())
            .deckBarGlass(in: Capsule(), interactive: true)
        }
        .buttonStyle(.plain)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: isOn)
    }
}

private struct AgentQuotaCardView: View {
    let snapshot: AgentQuotaSnapshot

    var body: some View {
        DeckBarCard {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .center, spacing: 8) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 8, height: 8)
                        .shadow(color: statusColor.opacity(0.55), radius: 3)
                    Text(snapshot.displayName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer()
                    DeckBarPill(text: statusText, color: statusColor)
                }

                if snapshot.windows.isEmpty, let remainingPercent = snapshot.remainingPercent {
                    quotaRow(AgentQuotaWindow(label: "剩余额度", remainingPercent: remainingPercent, resetsAt: snapshot.resetsAt))
                } else {
                    ForEach(Array(snapshot.windows.enumerated()), id: \.offset) { _, window in
                        quotaRow(window)
                    }
                }

                Text(snapshot.usageSummary)
                    .deckBarSecondaryCaption()
                    .fixedSize(horizontal: false, vertical: true)

                HStack {
                    Spacer()
                    Text("更新于 \(snapshot.updatedAt.formatted(date: .omitted, time: .shortened))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    private func quotaRow(_ window: AgentQuotaWindow) -> some View {
        let remaining = window.remainingPercent
        let color = remaining <= QuotaStatusPolicy.criticalRemainingPercent ? DeckBarTheme.red
            : remaining <= QuotaStatusPolicy.warningRemainingPercent ? DeckBarTheme.amber : DeckBarTheme.green

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                Text(window.label)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let resetsAt = window.resetsAt {
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        Text(QuotaFormatting.resetCountdown(from: context.date, to: resetsAt))
                            .deckBarSecondaryDigitCaption2()
                            .lineLimit(1)
                    }
                }
                Text(QuotaFormatting.percentString(remaining))
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(color)
                    .frame(minWidth: 43, alignment: .trailing)
            }
            DeckBarProgressBar(value: remaining / 100, color: color, height: 5)
            if let detail = window.detail {
                Text(detail).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private var statusColor: Color {
        switch snapshot.status {
        case .ok:
            return DeckBarTheme.green
        case .warning:
            return DeckBarTheme.amber
        case .exhausted:
            return DeckBarTheme.red
        case .signedOut, .unavailable:
            return .gray
        }
    }

    private var statusText: String {
        switch snapshot.status {
        case .ok:
            return "正常"
        case .warning:
            return "偏低"
        case .exhausted:
            return "耗尽"
        case .signedOut:
            return "未登录"
        case .unavailable:
            return "不可用"
        }
    }
}
#endif
