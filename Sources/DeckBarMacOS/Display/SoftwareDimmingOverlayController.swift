#if os(macOS)
import AppKit
import CoreGraphics
import DeckBarCore

@MainActor
final class SoftwareDimmingOverlayController {
    private var dimmingWindows: [CGDirectDisplayID: NSWindow] = [:]
    private var builtInBlackoutWindow: NSWindow?

    func setDimming(level: NormalizedLevel, displayID: CGDirectDisplayID) {
        setDimming(alpha: NormalizedLevel(1 - level.value), displayID: displayID)
    }

    func setDimming(alpha: NormalizedLevel, displayID: CGDirectDisplayID) {
        if alpha.value <= 0.001 {
            clearDimming(displayID: displayID)
            return
        }
        guard let screen = screen(for: displayID) else {
            clearDimming(displayID: displayID)
            return
        }
        let window = dimmingWindows[displayID] ?? makeOverlayWindow(for: screen)
        window.setFrame(screen.frame, display: true)
        window.contentView?.layer?.backgroundColor = NSColor.black.withAlphaComponent(alpha.value).cgColor
        window.orderFrontRegardless()
        dimmingWindows[displayID] = window
    }

    func clearDimming(displayID: CGDirectDisplayID) {
        dimmingWindows[displayID]?.orderOut(nil)
        dimmingWindows.removeValue(forKey: displayID)
    }

    func reconcileDimmingWindows(activeDisplayIDs: Set<CGDirectDisplayID>) {
        for displayID in Array(dimmingWindows.keys) where !activeDisplayIDs.contains(displayID) {
            clearDimming(displayID: displayID)
        }
    }

    @discardableResult
    func setBuiltInBlackout(enabled: Bool) -> Bool {
        guard enabled else {
            builtInBlackoutWindow?.orderOut(nil)
            builtInBlackoutWindow = nil
            return true
        }
        let screens = NSScreen.screens
        guard let screen = screens.first(where: { displayID(for: $0).map { CGDisplayIsBuiltin($0) != 0 } == true }),
              screens.contains(where: { displayID(for: $0).map { CGDisplayIsBuiltin($0) == 0 && CGDisplayIsOnline($0) != 0 } == true })
        else { return false }
        let window = builtInBlackoutWindow ?? makeOverlayWindow(for: screen)
        window.setFrame(screen.frame, display: true)
        window.contentView?.layer?.backgroundColor = NSColor.black.withAlphaComponent(1).cgColor
        window.orderFrontRegardless()
        builtInBlackoutWindow = window
        return true
    }

    func removeAll() {
        for window in dimmingWindows.values { window.orderOut(nil) }
        dimmingWindows.removeAll()
        builtInBlackoutWindow?.orderOut(nil)
        builtInBlackoutWindow = nil
    }

    private func makeOverlayWindow(for screen: NSScreen) -> NSWindow {
        let window = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.level = .screenSaver
        window.isOpaque = false
        window.backgroundColor = .clear
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let view = NSView(frame: screen.frame)
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        window.contentView = view
        return window
    }

    private func screen(for displayID: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { self.displayID(for: $0) == displayID }
    }

    private func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        return (screen.deviceDescription[key] as? NSNumber)?.uint32Value
    }
}
#endif
