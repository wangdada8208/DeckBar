#if os(macOS)
import Foundation

@objc(DeckBarClamshellHelperProtocol)
public protocol ClamshellHelperProtocol {
    func setDisableSleep(_ enabled: Bool, leaseSeconds: Int, reply: @escaping (Bool, String?) -> Void)
    func heartbeat(leaseSeconds: Int, reply: @escaping (Bool) -> Void)
    func queryStatus(reply: @escaping (NSDictionary) -> Void)
}
#endif
