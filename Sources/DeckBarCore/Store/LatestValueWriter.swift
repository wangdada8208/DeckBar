/// Allows one hardware write per control to run, with one replaceable value behind it.
@MainActor
public final class LatestValueWriter<Key: Hashable & Sendable, Value: Equatable & Sendable> {
    private var pending: [Key: Value] = [:]
    private var workers: [Key: Task<Void, Never>] = [:]

    public init() {}

    public func submit(
        _ value: Value,
        for key: Key,
        write: @escaping @MainActor (Key, Value) async -> Bool,
        didDrain: @escaping @MainActor (Key) -> Void = { _ in }
    ) {
        pending[key] = value
        guard workers[key] == nil else { return }
        workers[key] = Task {
            while let next = pending.removeValue(forKey: key) {
                let success = await write(key, next)
                if success, pending[key] == next { pending[key] = nil }
            }
            workers[key] = nil
            didDrain(key)
        }
    }

    public func waitUntilIdle(timeout: Duration = .seconds(2)) async {
        // `Task.value` cannot be raced with a timeout inside a structured
        // task group (the group waits for every child). Instead, observe
        // worker registration disappearing (set to nil on drain) with a
        // bounded poll, and give up at the deadline so a hung hardware
        // write never blocks termination forever.
        let deadline = ContinuousClock.now + timeout
        while !workers.isEmpty {
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else { return }
            try? await Task.sleep(for: min(remaining, .milliseconds(10)))
        }
    }
}
