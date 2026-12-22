#if os(macOS)
import AppKit
import CoreGraphics
import DeckBarCore
import QuartzCore

@MainActor
protocol OverlayWindowControlling: AnyObject {
    var alphaValue: CGFloat { get set }
    func setOverlayFrame(_ frame: CGRect)
    func orderFrontRegardless()
    func orderOutOverlay()
    func setAnimatedAlpha(_ alpha: CGFloat)
}

extension NSWindow: OverlayWindowControlling {
    func setOverlayFrame(_ frame: CGRect) {
        setFrame(frame, display: true)
    }

    func orderOutOverlay() {
        orderOut(nil)
    }

    func setAnimatedAlpha(_ alpha: CGFloat) {
        animator().alphaValue = alpha
    }
}

@MainActor
final class SoftwareDimmingOverlayController {
    typealias AnimationRunner = @MainActor (
        _ duration: TimeInterval,
        _ timingFunctionName: CAMediaTimingFunctionName,
        _ changes: @MainActor () -> Void,
        _ completion: @escaping @MainActor @Sendable () -> Void
    ) -> Void

    static let fadeInDuration: TimeInterval = 0.25
    static let fadeOutDuration: TimeInterval = 0.15

    private let shouldReduceMotion: @MainActor () -> Bool
    private let screenFrameProvider: @MainActor (CGDirectDisplayID) -> CGRect?
    private let onlineDisplayIDsProvider: @MainActor () -> [CGDirectDisplayID]
    private let isBuiltInDisplay: @MainActor (CGDirectDisplayID) -> Bool
    private let makeWindow: @MainActor (CGRect) -> any OverlayWindowControlling
    private let runAnimation: AnimationRunner

    private var dimmingWindows: [CGDirectDisplayID: any OverlayWindowControlling] = [:]
    /// Desired overlay alpha per display, kept even when no screen/window is
    /// currently available so `reconcileDimmingWindows` can replay it after
    /// a resolution or arrangement change.
    private var desiredDimmingAlpha: [CGDirectDisplayID: NormalizedLevel] = [:]
    private var dimmingTransitionTokens: [CGDirectDisplayID: UInt64] = [:]
    private var builtInBlackoutWindow: (any OverlayWindowControlling)?
    private var isBuiltInBlackoutActive = false
    private var builtInBlackoutTransitionToken: UInt64 = 0

    init(
        shouldReduceMotion: (@MainActor () -> Bool)? = nil,
        screenFrameProvider: (@MainActor (CGDirectDisplayID) -> CGRect?)? = nil,
        onlineDisplayIDsProvider: (@MainActor () -> [CGDirectDisplayID])? = nil,
        isBuiltInDisplay: (@MainActor (CGDirectDisplayID) -> Bool)? = nil,
        makeWindow: (@MainActor (CGRect) -> any OverlayWindowControlling)? = nil,
        runAnimation: AnimationRunner? = nil
    ) {
        self.shouldReduceMotion = shouldReduceMotion ?? { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
        self.screenFrameProvider = screenFrameProvider ?? Self.defaultScreenFrame(for:)
        self.onlineDisplayIDsProvider = onlineDisplayIDsProvider ?? { onlineDisplayIDs() }
        self.isBuiltInDisplay = isBuiltInDisplay ?? { CGDisplayIsBuiltin($0) != 0 }
        self.makeWindow = makeWindow ?? { Self.makeOverlayWindow(frame: $0) }
        self.runAnimation = runAnimation ?? Self.defaultRunAnimation
    }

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
        let token = nextDimmingToken(for: displayID)
        guard let window = dimmingWindows[displayID] else { return }
        fadeWindow(window, to: 0, duration: Self.fadeOutDuration) { [weak self] in
            guard let self, self.dimmingTransitionTokens[displayID] == token else { return }
            self.dimmingWindows[displayID]?.orderOutOverlay()
            self.dimmingWindows.removeValue(forKey: displayID)
        }
    }

