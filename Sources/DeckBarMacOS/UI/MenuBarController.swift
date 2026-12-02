#if os(macOS)
import AppKit
import Combine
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
    private let statusItem: NSStatusItem
    private let popover: NSPopover
    private var cancellables = Set<AnyCancellable>()
    private var isPopoverOpen = false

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
        hostingController.sizingOptions = [.preferredContentSize]
        popover.contentViewController = hostingController

        if let button = statusItem.button {
            configureStatusButton(button)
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

    private func configureStatusButton(_ button: NSStatusBarButton) {
        let baseImage = NSImage(systemSymbolName: DeckBarSymbols.appMenuBar, accessibilityDescription: "DeckBar")
        let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        button.image = baseImage?.withSymbolConfiguration(configuration) ?? baseImage
        button.image?.isTemplate = true
        button.imagePosition = .imageLeft
        button.font = MenuBarWidthMeasurement.font
        button.action = #selector(togglePopover(_:))
        button.target = self
        button.cell?.usesSingleLineMode = true
        button.cell?.lineBreakMode = .byClipping
        button.cell?.wraps = false
    }

    private func updateStatusItemTitle() {
        guard let button = statusItem.button else { return }
        button.font = MenuBarWidthMeasurement.font
        button.cell?.usesSingleLineMode = true
        button.cell?.lineBreakMode = .byClipping
        button.cell?.wraps = false
        button.attributedTitle = NSAttributedString(
            string: model.menuBarSummaryText,
            attributes: MenuBarWidthMeasurement.titleAttributes()
        )
        guard !isPopoverOpen, !popover.isShown else { return }

        let targetLength = targetStatusItemLength()
        if abs(statusItem.length - targetLength) > 0.5 {
            statusItem.length = targetLength
        }
    }

    private func targetStatusItemLength() -> CGFloat {
        guard model.showsMenuBarSummary else { return 34 }
        let metrics = model.enabledMenuBarMetrics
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
        let boundedHeight = min(
            CGFloat(DeckBarPopoverHeightPlanner.maximumHeight),
            max(CGFloat(DeckBarPopoverHeightPlanner.minimumHeight), preferredHeight)
        )
        let targetSize = NSSize(width: DeckBarTheme.windowWidth, height: boundedHeight)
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
