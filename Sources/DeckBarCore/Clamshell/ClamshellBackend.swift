import Foundation

public protocol ClamshellBackend: Sendable {
    func helperStatus() -> ClamshellHelperStatus
    func installHelper() -> ClamshellHelperStatus
    func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?)
    func disarmSafely() async -> Bool
    func isSleepDisabled() async -> Bool?
}

public extension ClamshellBackend {
    func isSleepDisabled() async -> Bool? { nil }

    func installHelper() -> ClamshellHelperStatus {
        .unavailable("当前后端不支持安装特权助手。")
    }
}
