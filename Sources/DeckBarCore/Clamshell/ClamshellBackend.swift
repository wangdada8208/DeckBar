import Foundation

public protocol ClamshellBackend: Sendable {
    func helperStatus() -> ClamshellHelperStatus
    func installHelper() -> ClamshellHelperStatus
    func installHelperOutcome() -> ClamshellHelperInstallOutcome
    func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?)
    func disarmSafely() async -> Bool
    func isSleepDisabled() async -> Bool?
    func helperRuntimeStatus() async -> ClamshellHelperRuntimeStatus?
    func repairUnresponsiveHelper() async -> ClamshellHelperInstallOutcome?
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

    func repairUnresponsiveHelper() async -> ClamshellHelperInstallOutcome? { nil }

    func heartbeatClamshellLease(leaseSeconds: Int) async -> Bool { false }

    func installHelper() -> ClamshellHelperStatus {
        .unavailable("当前后端不支持安装特权助手。")
    }

    func installHelperOutcome() -> ClamshellHelperInstallOutcome {
        let status = installHelper()
        switch status {
        case .ready:
            return ClamshellHelperInstallOutcome(status: .ready)
        case .needsApproval:
            return ClamshellHelperInstallOutcome(status: .needsApproval, requiresSystemApprovalGuide: true)
        case .notInstalled:
            return ClamshellHelperInstallOutcome(status: .notInstalled)
        case .unavailable(let message):
            return ClamshellHelperInstallOutcome(status: .unavailable(message), diagnosticMessage: message)
        }
    }
}
