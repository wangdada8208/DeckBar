#if os(macOS)
import AppKit
import SwiftUI

public struct DeckBarMacOSApp: App {
    @NSApplicationDelegateAdaptor(DeckBarAppDelegate.self) private var appDelegate

    public init() {}

    public var body: some Scene {
        Settings {
            EmptyView()
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("设置…") {
                    appDelegate.openSettingsInPopover()
                }
                .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}

@MainActor
final class DeckBarAppDelegate: NSObject, NSApplicationDelegate {
    private let model = DeckBarAppModel()
    private var menuBarController: MenuBarController?

    func openSettingsInPopover() {
        model.openSettingsInPopover()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        model.start()
        menuBarController = MenuBarController(model: model)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Defer termination until brightness/clamshell cleanup has actually
        // drained (bounded), instead of racing an unstructured Task against
        // process exit.
        Task { @MainActor [weak self] in
            guard let self else {
                NSApp.reply(toApplicationShouldTerminate: true)
                return
            }
            await model.prepareForTermination()
            // P2-5: await AirPods teardown completion before replying
            // `true`; a fire-and-forget stop() raced process exit and
            // could drop volume rollback / HAL format releases.
            await model.airPodsHighStereo.stopAndWait()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.airPodsHighStereo.stop()
    }
}
#endif
