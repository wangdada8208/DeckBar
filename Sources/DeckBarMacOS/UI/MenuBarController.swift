#if os(macOS)
import AppKit
import CoreGraphics
import DeckBarCore
import QuartzCore
import SwiftUI

private func deckBarDisplayReconfigurationCallback(
    _ display: CGDirectDisplayID,
    _ flags: CGDisplayChangeSummaryFlags,
    _ userInfo: UnsafeMutableRawPointer?
) {
    guard let userInfo else { return }
    let controller = Unmanaged<MenuBarController>.fromOpaque(userInfo).takeUnretainedValue()
    Task { @MainActor in
        controller.handleDisplayConfigurationChanged()
    }
}

@MainActor
final class MenuBarController: NSObject {
    private let model: DeckBarAppModel
    let statusItem: NSStatusItem
    private let popover: NSPopover
    private let statusView = MenuBarStatusView(frame: .zero)
    private let popoverUnloadDelay: Duration
    private var popoverUnloadTask: Task<Void, Never>?
    private var pinnedModules: (metrics: Set<MenuBarMetric>, showsIcon: Bool)?
    private var localClickMonitor: Any?
    private var globalClickMonitor: Any?

    var isPopoverContentLoaded: Bool {
        popover.contentViewController != nil
    }

    var hasPendingPopoverUnload: Bool {
        popoverUnloadTask != nil
    }

    var popoverContentControllerIdentifier: ObjectIdentifier? {
        popover.contentViewController.map(ObjectIdentifier.init)
    }

    init(model: DeckBarAppModel, popoverUnloadDelay: Duration = .seconds(4)) {
        self.model = model
        self.popoverUnloadDelay = popoverUnloadDelay
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        popover = NSPopover()
        super.init()

        popover.contentSize = NSSize(width: DeckBarTheme.windowWidth, height: model.preferredPopoverHeight)
        // `.transient` does not reliably close on clicks on non-activating
        // surfaces such as the desktop, an empty menu bar, another menu-bar
        // panel or another screen. The monitors below own that dismissal.
        popover.behavior = .applicationDefined
        popover.delegate = self
        popover.animates = false

        if let button = statusItem.button {
            configureStatusButton(button)
        }

        model.onRequestClosePopover = { [weak self] in
            MainActor.assumeIsolated {
                self?.closePopover()
            }
        }
        model.onForceClosePopoverForTermination = { [weak self] in
            MainActor.assumeIsolated {
                self?.forceClosePopover()
            }
        }
        model.onRequestOpenPopover = { [weak self] in
            MainActor.assumeIsolated {
                self?.openPopover()
            }
        }

        model.onMenuBarChange = { [weak self] in self?.updateStatusItem() }
        updateStatusItem()

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        CGDisplayRegisterReconfigurationCallback(deckBarDisplayReconfigurationCallback, userInfo)
    }

    deinit {
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        CGDisplayRemoveReconfigurationCallback(deckBarDisplayReconfigurationCallback, userInfo)
    }

    func handleDisplayConfigurationChanged() {
        model.refreshDisplays()
    }

    private func configureStatusButton(_ button: NSStatusBarButton) {
        button.action = #selector(togglePopover(_:))
        button.target = self
        statusView.frame = button.bounds
        statusView.autoresizingMask = [.width, .height]
        button.addSubview(statusView)
    }

    private func updateStatusItem() {
        let modules = pinnedModules ?? (configuredMetrics, model.menuBarShowsIcon)
        let snapshot = model.menuBarVisualSnapshot(for: modules.metrics, showsIcon: modules.showsIcon)
        guard statusView.apply(snapshot) else { return }
        if statusItem.length != statusView.preferredWidth {
            statusItem.length = statusView.preferredWidth
        }
        statusItem.button?.setAccessibilityLabel(statusView.accessibilityLabel())
    }

    private var configuredMetrics: Set<MenuBarMetric> {
        model.showsMenuBarSummary ? model.effectiveEnabledMenuBarMetrics : []
    }

