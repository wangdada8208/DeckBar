#if os(macOS)
import AppKit
import CoreGraphics
import DeckBarCore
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
    private var pinnedModules: (metrics: Set<MenuBarMetric>, showsIcon: Bool)?

    init(model: DeckBarAppModel) {
        self.model = model
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        popover = NSPopover()
        super.init()

        popover.contentSize = NSSize(width: DeckBarTheme.windowWidth, height: DeckBarTheme.defaultWindowHeight)
        popover.behavior = .transient
        popover.delegate = self
        popover.animates = DeckBarMotion.shouldAnimateAppKit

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

        if let button = statusItem.button {
            configureStatusButton(button)
        }

        model.onRequestClosePopover = { [weak self] in
            MainActor.assumeIsolated {
                self?.closePopover()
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
        model.showsMenuBarSummary ? model.enabledMenuBarMetrics : []
    }

    private func updatePopoverHeight(_ preferredHeight: CGFloat) {
        let targetSize = NSSize(width: DeckBarTheme.windowWidth, height: preferredHeight)
        guard abs(popover.contentSize.height - targetSize.height) > 0.5 else { return }

        if popover.isShown {
            DeckBarMotion.runAppKitAnimation(duration: DeckBarMotion.popoverResizeDuration) {
                popover.contentSize = targetSize
            }
        } else {
            popover.contentSize = targetSize
        }
    }

    private func refreshPopoverAnimationPreference() {
        popover.animates = DeckBarMotion.shouldAnimateAppKit
    }

    private func closePopover() {
        guard popover.isShown else { return }
        refreshPopoverAnimationPreference()
        popover.performClose(nil)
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
            pinModulesBeforeShow()
            refreshPopoverAnimationPreference()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            refreshPopoverAnimationPreference()
            popover.performClose(sender)
        } else {
            pinModulesBeforeShow()
            refreshPopoverAnimationPreference()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

extension MenuBarController: NSPopoverDelegate {
    func popoverWillShow(_ notification: Notification) {
        pinnedModules = (configuredMetrics, model.menuBarShowsIcon)
        model.setPopoverVisible(true)
    }

    func popoverDidClose(_ notification: Notification) {
        pinnedModules = nil
        model.setPopoverVisible(false)
        updateStatusItem()
    }
}
#endif
