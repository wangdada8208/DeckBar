#if os(macOS)
import DeckBarMacOS
import Foundation

/// Caller gate for the privileged helper's Mach service (B2/B3).
///
/// Any local process can look up `com.deckbar.power-helper`, so accepting
/// connections unconditionally would let arbitrary software set (and
/// heartbeat-renew) a system-wide `disablesleep`. The lease cap in
/// `DeckBarPowerHelper` bounds the damage; the gate below keeps
/// non-DeckBar callers out entirely.
///
/// The gate uses the public macOS 13+ code-signing requirement API
/// (`NSXPCListener.setConnectionCodeSigningRequirement`) instead of the
/// previous hand-rolled audit-token/SecCode check, which relied on the
/// non-public `NSXPCConnection.auditToken` SPI and misused
/// `SecCodeCopyGuestWithAttributes` (both failed Swift 6 compilation).
/// The requirement pins the caller bundle identifier; with a Developer
/// ID signature it can additionally pin `anchor apple generic and
/// certificate leaf[subject.CN] = "..."` when distribution signing is
/// configured — ad-hoc builds have no team identity to pin, so the
/// bundle identifier plus the 120s lease cap remain the hard bounds.
private let deckBarCodeSigningRequirement = "identifier \"com.wangdada8208.deckbar\""

final class PowerHelperListenerDelegate: NSObject, NSXPCListenerDelegate {
    private let helper = DeckBarPowerHelper()

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: ClamshellHelperProtocol.self)
        connection.exportedObject = helper
        // P0-1: deliberately NO invalidation/interruption disarm handler.
        // The client reuses one persistent connection, and short-lived
        // status/heartbeat connections must never tear down a lease the
        // app just armed. Orphaned leases are bounded by the ≤30s client
        // lease (≤120s cap) and reclaimed by the helper watchdog; a
        // graceful app quit disarms explicitly via prepareForTermination.
        connection.resume()
        return true
    }
}

let delegate = PowerHelperListenerDelegate()
let listener = NSXPCListener(machServiceName: "com.deckbar.power-helper")
listener.delegate = delegate
listener.setConnectionCodeSigningRequirement(deckBarCodeSigningRequirement)
listener.resume()
RunLoop.current.run()
#else
import Foundation
print("DeckBarPowerHelper is only supported on macOS.")
#endif
