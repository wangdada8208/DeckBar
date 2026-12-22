#if os(macOS)
import Carbon.HIToolbox
import Foundation

@MainActor
final class MacGlobalHotKeyManager {
    private final class RegistrationStorage: @unchecked Sendable {
        private let lock = NSLock()
        private var hotKeyRef: EventHotKeyRef?
        private var eventHandlerRef: EventHandlerRef?

        func store(hotKeyRef: EventHotKeyRef?, eventHandlerRef: EventHandlerRef?) {
            lock.lock()
            self.hotKeyRef = hotKeyRef
            self.eventHandlerRef = eventHandlerRef
            lock.unlock()
        }

        func unregisterAll() {
            lock.lock()
            let currentHotKey = hotKeyRef
            let currentHandler = eventHandlerRef
            hotKeyRef = nil
            eventHandlerRef = nil
            lock.unlock()

            if let currentHotKey {
                UnregisterEventHotKey(currentHotKey)
            }
            if let currentHandler {
                RemoveEventHandler(currentHandler)
            }
        }
    }

    private static let hotKeySignature: OSType = 0x444B_4252  // 'DKBR'
    private static let clipboardHotKeyID: UInt32 = 1

    private let onTrigger: @MainActor () -> Void
    private let storage = RegistrationStorage()
    private var isRegistered = false

    init(onTrigger: @escaping @MainActor () -> Void) {
        self.onTrigger = onTrigger
    }

    deinit {
        storage.unregisterAll()
    }

    func setEnabled(_ enabled: Bool) {
        if enabled {
            registerIfNeeded()
        } else {
            unregister()
        }
    }

    func stop() {
        unregister()
    }

    fileprivate func handleHotKeyPressed() {
        onTrigger()
    }

    private func registerIfNeeded() {
        guard !isRegistered else { return }

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        var handlerRef: EventHandlerRef?
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            deckBarGlobalHotKeyCallback,
            1,
            &eventType,
            userData,
            &handlerRef
        )
        guard installStatus == noErr, let handlerRef else {
            return
        }

        let hotKeyID = EventHotKeyID(signature: Self.hotKeySignature, id: Self.clipboardHotKeyID)
        var hotKeyRef: EventHotKeyRef?
        let registerStatus = RegisterEventHotKey(
            UInt32(kVK_ANSI_V),
            UInt32(cmdKey | shiftKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        guard registerStatus == noErr, let hotKeyRef else {
            RemoveEventHandler(handlerRef)
            return
        }

        storage.store(hotKeyRef: hotKeyRef, eventHandlerRef: handlerRef)
        isRegistered = true
    }

    private func unregister() {
        storage.unregisterAll()
        isRegistered = false
    }
}

private func deckBarGlobalHotKeyCallback(
    nextHandler: EventHandlerCallRef?,
    event: EventRef?,
    userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }

    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )
    guard status == noErr, hotKeyID.id == 1 else {
        return OSStatus(eventNotHandledErr)
    }

    let manager = Unmanaged<MacGlobalHotKeyManager>.fromOpaque(userData).takeUnretainedValue()
    Task { @MainActor in
        manager.handleHotKeyPressed()
    }
    return noErr
}
#endif
