#if os(macOS)
import AppKit
import Combine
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
    private let statusItem: NSStatusItem
    private let popover: NSPopover
    private var cancellables = Set<AnyCancellable>()
    private var isPopoverOpen = false

    init(model: DeckBarAppModel) {
        self.model = model
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        popover = NSPopover()
        super.init()

        popover.contentSize = NSSize(width: 396, height: 580)
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: DeckBarPopoverView(model: model))

        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "menubar.rectangle", accessibilityDescription: "DeckBar")
            button.imagePosition = .imageLeft
            button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            button.action = #selector(togglePopover(_:))
            button.target = self
        }

        model.onRequestClosePopover = { [weak self] in
            MainActor.assumeIsolated {
                self?.closePopover()
            }
        }

        model.objectWillChange
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.updateStatusItemTitle()
                    }
                }
            }
            .store(in: &cancellables)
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

    private func updateStatusItemTitle() {
        guard let button = statusItem.button else { return }
        button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        button.title = model.menuBarSummaryText
        guard !isPopoverOpen, !popover.isShown else { return }

        let targetLength = targetStatusItemLength()
        if abs(statusItem.length - targetLength) > 0.5 {
            statusItem.length = targetLength
        }
    }

    private func targetStatusItemLength() -> CGFloat {
        guard model.showsMenuBarSummary else { return 32 }
        let metrics = model.enabledMenuBarMetrics
        guard !metrics.isEmpty else { return 32 }

        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let reference = MenuBarSummaryFormatter.referenceText(enabledMetrics: metrics)
        let titleWidth = (reference as NSString).size(withAttributes: [.font: font]).width
        let measuredWidth = (36 + titleWidth).rounded(.up)
        let estimatedWidth = CGFloat(MenuBarSummaryFormatter.fixedPointWidth(enabledMetrics: metrics))
        return max(measuredWidth, estimatedWidth)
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
            isPopoverOpen = true
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

extension MenuBarController: NSPopoverDelegate {
    func popoverWillShow(_ notification: Notification) {
        isPopoverOpen = true
        model.setPopoverVisible(true)
    }

    func popoverDidClose(_ notification: Notification) {
        isPopoverOpen = false
        model.setPopoverVisible(false)
        updateStatusItemTitle()
    }
}
#endif
