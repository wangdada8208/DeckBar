#if os(macOS)
import Foundation
import DeckBarCore
import Combine
import SwiftUI

@MainActor
public final class AgentQuotaTabViewModel: ObservableObject {
    @Published public private(set) var snapshots: [AgentQuotaSnapshot] = []
    @Published public private(set) var menuSummary: AgentQuotaMenuSummary?
    @Published public private(set) var showUninstalled: Bool
    @Published public private(set) var isRefreshing = false

    private let hub: AgentQuotaHub
    private let notifier: (any QuotaAlertSending)?
    private var alertEvaluator = QuotaAlertEvaluator()

    public init(hub: AgentQuotaHub, notifier: (any QuotaAlertSending)? = nil, showUninstalled: Bool = false) {
        self.hub = hub
        self.notifier = notifier
        self.showUninstalled = showUninstalled
    }

    public func refresh(force: Bool = false) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let configuredShowUninstalled = await hub.isShowingUninstalled()
        if configuredShowUninstalled != showUninstalled {
            showUninstalled = configuredShowUninstalled
        }

        let results = await hub.refresh(force: force)
        snapshots = results
        menuSummary = await hub.menuBarSummary()

        for snapshot in results {
            if let alert = alertEvaluator.evaluate(snapshot, now: Date()) {
                _ = await notifier?.send(alert)
            }
        }
    }

    public func updateShowUninstalled(_ newValue: Bool) {
        guard showUninstalled != newValue else { return }
        showUninstalled = newValue
        Task {
            await hub.setShowUninstalled(newValue)
            await refresh(force: true)
        }
    }
}

public struct AgentQuotaTabView: View {
    @StateObject private var viewModel: AgentQuotaTabViewModel

    public init(viewModel: AgentQuotaTabViewModel) {
        _viewModel = StateObject(wrappedValue: viewModel)
    }

    public init(hub: AgentQuotaHub, notifier: (any QuotaAlertSending)? = nil) {
        self.init(viewModel: AgentQuotaTabViewModel(hub: hub, notifier: notifier))
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

            Divider()

            if viewModel.snapshots.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(viewModel.snapshots) { snapshot in
                            AgentQuotaCardView(snapshot: snapshot)
                        }
                    }
                    .padding(12)
                }
            }
        }
        .frame(width: 380)
        .frame(minHeight: 180)
        .task {
            await viewModel.refresh()
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("额度")
                .font(.headline)

            Spacer()

            Toggle("显示未安装", isOn: Binding(
                get: { viewModel.showUninstalled },
                set: { viewModel.updateShowUninstalled($0) }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .fixedSize()

            Button {
                Task {
                    await viewModel.refresh(force: true)
                }
            } label: {
                if viewModel.isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Label("全部刷新", systemImage: "arrow.clockwise")
                }
            }
            .disabled(viewModel.isRefreshing)
            .controlSize(.small)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "tray")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
            Text("未检测到已安装的本地 Agent")
                .font(.headline)
            Text("安装并登录 Claude Code、Codex、Antigravity / Gemini、Devin 或 Cursor 后，这里会自动显示额度卡片。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(28)
    }
}

private struct AgentQuotaCardView: View {
    let snapshot: AgentQuotaSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 9, height: 9)
                Text(snapshot.displayName)
                    .font(.headline)
                Spacer()
                statusBadge
            }

            if let remainingPercent = snapshot.remainingPercent {
                VStack(alignment: .leading, spacing: 5) {
                    ProgressView(value: remainingPercent, total: 100)
                        .progressViewStyle(.linear)
                        .tint(statusColor)
                    HStack {
                        Text("剩余 \(QuotaFormatting.percentString(remainingPercent))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if let resetsAt = snapshot.resetsAt {
                            Text(QuotaFormatting.resetCountdown(from: Date(), to: resetsAt))
                                .font(.caption)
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
                Spacer()
                Text("更新于 \(snapshot.updatedAt.formatted(date: .omitted, time: .shortened))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var statusColor: Color {
        switch snapshot.status {
        case .ok:
            return .green
        case .warning:
            return .orange
        case .exhausted:
            return .red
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

    private var statusBadge: some View {
        Text(statusText)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(statusColor.opacity(0.14), in: Capsule())
            .foregroundStyle(statusColor)
    }
}
#endif
