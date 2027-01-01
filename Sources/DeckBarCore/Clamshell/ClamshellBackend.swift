import Foundation

public protocol ClamshellBackend: Sendable {
    func helperStatus() -> ClamshellHelperStatus
    func installHelper() -> ClamshellHelperStatus
    func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?)
    func disarmSafely() async -> Bool
    func isSleepDisabled() async -> Bool?
    func helperRuntimeStatus() async -> ClamshellHelperRuntimeStatus?
    /// Renews the helper-side lease while sleep-disable stays armed.
    /// Default implementation refuses, which keeps lease-less backends
    /// failing closed through the coordinator's safety loop.
    func heartbeatClamshellLease(leaseSeconds: Int) async -> Bool
}

public extension ClamshellBackend {
    func isSleepDisabled() async -> Bool? { nil }

    func helperRuntimeStatus() async -> ClamshellHelperRuntimeStatus? {
        guard let isSleepDisabled = await isSleepDisabled() else { return nil }
        return ClamshellHelperRuntimeStatus(isSleepDisabled: isSleepDisabled)
    }

    func heartbeatClamshellLease(leaseSeconds: Int) async -> Bool { false }

    func installHelper() -> ClamshellHelperStatus {
        .unavailable("当前后端不支持安装特权助手。")
    }
}
