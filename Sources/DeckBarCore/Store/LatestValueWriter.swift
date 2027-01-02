import Foundation

@MainActor
public final class LatestValueWriter<Key: Hashable & Sendable, Value: Equatable & Sendable> {
    private var pending: [Key: Value] = [:]
    private var workers: [Key: Task<Void, Never>] = [:]
    private var idleWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]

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
            if workers.isEmpty {
                resumeIdleWaiters()
            }
        }
    }

    public func waitUntilIdle(timeout: Duration = .seconds(2)) async {
        guard !workers.isEmpty, timeout > .zero, !Task.isCancelled else { return }
        let waiterID = UUID()
        let timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: timeout)
            self?.resumeIdleWaiter(id: waiterID)
        }
        defer { timeoutTask.cancel() }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                if workers.isEmpty || Task.isCancelled {
                    continuation.resume()
                    return
                }
                idleWaiters[waiterID] = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.resumeIdleWaiter(id: waiterID)
            }
        }
    }

    private func resumeIdleWaiter(id: UUID) {
        idleWaiters.removeValue(forKey: id)?.resume()
    }

    private func resumeIdleWaiters() {
        let waiters = idleWaiters
        idleWaiters.removeAll(keepingCapacity: false)
        for continuation in waiters.values {
            continuation.resume()
        }
    }
}
