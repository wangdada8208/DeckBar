#if os(macOS)
import AppKit
import CoreGraphics
import DeckBarCore
import Foundation

enum MediaKeyTapStatus: Equatable, Sendable {
    case disabled
    case active
    case needsAccessibilityPermission
}

final class MacMediaKeyController: @unchecked Sendable {
    private static let systemDefinedEventTypeRawValue: UInt32 = 14
    private static let defaultStepSize: Double = 0.05
    private static let fineStepSize: Double = 0.0125

    private let stateLock = NSLock()
    private var settings = DisplayControlSettings()
    private var displays: [DisplayItem] = []
    private var tornDown = false
    private let onAction: @MainActor @Sendable (MediaKeyAction, Double) -> Void

    // Written only on the main actor (`installTapOnMain`/`teardownTapOnMain`)
    // and read in `deinit` / the tap callback. Matches MacMouseScrollController.
    nonisolated(unsafe) private var eventTapPort: CFMachPort?
    nonisolated(unsafe) private var runLoopSource: CFRunLoopSource?

    init(onAction: @escaping @MainActor @Sendable (MediaKeyAction, Double) -> Void) {
        self.onAction = onAction
    }

    deinit {
        setTornDown(true)
        if let tap = eventTapPort {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
    }

    private func setTornDown(_ value: Bool) {
        stateLock.lock()
        tornDown = value
        stateLock.unlock()
    }

    private func isTornDown() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return tornDown
    }

    @MainActor
    func updateDisplays(_ newDisplays: [DisplayItem]) {
        stateLock.lock()
        displays = newDisplays
        stateLock.unlock()
    }

    @MainActor
    @discardableResult
    func configure(
        settings newSettings: DisplayControlSettings,
        displays newDisplays: [DisplayItem]
    ) -> MediaKeyTapStatus {
        stateLock.lock()
        settings = newSettings
        displays = newDisplays
        stateLock.unlock()

        guard newSettings.mediaKeysEnabled else {
            teardownTapOnMain()
            return .disabled
        }

        guard MacAccessibilityPermission.isTrusted() else {
            teardownTapOnMain()
            return .needsAccessibilityPermission
        }

        if eventTapPort == nil {
            installTapOnMain()
        } else if let eventTapPort {
            CGEvent.tapEnable(tap: eventTapPort, enable: true)
        }

        return eventTapPort != nil ? .active : .needsAccessibilityPermission
    }

    @MainActor
    func stop() {
        setTornDown(true)
        stateLock.lock()
        settings = DisplayControlSettings()
        displays = []
        stateLock.unlock()
        teardownTapOnMain()
    }

    @MainActor
    private func installTapOnMain() {
        guard eventTapPort == nil else { return }
        setTornDown(false)
        let mask = CGEventMask(1) << CGEventMask(Self.systemDefinedEventTypeRawValue)
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: deckBarMediaKeyTapCallback,
            userInfo: userInfo
        ) else {
            return
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            return
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        eventTapPort = tap
        runLoopSource = source
    }

    @MainActor
    private func teardownTapOnMain() {
        if let tap = eventTapPort {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTapPort = nil
        runLoopSource = nil
    }

    fileprivate func reenableTap(_ tap: CFMachPort) {
        guard !isTornDown() else { return }
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    fileprivate func tapPortForReenable() -> CFMachPort? {
        eventTapPort
    }

    fileprivate func handleSystemDefinedEvent(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        guard !isTornDown() else { return Unmanaged.passUnretained(event) }
        guard let nsEvent = NSEvent(cgEvent: event),
              let parsed = SystemDefinedMediaKeyEvent(
                subtype: nsEvent.subtype.rawValue,
                data1: nsEvent.data1
              ) else {
            return Unmanaged.passUnretained(event)
        }

        stateLock.lock()
        let currentSettings = settings
        let currentDisplays = displays
        stateLock.unlock()

        let pointerDisplayID = Self.displayIDUnderPointer(fallbackLocation: event.location)
        let disposition = DisplayMediaKeyRouter.route(
            event: parsed,
            settings: currentSettings,
            displays: currentDisplays,
            pointerDisplayID: pointerDisplayID
        )

        switch disposition {
        case .passThrough:
            return Unmanaged.passUnretained(event)
        case .consumeOnly:
            return nil
        case .handle(let action):
            let isFineStep = event.flags.contains([.maskAlternate, .maskShift])
            let stepSize = isFineStep ? Self.fineStepSize : Self.defaultStepSize
            let handler = onAction
            Task { @MainActor in
                handler(action, stepSize)
            }
            return nil
        }
    }

    private static func displayIDUnderPointer(fallbackLocation: CGPoint) -> DisplayID? {
        let location = CGEvent(source: nil)?.location ?? fallbackLocation
        var displayID: CGDirectDisplayID = 0
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(location, 1, &displayID, &count) == .success, count > 0 else {
            return nil
        }
        return DisplayID(displayID)
    }
}

private func deckBarMediaKeyTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let controller = Unmanaged<MacMediaKeyController>.fromOpaque(userInfo).takeUnretainedValue()

    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let tap = controller.tapPortForReenable() {
            controller.reenableTap(tap)
        }
        return Unmanaged.passUnretained(event)
    }

    guard type.rawValue == 14 else {
        return Unmanaged.passUnretained(event)
    }

    return controller.handleSystemDefinedEvent(event)
}
#endif