    private func updatePopoverHeight(_ preferredHeight: CGFloat) {
        let targetSize = NSSize(width: DeckBarTheme.windowWidth, height: preferredHeight)
        guard abs(popover.contentSize.height - targetSize.height) > 0.5 else { return }

        if popover.isShown && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.28
                context.allowsImplicitAnimation = true
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                popover.contentSize = targetSize
            }
        } else {
            popover.contentSize = targetSize
        }
    }

    private func cancelPendingPopoverUnload() {
        popoverUnloadTask?.cancel()
        popoverUnloadTask = nil
    }

    private func ensurePopoverContentLoaded() {
        cancelPendingPopoverUnload()
        guard popover.contentViewController == nil else { return }
        popover.contentSize = NSSize(width: DeckBarTheme.windowWidth, height: model.preferredPopoverHeight)
        let rootView = DeckBarPopoverView(model: model) { [weak self] preferredHeight in
            Task { @MainActor in
                self?.updatePopoverHeight(preferredHeight)
            }
        }
        let hostingController = NSHostingController(rootView: rootView)
        hostingController.sizingOptions = []
        popover.contentViewController = hostingController
        hostingController.view.frame.size = popover.contentSize
        hostingController.view.layoutSubtreeIfNeeded()
    }

    private func schedulePopoverUnload() {
        cancelPendingPopoverUnload()
        guard popover.contentViewController != nil else { return }
        let delay = popoverUnloadDelay
        popoverUnloadTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, !self.popover.isShown, !self.model.isPopoverOpen else {
                return
            }
            self.unloadPopoverContent()
        }
    }

    private func unloadPopoverContent() {
        cancelPendingPopoverUnload()
        guard !popover.isShown, !model.isPopoverOpen else { return }
        popover.contentViewController = nil
        model.didUnloadPopoverContent()
    }

    private func closePopover() {
        guard popover.isShown else { return }
        popover.performClose(nil)
    }

    func forceClosePopover() {
        cancelPendingPopoverUnload()
        if popover.isShown {
            popover.animates = false
            popover.close()
        }
        popover.contentViewController = nil
    }

    func pinModulesBeforeShow() {
        // Pinning must happen before `show`: a metric publish landing in the
        // same click dispatch would otherwise resize the status item for one
        // frame before `popoverWillShow` gets a chance to pin.
        pinnedModules = (configuredMetrics, model.menuBarShowsIcon)
    }

    private func openPopover() {
        guard let button = statusItem.button else { return }
        if !popover.isShown {
            ensurePopoverContentLoaded()
            pinModulesBeforeShow()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
        NSApp.activate()
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            closePopover()
        } else {
            ensurePopoverContentLoaded()
            pinModulesBeforeShow()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate()
        }
    }

    private var currentPopoverWindow: NSWindow? {
        popover.contentViewController?.view.window
    }

    private func installOutsideClickMonitors() {
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if localClickMonitor == nil {
            localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
                guard let self else { return event }
                let windowNumber = event.window?.windowNumber ?? 0
                let location = event.locationInWindow
                MainActor.assumeIsolated {
                    self.handleClickMonitorEvent(
                        windowNumber: windowNumber,
                        locationInWindow: location,
                        isGlobal: false
                    )
                }
                return event
            }
        }
        if globalClickMonitor == nil {
            globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
                guard let self else { return }
                let location = event.locationInWindow
                MainActor.assumeIsolated {
                    self.handleClickMonitorEvent(
                        windowNumber: 0,
                        locationInWindow: location,
                        isGlobal: true
                    )
                }
            }
        }
    }

    private func removeOutsideClickMonitors() {
        if let monitor = localClickMonitor {
            localClickMonitor = nil
            NSEvent.removeMonitor(monitor)
        }
        if let monitor = globalClickMonitor {
            globalClickMonitor = nil
            NSEvent.removeMonitor(monitor)
        }
    }

    private func handleClickMonitorEvent(windowNumber: Int, locationInWindow: CGPoint, isGlobal: Bool) {
        guard popover.isShown else { return }
        let target: PopoverClickTarget
        if isGlobal {
            target = popoverClickTarget(window: .none, location: locationInWindow)
        } else if let window = windowNumber > 0 ? NSApp.window(withWindowNumber: windowNumber) : nil {
            let location = window.convertPoint(toScreen: locationInWindow)
            let kind: PopoverEventWindowKind
            let popoverWindow = currentPopoverWindow
            if let popoverWindow, isPopoverAuxiliaryWindow(window, popoverWindow: popoverWindow) {
                kind = .insidePopover
            } else if let statusWindow = statusItem.button?.window, window === statusWindow {
                kind = .statusItem
            } else {
                kind = .other
            }
            target = popoverClickTarget(window: kind, location: location)
        } else {
            let location = windowNumber > 0 ? NSEvent.mouseLocation : locationInWindow
            target = popoverClickTarget(window: .none, location: location)
        }

        // The status item's button action owns its toggle; leaving it alone on
        // both monitors avoids closing before the action and reopening.
        guard target.dismissesPopover else { return }
        closePopover()
    }

    private func popoverClickTarget(window: PopoverEventWindowKind, location: CGPoint) -> PopoverClickTarget {
        let popoverWindow = currentPopoverWindow
        var interactiveFrames: [CGRect] = []
        for candidate in NSApp.windows
        where candidate.isVisible && isPopoverAuxiliaryWindow(candidate, popoverWindow: popoverWindow) {
            interactiveFrames.append(candidate.frame)
        }
        let geometry = PopoverClickGeometry(
            popoverFrame: popoverWindow?.frame ?? .zero,
            statusItemFrame: statusItem.button?.window?.frame,
            interactiveFrames: interactiveFrames
        )
        return PopoverClickTargetResolver.target(window: window, location: location, geometry: geometry)
    }

    private func isPopoverAuxiliaryWindow(_ window: NSWindow, popoverWindow: NSWindow?) -> Bool {
        if let popoverWindow {
            if window === popoverWindow { return true }
            if let parent = window.parent, parent === popoverWindow { return true }
            if popoverWindow.childWindows?.contains(where: { $0 === window }) == true { return true }
        }
        return window.level == .popUpMenu
    }
}

extension MenuBarController: NSPopoverDelegate {
    func popoverWillShow(_ notification: Notification) {
        ensurePopoverContentLoaded()
        pinnedModules = (configuredMetrics, model.menuBarShowsIcon)
        installOutsideClickMonitors()
        model.setPopoverVisible(true)
    }

    func popoverDidClose(_ notification: Notification) {
        removeOutsideClickMonitors()
        pinnedModules = nil
        model.setPopoverVisible(false)
        updateStatusItem()
        schedulePopoverUnload()
    }
}
#endif
