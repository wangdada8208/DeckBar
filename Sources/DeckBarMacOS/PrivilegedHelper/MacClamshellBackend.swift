#if os(macOS)
import Foundation
import ServiceManagement
import DeckBarCore

public final class MacClamshellBackend: ClamshellBackend, @unchecked Sendable {
    public let plistName: String
    public let machServiceName: String

    /// Hard ceiling for any single helper round-trip. The helper runs its
    /// pmset commands synchronously on a serial queue, so a wedged helper
    /// (SIGSTOP, hung `pmset`, deadlocked watchdog) would otherwise leave
    /// the `CheckedContinuation` pending forever and permanently wedge the
    /// coordinator's single-flight clamshell safety evaluation.
    static let xpcTimeoutSeconds: TimeInterval = 5

    // P0-1: ONE persistent connection reused by every round-trip.
    // The previous one-connection-per-request model invalidated the
    // connection right after each reply; combined with the helper's
    // former invalidation-disarm handler that tore down a just-armed
    // `disablesleep` lease within seconds (clamshell mode self-disarmed
    // at the first 10s heartbeat). The connection is now invalidated
    // only on timeout/error (wedged helper) and rebuilt lazily.
    private let connectionLock = NSLock()
    private var sharedConnection: NSXPCConnection?
    private var repairGeneration: UInt64 = 0
    private var activeRepairTask: Task<ClamshellHelperInstallOutcome, Never>?

    public init(
        plistName: String = "com.deckbar.power-helper.plist",
        machServiceName: String = "com.deckbar.power-helper"
    ) {
        self.plistName = plistName
        self.machServiceName = machServiceName
    }

    deinit {
        sharedConnection?.invalidate()
    }

    public func helperStatus() -> ClamshellHelperStatus {
        Self.mapServiceStatus(SMAppService.daemon(plistName: plistName).status)
    }

    public func installHelper() -> ClamshellHelperStatus {
        installHelperOutcome().status
    }

    public func installHelperOutcome() -> ClamshellHelperInstallOutcome {
        let service = SMAppService.daemon(plistName: plistName)
        return ClamshellHelperRegistration.installOutcome(
            status: { Self.mapServiceStatus(service.status) },
            register: { try service.register() },
            formatError: { DeckBarErrorFormatter.clamshellInstallFailureMessage(for: $0) }
        )
    }

    public func repairUnresponsiveHelper() async -> ClamshellHelperInstallOutcome? {
        let task = activeOrNewRepairTask()
        return await task.value
    }

    private func activeOrNewRepairTask() -> Task<ClamshellHelperInstallOutcome, Never> {
        connectionLock.withLock {
            if let existing = activeRepairTask {
                return existing
            }
            repairGeneration &+= 1
            let generation = repairGeneration
            let newTask = Task { [weak self] () -> ClamshellHelperInstallOutcome in
                guard let self else {
                    return ClamshellHelperInstallOutcome(status: .ready)
                }
                let outcome = await self.performHelperRepair()
                self.clearActiveRepairTask(generation: generation)
                return outcome
            }
            activeRepairTask = newTask
            return newTask
        }
    }