    /// Drops windows/desired state for displays that are no longer active and
    /// re-frames + updates every retained overlay against the current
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
        if isBuiltInBlackoutActive,
           let builtInBlackoutWindow,
           let builtInID = onlineDisplayIDsProvider().first(where: { isBuiltInDisplay($0) }),
           let frame = screenFrameProvider(builtInID) {
            builtInBlackoutWindow.setOverlayFrame(frame)
            builtInBlackoutWindow.orderFrontRegardless()
        }
    }

    @discardableResult
    private func applyDimming(displayID: CGDirectDisplayID, alpha: NormalizedLevel) -> Bool {
        guard let frame = screenFrameProvider(displayID) else {
            // Keep the desired alpha; reconcile replays it once a screen for
            // this display exists again.
            clearDimming(displayID: displayID)
            return false
        }
        let window: any OverlayWindowControlling
        if let existing = dimmingWindows[displayID] {
            window = existing
        } else {
            window = makeWindow(frame)
            dimmingWindows[displayID] = window
        }
        window.setOverlayFrame(frame)
        window.orderFrontRegardless()
        _ = nextDimmingToken(for: displayID)
        fadeWindow(window, to: CGFloat(alpha.value), duration: Self.fadeInDuration)
        return true
    }

    @discardableResult
    func setBuiltInBlackout(enabled: Bool, whileRequested isStillRequested: @Sendable () -> Bool = { true }) -> Bool {
        guard enabled else {
            hideBuiltInBlackout()
            return true
        }
        let ids = onlineDisplayIDsProvider()
        guard let builtIn = ids.first(where: { isBuiltInDisplay($0) }),
              ids.contains(where: { !isBuiltInDisplay($0) }),
              let frame = screenFrameProvider(builtIn),
              isStillRequested() else { return false }
        let window: any OverlayWindowControlling
        if let existing = builtInBlackoutWindow {
            window = existing
        } else {
            window = makeWindow(frame)
            builtInBlackoutWindow = window
        }
        isBuiltInBlackoutActive = true
        window.setOverlayFrame(frame)
        window.orderFrontRegardless()
        _ = nextBuiltInBlackoutToken()
        fadeWindow(window, to: 1, duration: Self.fadeInDuration)
        return true
    }

    func removeAll() {
        desiredDimmingAlpha.removeAll()
        isBuiltInBlackoutActive = false
        let allDimmingIDs = Set(dimmingWindows.keys).union(dimmingTransitionTokens.keys)
        for displayID in allDimmingIDs {
            clearDimming(displayID: displayID)
        }
        hideBuiltInBlackout()
    }

    private func hideBuiltInBlackout() {
        isBuiltInBlackoutActive = false
        let token = nextBuiltInBlackoutToken()
        guard let window = builtInBlackoutWindow else { return }
        fadeWindow(window, to: 0, duration: Self.fadeOutDuration) { [weak self] in
            guard let self, self.builtInBlackoutTransitionToken == token else { return }
            self.builtInBlackoutWindow?.orderOutOverlay()
            self.builtInBlackoutWindow = nil
        }
    }

    private func nextDimmingToken(for displayID: CGDirectDisplayID) -> UInt64 {
        let next = (dimmingTransitionTokens[displayID] ?? 0) &+ 1
        dimmingTransitionTokens[displayID] = next
        return next
    }

    private func nextBuiltInBlackoutToken() -> UInt64 {
        builtInBlackoutTransitionToken &+= 1
        return builtInBlackoutTransitionToken
    }

    private func fadeWindow(
        _ window: any OverlayWindowControlling,
        to targetAlpha: CGFloat,
        duration: TimeInterval,
        completion: (@MainActor @Sendable () -> Void)? = nil
    ) {
        if shouldReduceMotion() {
            window.alphaValue = targetAlpha
            completion?()
            return
        }
        runAnimation(
            duration,
            .easeOut,
            {
                window.setAnimatedAlpha(targetAlpha)
            },
            {
                completion?()
            }
        )
    }

    static func makeOverlayWindow(frame: CGRect) -> NSWindow {
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.level = .screenSaver
        window.isOpaque = false
        window.backgroundColor = .clear
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.cgColor
        window.contentView = view
        return window
    }

    private static let defaultRunAnimation: AnimationRunner = { duration, timingFunctionName, changes, completion in
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: timingFunctionName)
            MainActor.assumeIsolated {
                changes()
            }
        }, completionHandler: {
            MainActor.assumeIsolated {
                completion()
            }
        })
    }

    private static func defaultScreenFrame(for displayID: CGDirectDisplayID) -> CGRect? {
        NSScreen.screens.first { Self.displayID(for: $0) == displayID }?.frame
    }

    private static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        return (screen.deviceDescription[key] as? NSNumber)?.uint32Value
    }
}
#endif
