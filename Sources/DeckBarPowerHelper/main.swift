#if os(macOS)
import Darwin
import DeckBarCore
import DeckBarMacOS
import Foundation
import os
import Security

/// Caller gate for the privileged helper's Mach service (B2/B3).
///
/// Any local process can look up `com.deckbar.power-helper`, so accepting
/// connections unconditionally would let arbitrary software set (and
/// heartbeat-renew) a system-wide `disablesleep`. The lease cap in
/// `DeckBarPowerHelper` bounds the damage; the gate below keeps
/// non-DeckBar callers out entirely.
///
/// The gate uses the public macOS 13+ code-signing requirement API
/// (`NSXPCListener.setConnectionCodeSigningRequirement`). At startup, the
/// helper inspects its own code signature via Security framework APIs and
/// pins callers to both DeckBar's bundle identifier and an Apple-anchored
/// Developer ID certificate matching the helper's own Team ID. Release
/// builds fail closed if no valid Team ID is present; only `#if DEBUG`
/// builds fall back to the bundle identifier alone for local ad-hoc runs.
private func currentHelperTeamIdentifier() -> String? {
    var selfCode: SecCode?
    guard SecCodeCopySelf(SecCSFlags(), &selfCode) == errSecSuccess, let selfCode else {
        return nil
    }

    var staticCode: SecStaticCode?
    guard SecCodeCopyStaticCode(selfCode, SecCSFlags(), &staticCode) == errSecSuccess, let staticCode else {
        return nil
    }

    var signingInfo: CFDictionary?
    let flags = SecCSFlags(rawValue: UInt32(kSecCSSigningInformation))
    guard SecCodeCopySigningInformation(staticCode, flags, &signingInfo) == errSecSuccess,
          let info = signingInfo as? [String: Any]
    else {
        return nil
    }

    return info[kSecCodeInfoTeamIdentifier as String] as? String
}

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

#if DEBUG
private let isDebugBuild = true
#else
private let isDebugBuild = false
#endif

private let logger = Logger(subsystem: "com.deckbar.power-helper", category: "CodeSigning")

guard let deckBarCodeSigningRequirement = PowerHelperCodeSigningPolicy.connectionCodeSigningRequirement(
    teamIdentifier: currentHelperTeamIdentifier(),
    isDebugBuild: isDebugBuild
) else {
    let message = "DeckBarPowerHelper: refusing to start without a valid Developer ID Team ID code-signing requirement."
    logger.error("\(message, privacy: .public)")
    if let data = "\(message)\n".data(using: .utf8) {
        FileHandle.standardError.write(data)
    }
    exit(EXIT_FAILURE)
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
