import Foundation

public struct AgentQuotaMenuSummary: Equatable, Sendable {
    public let lowestRemainingPercent: Double
    public let providerID: String
    public let providerDisplayName: String
    public let status: QuotaStatus
    public let text: String

    public init(
        lowestRemainingPercent: Double,
        providerID: String,
        providerDisplayName: String,
        status: QuotaStatus,
        text: String
    ) {
        self.lowestRemainingPercent = lowestRemainingPercent
        self.providerID = providerID
        self.providerDisplayName = providerDisplayName
        self.status = status
        self.text = text
    }
}

public actor AgentQuotaHub {
    public static let defaultRefreshInterval: TimeInterval = 5 * 60

    private let providers: [any AgentQuotaProvider]
    private let refreshInterval: TimeInterval
    private let providerTimeout: TimeInterval
    private let now: @Sendable () -> Date

    private var showUninstalled: Bool
    private var cachedSnapshots: [AgentQuotaSnapshot] = []
    private var lastRefreshAt: Date?
    private var inFlightRefresh: Task<[AgentQuotaSnapshot], Never>?

    public init(
        providers: [any AgentQuotaProvider],
        showUninstalled: Bool = false,
        refreshInterval: TimeInterval = AgentQuotaHub.defaultRefreshInterval,
        providerTimeout: TimeInterval = 8,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.providers = providers
        self.showUninstalled = showUninstalled
        self.refreshInterval = refreshInterval
        self.providerTimeout = providerTimeout
        self.now = now
    }

    public func refresh(force: Bool = false) async -> [AgentQuotaSnapshot] {
        if let inFlightRefresh {
            return await inFlightRefresh.value
        }

        let startedAt = now()
        if !force,
           let lastRefreshAt,
           startedAt.timeIntervalSince(lastRefreshAt) < refreshInterval {
            return cachedSnapshots
        }

        let activeProviders = providers.filter { provider in
            showUninstalled || provider.isInstalledLocally()
        }

        let timeout = providerTimeout
        let clock = now
        let task = Task<[AgentQuotaSnapshot], Never> {
            await Self.fetchAll(providers: activeProviders, timeout: timeout, now: clock)
        }
        inFlightRefresh = task
        let snapshots = await task.value
        inFlightRefresh = nil

        cachedSnapshots = snapshots
        lastRefreshAt = now()
        return snapshots
    }

    public func cachedSnapshotList() -> [AgentQuotaSnapshot] {
        cachedSnapshots
    }

    public func setShowUninstalled(_ newValue: Bool) {
        guard showUninstalled != newValue else { return }
        showUninstalled = newValue
        lastRefreshAt = nil
    }

    public func isShowingUninstalled() -> Bool {
        showUninstalled
    }

    public func menuBarSummary() -> AgentQuotaMenuSummary? {
        let candidates = cachedSnapshots.compactMap { snapshot -> (snapshot: AgentQuotaSnapshot, percent: Double)? in
            guard snapshot.status == .ok || snapshot.status == .warning || snapshot.status == .exhausted,
                  let percent = snapshot.remainingPercent else {
                return nil
            }
            return (snapshot, percent)
        }
        guard let lowest = candidates.min(by: { lhs, rhs in
            if lhs.percent != rhs.percent { return lhs.percent < rhs.percent }
            return lhs.snapshot.displayName < rhs.snapshot.displayName
        }) else {
            return nil
        }

        return AgentQuotaMenuSummary(
            lowestRemainingPercent: lowest.percent,
            providerID: lowest.snapshot.id,
            providerDisplayName: lowest.snapshot.displayName,
            status: lowest.snapshot.status,
            text: "🤖 \(QuotaFormatting.percentString(lowest.percent))"
        )
    }

    public static func sorted(_ snapshots: [AgentQuotaSnapshot]) -> [AgentQuotaSnapshot] {
        snapshots.sorted { lhs, rhs in
            let leftRank = QuotaStatusPolicy.sortRank(for: lhs.status)
            let rightRank = QuotaStatusPolicy.sortRank(for: rhs.status)
            if leftRank != rightRank { return leftRank < rightRank }

            switch (lhs.remainingPercent, rhs.remainingPercent) {
            case let (left?, right?) where left != right:
                return left < right
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
            }
        }
    }

    private static func fetchAll(
        providers: [any AgentQuotaProvider],
        timeout: TimeInterval,
        now: @escaping @Sendable () -> Date
    ) async -> [AgentQuotaSnapshot] {
        await withTaskGroup(of: AgentQuotaSnapshot.self) { group in
            for provider in providers {
                group.addTask {
                    await fetchOneWithTimeout(provider: provider, timeout: timeout, now: now)
                }
            }

            var snapshots: [AgentQuotaSnapshot] = []
            for await snapshot in group {
                snapshots.append(snapshot)
            }
            return sorted(snapshots)
        }
    }

    private static func fetchOneWithTimeout(
        provider: any AgentQuotaProvider,
        timeout: TimeInterval,
        now: @escaping @Sendable () -> Date
    ) async -> AgentQuotaSnapshot {
        await raceWithTimeout(
            timeout: timeout,
            operation: {
                await provider.fetchQuota()
            },
            timeoutValue: {
                AgentQuotaSnapshot(
                    id: provider.providerID,
                    displayName: provider.displayName,
                    status: .unavailable,
                    remainingPercent: nil,
                    usageSummary: "查询超时，暂未获取到额度",
                    resetsAt: nil,
                    updatedAt: now()
                )
            }
        )
    }
}

private final class QuotaRaceState: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    private var tasks: [Task<Void, Never>] = []

    func claim() -> Bool {
        lock.lock()
        if claimed {
            lock.unlock()
            return false
        }
        claimed = true
        let tasksToCancel = tasks
        lock.unlock()

        for task in tasksToCancel {
            task.cancel()
        }
        return true
    }

    func register(_ task: Task<Void, Never>) {
        lock.lock()
        if claimed {
            lock.unlock()
            task.cancel()
            return
        }
        tasks.append(task)
        lock.unlock()
    }
}

func raceWithTimeout<Value: Sendable>(
    timeout: TimeInterval,
    operation: @escaping @Sendable () async -> Value,
    timeoutValue: @escaping @Sendable () -> Value
) async -> Value {
    let state = QuotaRaceState()
    let boundedTimeout = max(0.05, timeout)
    let nanoseconds = UInt64(boundedTimeout * 1_000_000_000)

    return await withCheckedContinuation { continuation in
        let operationTask = Task {
            let value = await operation()
            if state.claim() {
                continuation.resume(returning: value)
            }
        }
        state.register(operationTask)

        let timeoutTask = Task {
            do {
                try await Task.sleep(nanoseconds: nanoseconds)
            } catch {
                return
            }
            if state.claim() {
                continuation.resume(returning: timeoutValue())
            }
        }
        state.register(timeoutTask)
    }
}
