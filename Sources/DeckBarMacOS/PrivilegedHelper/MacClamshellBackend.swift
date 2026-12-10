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

    public init(
        plistName: String = "com.deckbar.power-helper.plist",
        machServiceName: String = "com.deckbar.power-helper"
    ) {
        self.plistName = plistName
        self.machServiceName = machServiceName
    }

    public func helperStatus() -> ClamshellHelperStatus {
        let service = SMAppService.daemon(plistName: plistName)
        switch service.status {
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

    public func installHelper() -> ClamshellHelperStatus {
        let service = SMAppService.daemon(plistName: plistName)
        do {
            try service.register()
        } catch {
            return .unavailable(error.localizedDescription)
        }
        return helperStatus()
    }

    public func setDisableSleep(_ enabled: Bool, leaseSeconds: Int = 30) async -> (success: Bool, errorMessage: String?) {
        await performXPC { proxy, resumer, connectionBox in
            proxy.setDisableSleep(enabled, leaseSeconds: leaseSeconds) { success, errorMessage in
                resumer.resume((success, errorMessage))
                connectionBox.connection.invalidate()
            }
        } makeFallback: { timedOut, error in
            if timedOut {
                return (false, "特权助手无响应（\(Int(Self.xpcTimeoutSeconds)) 秒超时）。")
            }
            return (false, error?.localizedDescription)
        }
    }

    public func heartbeatClamshellLease(leaseSeconds: Int = 30) async -> Bool {
        await performXPC { proxy, resumer, connectionBox in
            proxy.heartbeat(leaseSeconds: leaseSeconds) { success in
                resumer.resume(success)
                connectionBox.connection.invalidate()
            }
        } makeFallback: { _, _ in
            false
        }
    }

    public func queryHelperStatus() async -> [String: NSNumber]? {
        await performXPC { proxy, resumer, connectionBox in
            proxy.queryStatus { status in
                // Tolerate bridged value types without dropping the reply.
                let bridged = (status as NSDictionary).compactMapValues { value in
                    value as? NSNumber
                } as [String: NSNumber]
                resumer.resume(bridged)
                connectionBox.connection.invalidate()
            }
        } makeFallback: { _, _ in
            nil
        }
    }

    public func isSleepDisabled() async -> Bool? {
        await queryHelperStatus()?["disableSleepEnabled"]?.boolValue
    }

    public func disarmSafely() async -> Bool {
        let result = await setDisableSleep(false, leaseSeconds: 30)
        return result.success
    }

    private func makeConnection() -> NSXPCConnection {
        let connection = NSXPCConnection(machServiceName: machServiceName, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: ClamshellHelperProtocol.self)
        connection.resume()
        return connection
    }

    /// One helper round-trip with a hard timeout.
    ///
    /// Exactly one of {reply, error handler, timeout} resumes the
    /// continuation (atomic claim in `XPCResumer`); the timeout also
    /// invalidates the connection so a wedged helper cannot keep the
    /// safety evaluation chain blocked behind it.
    private func performXPC<Value: Sendable>(
        _ request: (_ proxy: ClamshellHelperProtocol, _ resumer: XPCResumer<Value>, _ connectionBox: XPCConnectionBox) -> Void,
        makeFallback: @Sendable (_ timedOut: Bool, _ error: Error?) -> Value
    ) async -> Value {
        await withCheckedContinuation { (continuation: CheckedContinuation<Value, Never>) in
            let resumer = XPCResumer<Value>(continuation: continuation)
            let connectionBox = XPCConnectionBox(connection: makeConnection())

            resumer.scheduleTimeout(after: Self.xpcTimeoutSeconds) {
                resumer.resume(makeFallback(true, nil))
                connectionBox.connection.invalidate()
            }

            guard let proxy = connectionBox.connection.remoteObjectProxyWithErrorHandler({ error in
                resumer.resume(makeFallback(false, error))
                connectionBox.connection.invalidate()
            }) as? ClamshellHelperProtocol else {
                resumer.resume(makeFallback(false, nil))
                connectionBox.connection.invalidate()
                return
            }

            request(proxy, resumer, connectionBox)
        }
    }
}

private final class XPCConnectionBox: @unchecked Sendable {
    let connection: NSXPCConnection

    init(connection: NSXPCConnection) {
        self.connection = connection
    }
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
