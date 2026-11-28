#if os(macOS)
import DeckBarMacOS
import Foundation

final class PowerHelperListenerDelegate: NSObject, NSXPCListenerDelegate {
    private let helper = DeckBarPowerHelper()

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: ClamshellHelperProtocol.self)
        connection.exportedObject = helper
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
