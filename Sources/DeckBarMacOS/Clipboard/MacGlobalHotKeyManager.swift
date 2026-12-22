#if os(macOS)
import Carbon.HIToolbox
import DeckBarCore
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

    private static let hotKeySignature: OSType = 0x444B_4252 // 'DKBR'
    private static let clipboardHotKeyID: UInt32 = 1

    private let onTrigger: @MainActor () -> Void
    private let storage = RegistrationStorage()

    init(onTrigger: @escaping @MainActor () -> Void) {
        self.onTrigger = onTrigger
    }

    deinit {
        storage.unregisterAll()
    }

    @discardableResult
    func configure(enabled: Bool, hotKey: ClipboardHotKey) -> ClipboardHotKeyRegistrationStatus {
        unregister()
        guard enabled else {
            return .disabled
        }
        return register(hotKey)
    }

    func stop() {
        unregister()
    }

    fileprivate func handleHotKeyPressed() {
        onTrigger()
    }

    private func register(_ hotKey: ClipboardHotKey) -> ClipboardHotKeyRegistrationStatus {
        guard hotKey.isValid else {
            return .conflict(hotKey, statusCode: Int32(paramErr))
        }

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
            return .conflict(hotKey, statusCode: Int32(installStatus))
        }

        let hotKeyID = EventHotKeyID(signature: Self.hotKeySignature, id: Self.clipboardHotKeyID)
        var hotKeyRef: EventHotKeyRef?
        let registerStatus = RegisterEventHotKey(
            hotKey.keyCode,
            hotKey.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        guard registerStatus == noErr, let hotKeyRef else {
            RemoveEventHandler(handlerRef)
            return .conflict(hotKey, statusCode: Int32(registerStatus))
        }

        storage.store(hotKeyRef: hotKeyRef, eventHandlerRef: handlerRef)
        return .registered(hotKey)
    }

    private func unregister() {
        storage.unregisterAll()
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
