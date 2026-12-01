#if os(macOS)
import DeckBarCore
import SwiftUI

struct AgentQuotaTabView: View {
    @ObservedObject var model: DeckBarAppModel
    @State private var showUninstalled = false
    @State private var isRefreshing = false

    private var snapshots: [AgentQuotaSnapshot] {
        AgentQuotaHub.sorted(model.state.agentQuotaSnapshots)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DeckBarTheme.cardSpacing) {
                header

                if let error = model.state.agentQuotaError {
                    InfoBanner(text: error, systemImage: "exclamationmark.triangle", color: DeckBarTheme.amber)
                }

                if snapshots.isEmpty {
                    EmptyStateCard(
                        title: "未检测到本地 Agent",
                        message: "安装并登录 Claude Code、Codex、Gemini、Devin 或 Cursor 后，这里会自动显示额度。打开“显示未安装”也能查看未安装项。",
                        systemImage: "brain.head.profile",
                        buttonTitle: "立即刷新"
                    ) {
                        refreshNow()
                    }
                } else {
                    ForEach(snapshots) { snapshot in
                        AgentQuotaCardView(snapshot: snapshot)
                    }
                }
            }
            .padding(.horizontal, 1)
            .padding(.vertical, 2)
        }
        .scrollIndicators(.hidden)
        .task {
            let initialValue = await model.agentQuotaHub.isShowingUninstalled()
            await MainActor.run {
                showUninstalled = initialValue
            }
        }
        .onChange(of: model.state.agentQuotaSnapshots) { _, _ in
            isRefreshing = false
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("额度中心")
                    .font(.subheadline.weight(.bold))
                Text("已检测 \(snapshots.count) 个")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            CompactCapsuleToggle(isOn: showUninstalled) {
                updateShowUninstalled(!showUninstalled)
            }
            refreshButton
        }
    }

    private var refreshButton: some View {
        Button {
            refreshNow()
        } label: {
            ZStack {
                if isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.72)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .bold))
                }
            }
            .frame(width: 28, height: 28)
            .background(DeckBarTheme.quietFill, in: Circle())
            .overlay(
                Circle()
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.8)
            )
        }
        .buttonStyle(.plain)
        .disabled(isRefreshing)
        .help("刷新全部额度")
    }

    private func refreshNow() {
        guard !isRefreshing else { return }
        isRefreshing = true
        model.refreshAgentQuota()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 9_000_000_000)
            isRefreshing = false
        }
    }

    private func updateShowUninstalled(_ newValue: Bool) {
        showUninstalled = newValue
        Task { @MainActor in
            await model.agentQuotaHub.setShowUninstalled(newValue)
            refreshNow()
        }
    }
}

private struct CompactCapsuleToggle: View {
    let isOn: Bool
    let action: () -> Void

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
            .background(DeckBarTheme.quietFill, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.8)
            )
        }
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.16), value: isOn)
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
                    if let remainingPercent = snapshot.remainingPercent {
                        Text(QuotaFormatting.percentString(remainingPercent))
                            .font(.system(size: 21, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(statusColor)
                    } else {
                        DeckBarPill(text: statusText, color: statusColor)
                    }
                }

                if let remainingPercent = snapshot.remainingPercent {
                    VStack(alignment: .leading, spacing: 5) {
                        DeckBarProgressBar(value: remainingPercent / 100, color: statusColor, height: 7)
                        HStack {
                            Text("剩余额度")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if let resetsAt = snapshot.resetsAt {
                                Text(QuotaFormatting.resetCountdown(from: Date(), to: resetsAt))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                Text(snapshot.usageSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack {
                    DeckBarPill(text: statusText, color: statusColor)
                    Spacer()
                    Text("更新于 \(snapshot.updatedAt.formatted(date: .omitted, time: .shortened))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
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
