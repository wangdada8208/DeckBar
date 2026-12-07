#if os(macOS)
import Foundation
import ServiceManagement
import DeckBarCore

public final class MacClamshellBackend: ClamshellBackend, @unchecked Sendable {
    public let plistName: String
    public let machServiceName: String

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
        await withCheckedContinuation { continuation in
            let resumer = XPCResumer<(success: Bool, errorMessage: String?)>(continuation: continuation)
            let connectionBox = XPCConnectionBox(connection: makeConnection())
            guard let proxy = connectionBox.connection.remoteObjectProxyWithErrorHandler({ error in
                resumer.resume((false, error.localizedDescription))
                connectionBox.connection.invalidate()
            }) as? ClamshellHelperProtocol else {
                resumer.resume((false, "无法创建特权助手 XPC 连接。"))
                connectionBox.connection.invalidate()
                return
            }

            proxy.setDisableSleep(enabled, leaseSeconds: leaseSeconds) { success, errorMessage in
                resumer.resume((success, errorMessage))
                connectionBox.connection.invalidate()
            }
        }
    }

    public func heartbeat(leaseSeconds: Int = 30) async -> Bool {
        await withCheckedContinuation { continuation in
            let resumer = XPCResumer<Bool>(continuation: continuation)
            let connectionBox = XPCConnectionBox(connection: makeConnection())
            guard let proxy = connectionBox.connection.remoteObjectProxyWithErrorHandler({ _ in
                resumer.resume(false)
                connectionBox.connection.invalidate()
            }) as? ClamshellHelperProtocol else {
                resumer.resume(false)
                connectionBox.connection.invalidate()
                return
            }

            proxy.heartbeat(leaseSeconds: leaseSeconds) { success in
                resumer.resume(success)
                connectionBox.connection.invalidate()
            }
        }
    }

    public func queryHelperStatus() async -> [String: NSNumber]? {
        await withCheckedContinuation { continuation in
            let resumer = XPCResumer<[String: NSNumber]?>(continuation: continuation)
            let connectionBox = XPCConnectionBox(connection: makeConnection())
            guard let proxy = connectionBox.connection.remoteObjectProxyWithErrorHandler({ _ in
                resumer.resume(nil)
                connectionBox.connection.invalidate()
            }) as? ClamshellHelperProtocol else {
                resumer.resume(nil)
                connectionBox.connection.invalidate()
                return
            }

            proxy.queryStatus { status in
                resumer.resume(status as? [String: NSNumber])
                connectionBox.connection.invalidate()
            }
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

    init(continuation: CheckedContinuation<Value, Never>) {
        self.continuation = continuation
    }

    func resume(_ value: Value) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: value)
    }
}
#endif
