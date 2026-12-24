#if os(macOS)
import AppKit
import DeckBarCore
import Dispatch
import SwiftUI

public struct DeckBarMacOSApp: App {
    @NSApplicationDelegateAdaptor(DeckBarAppDelegate.self) private var appDelegate

    public init() {}

    public var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

@MainActor
final class DeckBarAppDelegate: NSObject, NSApplicationDelegate {
    private let model = DeckBarAppModel()
    private var menuBarController: MenuBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        model.start()
        menuBarController = MenuBarController(model: model)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Fast path: update-triggered exit already finished bounded cleanup.
        // Returning .terminateNow synchronously avoids AppKit deferring or
        // swallowing a delayed reply in .accessory mode.
        if model.isTerminationPreparationComplete {
            return .terminateNow
        }
        model.dismissUIForTermination()
        let replyGate = OneShotGate()
        let timeoutItem = BoundedAsyncRunner.scheduleDeadline(after: .seconds(3)) {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if replyGate.claim() {
                        NSApp.reply(toApplicationShouldTerminate: true)
                    }
                }
            }
        }
        Task { @MainActor [weak self] in
            if let self {
                _ = await self.model.prepareForTermination(timeout: UpdateExitSequencer.defaultCleanupTimeout)
            }
            timeoutItem.cancel()
            if replyGate.claim() {
                NSApp.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.airPodsHighStereo.stop()
    }
}
#endif
