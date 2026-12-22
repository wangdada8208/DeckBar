import Foundation

public protocol ClamshellBackend: Sendable {
    func helperStatus() -> ClamshellHelperStatus
    func installHelper() -> ClamshellHelperStatus
    func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?)
    func disarmSafely() async -> Bool
    func isSleepDisabled() async -> Bool?
    /// Renews the helper-side lease while sleep-disable stays armed.
    /// Default implementation refuses, which keeps lease-less backends
    /// failing closed through the coordinator's safety loop.
    func heartbeatClamshellLease(leaseSeconds: Int) async -> Bool
}

extension ClamshellBackend {
    public func isSleepDisabled() async -> Bool? { nil }

    public func heartbeatClamshellLease(leaseSeconds: Int) async -> Bool { false }

    public func installHelper() -> ClamshellHelperStatus {
        .unavailable("当前后端不支持安装特权助手。")
    }
}
