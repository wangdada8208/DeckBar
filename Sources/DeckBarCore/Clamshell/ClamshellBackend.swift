import Foundation

public protocol ClamshellBackend: Sendable {
    func helperStatus() -> ClamshellHelperStatus
    func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?)
    func disarmSafely() async -> Bool
}
