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

    func applicationWillTerminate(_ notification: Notification) {
        model.airPodsHighStereo.stop()
        Task {
            await model.prepareForTermination()
        }
    }
}
#endif
