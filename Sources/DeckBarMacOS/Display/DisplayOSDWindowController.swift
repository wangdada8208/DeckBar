#if os(macOS)
import AppKit
import CoreGraphics
import DeckBarCore
import SwiftUI

private final class NonActivatingOSDWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class DisplayOSDWindowController {
    static let osdSize = NSSize(width: 220, height: 108)
    static let defaultDisplayDuration: Duration = .milliseconds(1400)

    private var windows: [CGDirectDisplayID: NSWindow] = [:]
    private var hostingViews: [CGDirectDisplayID: NSHostingView<DisplayOSDView>] = [:]
    private var hideTasks: [CGDirectDisplayID: Task<Void, Never>] = [:]
    private var showGeneration: [CGDirectDisplayID: UInt64] = [:]

    func show(payload: DisplayOSDPayload) {
        let rawID = payload.displayID.rawValue
        guard let targetScreen = screen(for: rawID) ?? NSScreen.main else { return }

        let frame = Self.frame(for: targetScreen.visibleFrame, screenFrame: targetScreen.frame)
        let window: NSWindow
        if let existing = windows[rawID] {
            window = existing
            if let hosting = hostingViews[rawID] {
                hosting.rootView = DisplayOSDView(payload: payload)
            } else {
                let hosting = NSHostingView(rootView: DisplayOSDView(payload: payload))
                hosting.frame = NSRect(origin: .zero, size: frame.size)
                window.contentView = hosting
                hostingViews[rawID] = hosting
            }
        } else {
            window = makeOSDWindow(for: frame)
            let hosting = NSHostingView(rootView: DisplayOSDView(payload: payload))
            hosting.frame = NSRect(origin: .zero, size: frame.size)
            window.contentView = hosting
            windows[rawID] = window
            hostingViews[rawID] = hosting
        }

        let generation = (showGeneration[rawID] ?? 0) &+ 1
        showGeneration[rawID] = generation
        hideTasks[rawID]?.cancel()

        window.setFrame(frame, display: true)
        window.alphaValue = 1
        window.orderFrontRegardless()

        hideTasks[rawID] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.defaultDisplayDuration)
            guard let self, !Task.isCancelled, self.showGeneration[rawID] == generation else { return }
            self.fadeOutAndHide(displayID: rawID, generation: generation)
        }
    }

    func hideAll() {
        for task in hideTasks.values {
            task.cancel()
        }
        hideTasks.removeAll()
        for window in windows.values {
            window.orderOut(nil)
        }
        windows.removeAll()
        hostingViews.removeAll()
        showGeneration.removeAll()
    }

    func makeOSDWindow(for frame: NSRect) -> NSWindow {
        let window = NonActivatingOSDWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.ignoresMouseEvents = true
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        return window
    }

    private func fadeOutAndHide(displayID: CGDirectDisplayID, generation: UInt64) {
        guard let window = windows[displayID], showGeneration[displayID] == generation else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            window.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.showGeneration[displayID] == generation else { return }
                self.windows[displayID]?.orderOut(nil)
                self.hideTasks[displayID] = nil
            }
        }
    }

    static func frame(for visibleFrame: NSRect, screenFrame: NSRect) -> NSRect {
        let width = osdSize.width
        let height = osdSize.height
        let x = visibleFrame.midX - (width / 2)
        let preferredY = visibleFrame.minY + max(84, visibleFrame.height * 0.12)
        let maxY = max(screenFrame.minY, screenFrame.maxY - height - 24)
        let y = min(maxY, max(screenFrame.minY + 24, preferredY))
        return NSRect(x: x.rounded(), y: y.rounded(), width: width, height: height)
    }

    private func screen(for displayID: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { self.displayID(for: $0) == displayID }
    }

    private func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        return (screen.deviceDescription[key] as? NSNumber)?.uint32Value
    }
}

struct DisplayOSDView: View {
    let payload: DisplayOSDPayload

    private var iconName: String {
        switch payload.kind {
        case .brightness:
            return DeckBarSymbols.brightness
        case .volume:
            return (payload.isMuted || payload.level == .zero) ? DeckBarSymbols.speakerMuted : DeckBarSymbols.speaker
        }
    }

    private var accentColor: Color {
        switch payload.kind {
        case .brightness:
            return Color(red: 1.0, green: 0.79, blue: 0.35)
        case .volume:
            return payload.isMuted ? DeckBarTheme.red : Color(red: 0.48, green: 0.69, blue: 1.0)
        }
    }

    private var valueLabel: String {
        if payload.kind == .volume && payload.isMuted {
            return "静音"
        }
        return "\(payload.level.percent)%"
    }

    private var displayedLevel: Double {
        (payload.kind == .volume && payload.isMuted) ? 0 : payload.level.value
    }

    var body: some View {
        VStack(spacing: 11) {
            HStack(spacing: 10) {
                Image(systemName: iconName)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(accentColor)
                    .frame(width: 34, height: 34)
                    .background(accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(payload.displayName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(valueLabel)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(payload.isMuted ? DeckBarTheme.red : .secondary)
                }

                Spacer(minLength: 0)
            }

            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(0.16))
                    Capsule(style: .continuous)
                        .fill(accentColor)
                        .frame(width: max(0, proxy.size.width * displayedLevel))
                }
            }
            .frame(height: 8)
            .opacity(payload.isMuted ? 0.35 : 1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(width: DisplayOSDWindowController.osdSize.width, height: DisplayOSDWindowController.osdSize.height)
        .background {
            ZStack {
                VisualEffectBackground()
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.black.opacity(0.14))
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.24), lineWidth: 1)
        }
    }
}
#endif
