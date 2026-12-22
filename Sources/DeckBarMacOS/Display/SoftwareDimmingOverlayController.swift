#if os(macOS)
import AppKit
import CoreGraphics
import DeckBarCore

@MainActor
final class SoftwareDimmingOverlayController {
    private var dimmingWindows: [CGDirectDisplayID: NSWindow] = [:]
    /// Desired overlay alpha per display, kept even when no screen/window is
    /// currently available so `reconcileDimmingWindows` can replay it after
    /// a resolution or arrangement change.
    private var desiredDimmingAlpha: [CGDirectDisplayID: NormalizedLevel] = [:]
    private var builtInBlackoutWindow: NSWindow?

    @discardableResult
    func setDimming(alpha: NormalizedLevel, displayID: CGDirectDisplayID) -> Bool {
        if alpha.value <= 0.001 {
            desiredDimmingAlpha.removeValue(forKey: displayID)
            clearDimming(displayID: displayID)
            return true
        }
        desiredDimmingAlpha[displayID] = alpha
        return applyDimming(displayID: displayID, alpha: alpha)
    }

    func clearDimming(displayID: CGDirectDisplayID) {
        dimmingWindows[displayID]?.orderOut(nil)
        dimmingWindows.removeValue(forKey: displayID)
    }

    /// Drops windows/desired state for displays that are no longer active and
    /// re-frames + recolors every retained overlay against the current
    /// screen geometry, so resolution changes cannot leave stale frames.
    func reconcileDimmingWindows(activeDisplayIDs: Set<CGDirectDisplayID>) {
        for displayID in Array(desiredDimmingAlpha.keys) where !activeDisplayIDs.contains(displayID) {
            desiredDimmingAlpha.removeValue(forKey: displayID)
            clearDimming(displayID: displayID)
        }
        for displayID in Array(dimmingWindows.keys) where !activeDisplayIDs.contains(displayID) {
            clearDimming(displayID: displayID)
        }
        for (displayID, alpha) in desiredDimmingAlpha {
            _ = applyDimming(displayID: displayID, alpha: alpha)
        }
        if let builtInBlackoutWindow,
            let builtInID = onlineDisplayIDs().first(where: { CGDisplayIsBuiltin($0) != 0 }),
            let screen = screen(for: builtInID)
        {
            builtInBlackoutWindow.setFrame(screen.frame, display: true)
            builtInBlackoutWindow.orderFrontRegardless()
        }
    }

    @discardableResult
    private func applyDimming(displayID: CGDirectDisplayID, alpha: NormalizedLevel) -> Bool {
        guard let screen = screen(for: displayID) else {
            // Keep the desired alpha; reconcile replays it once a screen for
            // this display exists again.
            clearDimming(displayID: displayID)
            return false
        }
        let window = dimmingWindows[displayID] ?? makeOverlayWindow(for: screen)
        window.setFrame(screen.frame, display: true)
        window.contentView?.layer?.backgroundColor = NSColor.black.withAlphaComponent(alpha.value).cgColor
        window.orderFrontRegardless()
        dimmingWindows[displayID] = window
        return true
    }

    @discardableResult
    func setBuiltInBlackout(enabled: Bool, whileRequested isStillRequested: @Sendable () -> Bool = { true }) -> Bool {
        guard enabled else {
            builtInBlackoutWindow?.orderOut(nil)
            builtInBlackoutWindow = nil
            return true
        }
        let ids = onlineDisplayIDs()
        guard let builtIn = ids.first(where: { CGDisplayIsBuiltin($0) != 0 }),
            ids.contains(where: { CGDisplayIsBuiltin($0) == 0 }),
            let screen = screen(for: builtIn), isStillRequested()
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
        desiredDimmingAlpha.removeAll()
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
