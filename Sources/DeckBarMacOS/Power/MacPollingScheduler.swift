import Foundation

@MainActor
final class MacPollingScheduler {
    enum Job: Hashable {
        case telemetry, power, quota, bluetooth, updates
    }

    private final class Entry {
        let interval: Duration
        let tolerance: Duration
        var deadline: ContinuousClock.Instant
        var wakeTolerance: Duration
        let action: @MainActor () async -> Void
        var task: Task<Void, Never>?

        init(interval: Duration, tolerance: Duration, deadline: ContinuousClock.Instant, wakeTolerance: Duration,
             action: @escaping @MainActor () async -> Void) {
            self.interval = interval
            self.tolerance = tolerance
            self.deadline = deadline
            self.wakeTolerance = wakeTolerance
            self.action = action
        }
    }

    private let clock = ContinuousClock()
    private var entries: [Job: Entry] = [:]
    private var wake: Task<Void, Never>?

    static func defaultTolerance(for interval: Duration) -> Duration {
        max(.zero, min(.seconds(5), interval * 0.2))
    }

    var scheduledJobs: Set<Job> {
        Set(entries.keys)
    }

    var isIdle: Bool {
        entries.isEmpty && wake == nil
    }

    func tolerance(for job: Job) -> Duration? {
        entries[job]?.tolerance
    }

    func interval(for job: Job) -> Duration? {
        entries[job]?.interval
    }

    func schedule(_ job: Job, every interval: Duration, tolerance: Duration, firstDelay: Duration = .zero,
                  replacing: Bool = false, action: @escaping @MainActor () async -> Void) {
        _ = replacing
        let resolvedTolerance = tolerance > .zero ? tolerance : Self.defaultTolerance(for: interval)
        let initialTolerance = firstDelay > .zero ? min(resolvedTolerance, firstDelay * 0.25) : .zero
        entries[job]?.task?.cancel()
        entries[job] = Entry(interval: interval, tolerance: resolvedTolerance, deadline: clock.now + firstDelay,
                             wakeTolerance: initialTolerance, action: action)
        arm()
    }

    func cancel(_ job: Job) {
        guard let entry = entries.removeValue(forKey: job) else { return }
        entry.task?.cancel()
        arm()
    }

    func stop() {
        wake?.cancel()
        wake = nil
        for entry in entries.values { entry.task?.cancel() }
        entries.removeAll()
    }

    private func arm() {
        wake?.cancel()
        wake = nil
        let pending = entries.values.filter { $0.task == nil }
        guard let first = pending.min(by: { $0.deadline < $1.deadline }) else { return }
        let deadline = first.deadline
        if deadline <= clock.now {
            runDueJobs()
            return
        }
        let latest = pending.map { $0.deadline + $0.wakeTolerance }.min() ?? deadline
        let tolerance = max(.zero, deadline.duration(to: latest))
        wake = Task { [weak self, clock] in
            do {
                try await clock.sleep(until: deadline, tolerance: tolerance)
            } catch {
                // Cancelled sleep: whoever cancelled us (`arm`/`stop`)
                // already installed the successor wake or cleared all
                // jobs, so there is nothing to re-arm here. Re-arming
                // from the cancelled task would cancel its successor
                // and churn forever.
                return
            }
            guard !Task.isCancelled else { return }
            self?.runDueJobs()
        }
    }

    private func runDueJobs() {
        let now = clock.now
        for (job, entry) in entries where entry.task == nil && entry.deadline <= now {
            entry.task = Task { [weak self, weak entry] in
                guard let entry, !Task.isCancelled else {
                    // Cancelled before it started: clear the slot and
                    // re-arm, otherwise the `task == nil` filters in
                    // `arm`/`runDueJobs` exclude this job forever.
                    // `entry` here is still Entry? (guard failed); rebind
                    // before touching members (B5 Swift 6 optional access).
                    if let self, let entry, self.entries[job] === entry {
                        entry.task = nil
                        self.arm()
                    }
                    return
                }
                await entry.action()
                guard let self, self.entries[job] === entry else { return }
                entry.task = nil
                entry.deadline = self.clock.now + entry.interval
                entry.wakeTolerance = entry.tolerance
                self.arm()
            }
        }
        arm()
    }
}
