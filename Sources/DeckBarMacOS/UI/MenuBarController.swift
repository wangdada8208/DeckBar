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
    private let lastRenderedMenuBarTitle = MenuBarTitle()
    private var lastMeasuredMetrics: Set<MenuBarMetric>?
    private var lastLength: CGFloat?
    private var pinnedMetrics: Set<MenuBarMetric>?

    init(model: DeckBarAppModel) {
        self.model = model
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        popover = NSPopover()
        super.init()

        popover.contentSize = NSSize(width: DeckBarTheme.windowWidth, height: DeckBarTheme.defaultWindowHeight)
        popover.behavior = .transient
        popover.delegate = self
        popover.animates = true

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

        model.onMenuBarChange = { [weak self] in self?.updateStatusItemTitle() }
        updateStatusItemTitle()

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
        let baseImage = NSImage(systemSymbolName: DeckBarSymbols.appMenuBar, accessibilityDescription: "DeckBar")
        let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        button.image = baseImage?.withSymbolConfiguration(configuration) ?? baseImage
        button.image?.isTemplate = true
        button.imagePosition = .imageLeft
        button.font = MenuBarWidthMeasurement.font
        button.action = #selector(togglePopover(_:))
        button.target = self
        button.cell?.wraps = false
        button.cell?.lineBreakMode = .byClipping
        button.cell?.usesSingleLineMode = true
    }

    private func updateStatusItemTitle() {
        guard let button = statusItem.button else { return }
        let metrics = pinnedMetrics ?? configuredMetrics
        let title = model.menuBarSummaryText(for: metrics)
        if lastRenderedMenuBarTitle.apply(title) {
            button.attributedTitle = NSAttributedString(string: title, attributes: MenuBarWidthMeasurement.titleAttributes())
        }
        guard pinnedMetrics == nil, lastMeasuredMetrics != metrics else { return }

        lastMeasuredMetrics = metrics
        let targetLength = targetStatusItemLength(for: metrics)
        if lastLength != targetLength {
            statusItem.length = targetLength
            lastLength = targetLength
        }
    }

    private var configuredMetrics: Set<MenuBarMetric> {
        model.showsMenuBarSummary ? model.enabledMenuBarMetrics : []
    }

    private func targetStatusItemLength(for metrics: Set<MenuBarMetric>) -> CGFloat {
        guard !metrics.isEmpty else { return 34 }

        let reference = MenuBarSummaryFormatter.referenceText(enabledMetrics: metrics)
        let imageWidth = statusItem.button?.image?.size.width ?? MenuBarWidthMeasurement.fallbackImageWidth
        return MenuBarWidthMeasurement.statusItemLength(
            referenceText: reference,
            font: MenuBarWidthMeasurement.font,
            imageWidth: imageWidth
        )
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

    private func closePopover() {
        guard popover.isShown else { return }
        popover.performClose(nil)
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

extension MenuBarController: NSPopoverDelegate {
    func popoverWillShow(_ notification: Notification) {
        pinnedMetrics = configuredMetrics
        model.setPopoverVisible(true)
    }

    func popoverDidClose(_ notification: Notification) {
        pinnedMetrics = nil
        model.setPopoverVisible(false)
        updateStatusItemTitle()
    }
}
#endif
