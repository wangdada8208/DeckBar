import Dispatch
import Foundation

/// Thread-safe one-shot claim used to ensure termination replies and timeout
/// continuations execute at most once.
public final class OneShotGate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    public init() {}

    public func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !claimed else { return false }
        claimed = true
        return true
    }
}

/// Runs async termination cleanup with a strict wall-clock deadline backed by
/// a global dispatch queue timer, so a stalled actor, XPC call, or HAL queue
/// cannot hang process exit indefinitely.
public enum BoundedAsyncRunner {
    @discardableResult
    public static func run(
        timeout: Duration,
        operation: @escaping @Sendable () async -> Void
    ) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let gate = OneShotGate()
            let timerItem = DispatchWorkItem {
                if gate.claim() {
                    continuation.resume(returning: false)
                }
            }
            let delayNanoseconds = nanoseconds(from: timeout)
            DispatchQueue.global(qos: .userInitiated).asyncAfter(
                deadline: .now() + .nanoseconds(delayNanoseconds),
                execute: timerItem
            )
            Task.detached(priority: .userInitiated) {
                await operation()
                timerItem.cancel()
                if gate.claim() {
                    continuation.resume(returning: true)
                }
            }
        }
    }

    /// Schedules a non-MainActor deadline action on a global queue.
    @discardableResult
    public static func scheduleDeadline(
        after delay: Duration,
        action: @escaping @Sendable () -> Void
    ) -> DispatchWorkItem {
        let item = DispatchWorkItem(block: action)
        let delayNanoseconds = nanoseconds(from: delay)
        DispatchQueue.global(qos: .userInitiated).asyncAfter(
            deadline: .now() + .nanoseconds(delayNanoseconds),
            execute: item
        )
        return item
    }

    static func nanoseconds(from duration: Duration) -> Int {
        let components = duration.components
        let secondsPart = components.seconds.multipliedReportingOverflow(by: 1_000_000_000)
        if secondsPart.overflow {
            return components.seconds < 0 ? 0 : Int.max
        }
        let attoPart = components.attoseconds / 1_000_000_000
        let total = secondsPart.partialValue.addingReportingOverflow(attoPart)
        if total.overflow {
            return components.seconds < 0 ? 0 : Int.max
        }
        let clamped = max(0, total.partialValue)
        return Int(min(clamped, Int64(Int.max)))
    }
}

/// Coordinates the non-cancellable update-triggered exit path:
/// 1. Schedules a non-MainActor hard-exit deadline immediately.
/// 2. Runs UI dismissal, bounded cleanup, and graceful termination in a
///    detached task outside any cancellable background task group.
public actor UpdateExitSequencer {
    public static let defaultCleanupTimeout: Duration = .milliseconds(2500)
    public static let defaultHardExitDelay: Duration = .seconds(4)

    private var started = false
    private var hardExitItem: DispatchWorkItem?
    private var exitTask: Task<Void, Never>?

    public init() {}

    /// Starts the untracked termination sequence once and returns immediately
    /// so the caller's task can finish or be cancelled without affecting exit.
    @discardableResult
    public func begin(
        cleanupTimeout: Duration = defaultCleanupTimeout,
        hardExitDelay: Duration = defaultHardExitDelay,
        dismissUI: @escaping @Sendable () async -> Void,
        cleanup: @escaping @Sendable () async -> Void,
        terminate: @escaping @Sendable () async -> Void,
        forceExit: @escaping @Sendable () -> Void
    ) -> Bool {
        guard !started else { return false }
        started = true
        hardExitItem = BoundedAsyncRunner.scheduleDeadline(after: hardExitDelay) {
            forceExit()
        }
        exitTask = Task.detached(priority: .userInitiated) {
            await dismissUI()
            _ = await BoundedAsyncRunner.run(timeout: cleanupTimeout, operation: cleanup)
            await terminate()
        }
        return true
    }

    public func cancelHardExitForTesting() {
        hardExitItem?.cancel()
        hardExitItem = nil
    }

    public func waitForExitTaskForTesting() async {
        await exitTask?.value
    }
}
