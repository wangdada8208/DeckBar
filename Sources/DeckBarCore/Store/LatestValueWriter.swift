/// Allows one hardware write per control to run, with one replaceable value behind it.
@MainActor
public final class LatestValueWriter<Key: Hashable & Sendable, Value: Equatable & Sendable> {
    private var pending: [Key: Value] = [:]
    private var workers: [Key: Task<Void, Never>] = [:]

    public init() {}

    public func isWriting(_ key: Key) -> Bool { workers[key] != nil }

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

    public func waitUntilIdle() async {
        while let worker = workers.values.first { await worker.value }
    }
}
