#if os(macOS)
import DeckBarMacOS
import Foundation
import Security

/// Caller gate for the privileged helper's Mach service.
///
/// Any local process can look up `com.deckbar.power-helper`, so accepting
/// connections unconditionally would let arbitrary software set (and
/// heartbeat-renew) a system-wide `disablesleep`. The lease cap in
/// `DeckBarPowerHelper` bounds the damage; this check keeps non-DeckBar
/// callers out entirely.
///
/// Policy:
/// - The caller must run as the same user as the helper's expected owner
///   is *not* assumed (the helper is a root daemon; the app runs as the
///   console user), so UID alone cannot authenticate the app.
/// - The caller code must carry bundle identifier
///   `com.wangdada8208.deckbar` (the unit under test / the shipped app).
///   With a Developer ID signature this pins the TeamIdentifier too via
///   the requirement below; ad-hoc builds share a signing identity with
///   any other ad-hoc binary, so the bundle-ID check is the strongest
///   anchor available there and the lease cap remains the hard bound.
enum PowerHelperCallerAccess {
    static let expectedBundleIdentifier = "com.wangdada8208.deckbar"

    static func shouldAccept(_ connection: NSXPCConnection) -> Bool {
        // `auditToken` bridges to `Data` containing the auditToken_t bytes,
        // which is exactly what `kSecGuestAttributeAudit` expects.
        let auditTokenData = Data(bytes: connection.auditToken, count: MemoryLayout.size(ofValue: connection.auditToken))
        guard let guest = SecCodeCopyGuestWithAttributes(
            nil,
            [kSecGuestAttributeAudit: auditTokenData] as NSDictionary,
            nil
        )?.takeRetainedValue() else {
            return false
        }
        return isExpectedCaller(guest)
    }

    static func isExpectedCaller(_ code: SecCode) -> Bool {
        var info: CFDictionary?
        guard SecCodeCopyStaticCode(code, SecCSDefaultFlags, &info) == errSecSuccess,
              let dictionary = info as? [String: Any],
              let bundleIdentifier = dictionary[kSecCodeInfoIdentifier as String] as? String
        else {
            return false
        }
        guard bundleIdentifier == expectedBundleIdentifier else { return false }
        // When both binaries carry a real TeamIdentifier (Developer ID
        // builds), require them to match; ad-hoc builds report none on
        // either side and fall back to the bundle identifier alone.
        let callerTeam = dictionary[kSecCodeInfoTeamIdentifier as String] as? String
        let helperTeam = helperTeamIdentifier()
        if let callerTeam, let helperTeam {
            return callerTeam == helperTeam
        }
        return true
    }

    private static func helperTeamIdentifier() -> String? {
        var code: SecStaticCode?
        guard SecCodeCopySelf(SecCSDefaultFlags, &code) == errSecSuccess,
              let code,
              var info: CFDictionary?,
              SecCodeCopyStaticCode(code, SecCSDefaultFlags, &info) == errSecSuccess,
              let dictionary = info as? [String: Any]
        else {
            return nil
        }
        return dictionary[kSecCodeInfoTeamIdentifier as String] as? String
    }
}

final class PowerHelperListenerDelegate: NSObject, NSXPCListenerDelegate {
    private let helper = DeckBarPowerHelper()

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard PowerHelperCallerAccess.shouldAccept(connection) else { return false }
        connection.exportedInterface = NSXPCInterface(with: ClamshellHelperProtocol.self)
        connection.exportedObject = helper
        // Bound this connection's lease to the connection itself: when the
        // app quits or the connection drops, the helper disarms instead of
        // waiting out the watchdog. (`DeckBarPowerHelper` also caps every
        // lease, so this is defense in depth.)
        connection.invalidationHandler = { [weak self] in
            self?.helper.disarmForConnectionInvalidation()
        }
        connection.interruptionHandler = { [weak self] in
            self?.helper.disarmForConnectionInvalidation()
        }
        connection.resume()
        return true
    }
}

let delegate = PowerHelperListenerDelegate()
let listener = NSXPCListener(machServiceName: "com.deckbar.power-helper")
listener.delegate = delegate
listener.resume()
RunLoop.current.run()
#else
import Foundation
print("DeckBarPowerHelper is only supported on macOS.")
#endif