    private func performHelperRepair() async -> ClamshellHelperInstallOutcome {
        let plistName = self.plistName
        invalidateCurrentSharedConnection()
        let outcome = await ClamshellHelperRegistration.repairApprovedHelper(
            status: { Self.mapServiceStatus(SMAppService.daemon(plistName: plistName).status) },
            unregister: {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    SMAppService.daemon(plistName: plistName).unregister { error in
                        if let error {
                            continuation.resume(throwing: error)
                        } else {
                            continuation.resume()
                        }
                    }
                }
            },
            waitAfterUnregister: {
                for _ in 0..<10 {
                    if SMAppService.daemon(plistName: plistName).status != .enabled {
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                try? await Task.sleep(for: .milliseconds(150))
            },
            register: { try SMAppService.daemon(plistName: plistName).register() },
            formatError: { DeckBarErrorFormatter.clamshellInstallFailureMessage(for: $0) }
        )
        invalidateCurrentSharedConnection()
        return outcome
    }

    private func clearActiveRepairTask(generation: UInt64) {
        connectionLock.lock()
        if repairGeneration == generation {
            activeRepairTask = nil
        }
        connectionLock.unlock()
    }

    private static func mapServiceStatus(_ status: SMAppService.Status) -> ClamshellHelperStatus {
        switch status {
        case .notRegistered:
            return .notInstalled
        case .requiresApproval:
            return .needsApproval
        case .enabled:
            return .ready
        case .notFound:
            return .unavailable("特权助手描述文件未打包进应用。")
        @unknown default:
            return .unavailable("未知的特权助手状态。")
        }
    }

    public func setDisableSleep(_ enabled: Bool, leaseSeconds: Int = 30) async -> (success: Bool, errorMessage: String?) {
        await performXPC { proxy, resumer, _ in
            proxy.setDisableSleep(enabled, leaseSeconds: leaseSeconds) { success, errorMessage in
                resumer.resume((success, errorMessage))
            }
        } makeFallback: { timedOut, error in
            if timedOut {
                return (false, "特权助手无响应（\(Int(Self.xpcTimeoutSeconds)) 秒超时）。")
            }
            return (false, error?.localizedDescription)
        }
    }

    public func heartbeatClamshellLease(leaseSeconds: Int = 30) async -> Bool {
        await performXPC { proxy, resumer, _ in
            proxy.heartbeat(leaseSeconds: leaseSeconds) { success in
                resumer.resume(success)
            }
        } makeFallback: { _, _ in
            false
        }
    }

    public func queryHelperStatus() async -> [String: NSNumber]? {
        await performXPC { proxy, resumer, _ in
            proxy.queryStatus { status in
                // Tolerate bridged value types without dropping the reply.
                // B7: `compactMapValues` is a Swift Dictionary method;
                // NSDictionary has no such member — bridge first.
                let bridged = (status as? [String: Any] ?? [:]).compactMapValues { $0 as? NSNumber }
                resumer.resume(bridged)
            }
        } makeFallback: { _, _ in
            nil
        }
    }

    public func isSleepDisabled() async -> Bool? {
        await queryHelperStatus()?["disableSleepEnabled"]?.boolValue
    }

    public func helperRuntimeStatus() async -> ClamshellHelperRuntimeStatus? {
        await performXPC { proxy, resumer, _ in
            proxy.queryStatus { status in
                guard let raw = status as? [String: Any],
                      let isSleepDisabled = (raw["disableSleepEnabled"] as? NSNumber)?.boolValue
                else {
                    resumer.resume(nil)
                    return
                }
                let recoveryPending = (raw["recoveryPending"] as? NSNumber)?.boolValue ?? false
                let recoveryErrorMessage = raw["recoveryError"] as? String
                resumer.resume(ClamshellHelperRuntimeStatus(
                    isSleepDisabled: isSleepDisabled,
                    recoveryPending: recoveryPending,
                    recoveryErrorMessage: recoveryErrorMessage
                ))
            }
        } makeFallback: { _, _ in
            nil
        }
    }

    public func disarmSafely() async -> Bool {
        let result = await setDisableSleep(false, leaseSeconds: 30)
        return result.success
    }

    /// The reused persistent connection, created lazily on first use.
    private func connection() -> NSXPCConnection {
        connectionLock.lock()
        defer { connectionLock.unlock() }
        if let sharedConnection { return sharedConnection }
        let newConnection = NSXPCConnection(machServiceName: machServiceName, options: .privileged)
        newConnection.remoteObjectInterface = NSXPCInterface(with: ClamshellHelperProtocol.self)
        newConnection.resume()
        sharedConnection = newConnection
        return newConnection
    }

    /// Drops the shared connection (timeout/error only) so the next
    /// round-trip rebuilds it. Identity-checked: a stale timeout from a
    /// replaced connection must not tear down its successor.
    private func invalidateCurrentSharedConnection() {
        connectionLock.lock()
        let current = sharedConnection
        sharedConnection = nil
        connectionLock.unlock()
        current?.invalidate()
    }

    private func invalidateSharedConnection(_ suspect: NSXPCConnection) {
        connectionLock.lock()
        let shouldInvalidate = sharedConnection === suspect
        if shouldInvalidate { sharedConnection = nil }
        connectionLock.unlock()
        if shouldInvalidate { suspect.invalidate() }
    }

    /// One helper round-trip with a hard timeout over the persistent
    /// connection.
    ///
    /// Exactly one of {reply, error handler, timeout} resumes the
    /// continuation (atomic claim in `XPCResumer`). Replies keep the
    /// connection alive for reuse; only timeout/error invalidate it
    /// (and the next round-trip rebuilds), so a wedged helper cannot
    /// keep the safety evaluation chain blocked behind it.
    private func performXPC<Value: Sendable>(
        _ request: (_ proxy: ClamshellHelperProtocol, _ resumer: XPCResumer<Value>, _ connection: NSXPCConnection) -> Void,
        makeFallback: @escaping @Sendable (_ timedOut: Bool, _ error: Error?) -> Value
    ) async -> Value {
        await withCheckedContinuation { (continuation: CheckedContinuation<Value, Never>) in
            let resumer = XPCResumer<Value>(continuation: continuation)
            let connection = self.connection()
            let boxedConnection = UncheckedXPCConnection(value: connection)

            resumer.scheduleTimeout(after: Self.xpcTimeoutSeconds) { [weak self] in
                resumer.resume(makeFallback(true, nil))
                self?.invalidateSharedConnection(boxedConnection.value)
            }

            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ [weak self] error in
                resumer.resume(makeFallback(false, error))
                self?.invalidateSharedConnection(boxedConnection.value)
            }) as? ClamshellHelperProtocol else {
                resumer.resume(makeFallback(false, nil))
                invalidateSharedConnection(connection)
                return
            }

            request(proxy, resumer, connection)
        }
    }
}

/// NSXPCConnection is not Sendable; the timeout/error handlers are the only
/// places that capture it across isolation boundaries, and they only ever
/// call `invalidateSharedConnection` (lock-guarded identity check).
private struct UncheckedXPCConnection: @unchecked Sendable {
    let value: NSXPCConnection
}

private final class XPCResumer<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Never>?
    private var timeoutWorkItem: DispatchWorkItem?

    init(continuation: CheckedContinuation<Value, Never>) {
        self.continuation = continuation
    }

    /// Arms the one-shot timeout. Idempotent: only the first call counts,
    /// and a reply that arrived first makes the timeout a no-op.
    func scheduleTimeout(after seconds: TimeInterval, action: @escaping @Sendable () -> Void) {
        let workItem = DispatchWorkItem(block: action)
        lock.lock()
        guard timeoutWorkItem == nil, continuation != nil else {
            lock.unlock()
            return
        }
        timeoutWorkItem = workItem
        lock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: workItem)
    }

    func resume(_ value: Value) {
        lock.lock()
        let continuation = self.continuation
        let workItem = timeoutWorkItem
        self.continuation = nil
        self.timeoutWorkItem = nil
        lock.unlock()
        workItem?.cancel()
        continuation?.resume(returning: value)
    }
}
#endif
