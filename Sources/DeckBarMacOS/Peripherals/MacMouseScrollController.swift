#if os(macOS)
import AppKit
import ApplicationServices
import CoreGraphics
import DeckBarCore
import Foundation

enum MacAccessibilityPermission {
    static func isTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    static func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}

enum MouseScrollTapStatus: Equatable, Sendable {
    case disabled
    case active
    case needsAccessibilityPermission
}

final class MacMouseScrollController: @unchecked Sendable {
    private let stateLock = NSLock()
    private var settings = MouseScrollSettings()
    private var engine = SmoothScrollEngine()
    private var fractionalX: Double = 0
    private var fractionalY: Double = 0
    private var lastTickUptime: TimeInterval = 0
    private var smoothTimer: DispatchSourceTimer?
    private var smoothGeneration = 0
    private let timerQueue = DispatchQueue(label: "DeckBar.MouseScroll.SmoothTimer", qos: .userInteractive)
    private let postEvent: @Sendable (CGEvent) -> Void

    init(postEvent: @escaping @Sendable (CGEvent) -> Void = { $0.post(tap: .cgSessionEventTap) }) {
        self.postEvent = postEvent
    }

    /// Set once tearing down has begun. Written on the main actor, read
    /// from the tap callback (arbitrary install-time thread): every access
    /// goes through `stateLock` (W1) — unsynchronized cross-thread Bool
    /// access is a data race under the Swift memory model.
    private var tornDown = false

    private func setTornDown(_ value: Bool) {
        stateLock.lock()
        tornDown = value
        stateLock.unlock()
    }

    private func isTornDown() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return tornDown
    }

    // B1: these two are written only on the main actor
    // (`installTapOnMain`/`teardownTapOnMain`) and read in `deinit` /
    // the tap callback, which cannot assume main-actor isolation.
    // `nonisolated(unsafe)` documents that single-writer invariant;
    // `@MainActor` here made `deinit` fail to compile under Swift 6.
    nonisolated(unsafe) private var eventTapPort: CFMachPort?
    nonisolated(unsafe) private var runLoopSource: CFRunLoopSource?

    deinit {
        // M-02: the tap callback receives a `passUnretained` pointer, so
        // the tap must be stopped before this instance can deallocate.
        // `stop()` requires the main actor, but `deinit` may run anywhere
        // and cannot await; do the minimal thread-safe teardown here:
        // flag the callback off, cancel the timer, then disable and
        // invalidate the tap port so it can never fire again.
        setTornDown(true)
        stateLock.lock()
        smoothGeneration &+= 1
        engine.reset()
        stopTimerLocked()
        stateLock.unlock()
        if let tap = eventTapPort {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
    }

    @MainActor
    @discardableResult
    func configure(settings newSettings: MouseScrollSettings) -> MouseScrollTapStatus {
        stateLock.lock()
        settings = newSettings
        if !newSettings.smoothMouseScrollEnabled {
            smoothGeneration &+= 1
            engine.reset()
            fractionalX = 0
            fractionalY = 0
            stopTimerLocked()
        }
        stateLock.unlock()

        guard newSettings.requiresEventTap else {
            teardownTapOnMain()
            return .disabled
        }

        guard MacAccessibilityPermission.isTrusted() else {
            teardownTapOnMain()
            return .needsAccessibilityPermission
        }

        if eventTapPort == nil {
            installTapOnMain()
        } else if let eventTapPort {
            CGEvent.tapEnable(tap: eventTapPort, enable: true)
        }

        return eventTapPort != nil ? .active : .needsAccessibilityPermission
    }

    @MainActor
    func stop() {
        stateLock.lock()
        settings = MouseScrollSettings()
        smoothGeneration &+= 1
        engine.reset()
        fractionalX = 0
        fractionalY = 0
        stopTimerLocked()
        stateLock.unlock()
        teardownTapOnMain()
    }

    @MainActor
    private func installTapOnMain() {
        guard eventTapPort == nil else { return }
        setTornDown(false)
        let mask = CGEventMask(1) << CGEventMask(CGEventType.scrollWheel.rawValue)
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: deckBarScrollWheelTapCallback,
            userInfo: userInfo
        ) else {
            return
        }

        // M-04: never register a nil run-loop source.
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            return
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        eventTapPort = tap
        runLoopSource = source
    }

    @MainActor
    private func teardownTapOnMain() {
        if let tap = eventTapPort {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTapPort = nil
        runLoopSource = nil
    }

    /// Synchronously re-enables the tap from inside the tap callback.
    /// M-01: the old implementation dispatched an async `Task` here, so
    /// every wheel event arriving before the task ran bypassed the tap
    /// (lost smoothing/reversal, one large jump). `CGEvent.tapEnable` is
    /// callable from the callback thread; synchronous re-enable also
    /// deduplicates repeated timeout notifications for free.
    fileprivate func reenableTap(_ tap: CFMachPort) {
        guard !isTornDown() else { return }
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    /// The stored tap port, for synchronous re-enable inside the tap
    /// callback. Deliberately not derived from the `CGEventTapProxy`
    /// (that is a callback proxy, not the tap itself): `CGEvent.tapEnable`
    /// operates on the `CFMachPort` created by `tapCreate`, which is
    /// exactly the port `installTapOnMain` stores. Returning it here
    /// avoids any main-actor hop from the callback thread.
    fileprivate func tapPortForReenable() -> CFMachPort? {
        eventTapPort
    }

    func handleScrollEvent(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        let userData = event.getIntegerValueField(.eventSourceUserData)
        let isSynthetic = userData == ScrollWheelEventTag.syntheticMagic
        let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        let scrollPhase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
        let momentumPhase = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
        let deltaY = Double(event.getIntegerValueField(.scrollWheelEventDeltaAxis1))
        let deltaX = Double(event.getIntegerValueField(.scrollWheelEventDeltaAxis2))

        let input = ScrollWheelEventInput(
            deltaX: deltaX,
            deltaY: deltaY,
            isContinuous: isContinuous,
            scrollPhase: scrollPhase,
            momentumPhase: momentumPhase,
            isSynthetic: isSynthetic
        )

        stateLock.lock()
        let currentSettings = settings
        let decision = ScrollWheelProcessor.decide(event: input, settings: currentSettings)

        switch decision {
        case .passThrough:
            stateLock.unlock()
            return Unmanaged.passUnretained(event)

        case .emitImmediately(let adjustedX, let adjustedY):
            stateLock.unlock()
            if currentSettings.reverseExternalMouseScroll {
                event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: Int64(adjustedY.rounded()))
                event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: Int64(adjustedX.rounded()))
                let pointY = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
                let pointX = event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)
                event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: -pointY)
                event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: -pointX)
                let fixedY = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
                let fixedX = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)
                event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -fixedY)
                event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: -fixedX)
            }
            return Unmanaged.passUnretained(event)

        case .enqueueSmooth(let adjustedX, let adjustedY):
            engine.enqueue(deltaX: adjustedX, deltaY: adjustedY, strength: currentSettings.smoothScrollStrength)
            startTimerLocked()
            stateLock.unlock()
            return nil
        }
    }

    private func startTimerLocked() {
        guard smoothTimer == nil else { return }
        lastTickUptime = ProcessInfo.processInfo.systemUptime
        let timer = DispatchSource.makeTimerSource(queue: timerQueue)
        timer.schedule(deadline: .now() + .milliseconds(4), repeating: .milliseconds(8), leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in
            self?.processSmoothTimerTick()
        }
        smoothTimer = timer
        timer.resume()
    }

    private func stopTimerLocked() {
        smoothTimer?.setEventHandler {}
        smoothTimer?.cancel()
        smoothTimer = nil
    }

    private func processSmoothTimerTick() {
        let now = ProcessInfo.processInfo.systemUptime
        var emitX: Int32 = 0
        var emitY: Int32 = 0

        stateLock.lock()
        guard settings.smoothMouseScrollEnabled, smoothTimer != nil else {
            stateLock.unlock()
            return
        }
        let generation = smoothGeneration
        let dt = lastTickUptime > 0 ? now - lastTickUptime : (1.0 / 120.0)
        lastTickUptime = now

        let step = engine.tick(dt: dt, strength: settings.smoothScrollStrength)
        fractionalX += step.deltaX
        fractionalY += step.deltaY

        if !step.shouldContinue {
            emitX = Int32(fractionalX.rounded())
            emitY = Int32(fractionalY.rounded())
            fractionalX = 0
            fractionalY = 0
            stopTimerLocked()
        } else {
            emitX = Int32(fractionalX)
            emitY = Int32(fractionalY)
            fractionalX -= Double(emitX)
            fractionalY -= Double(emitY)
        }
        stateLock.unlock()

        guard emitX != 0 || emitY != 0 else { return }
        guard let syntheticEvent = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 2,
            wheel1: emitY,
            wheel2: emitX,
            wheel3: 0
        ) else {
            return
        }
        syntheticEvent.setIntegerValueField(.eventSourceUserData, value: ScrollWheelEventTag.syntheticMagic)
        let shouldPost = stateLock.withLock {
            settings.smoothMouseScrollEnabled && smoothGeneration == generation && !tornDown
        }
        if shouldPost {
            postEvent(syntheticEvent)
        }
    }
}

private func deckBarScrollWheelTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let controller = Unmanaged<MacMouseScrollController>.fromOpaque(userInfo).takeUnretainedValue()

    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let tap = controller.tapPortForReenable() {
            controller.reenableTap(tap)
        }
        return Unmanaged.passUnretained(event)
    }

    guard type == .scrollWheel,
          event.getIntegerValueField(.eventSourceUserData) != ScrollWheelEventTag.syntheticMagic else {
        return Unmanaged.passUnretained(event)
    }

    return controller.handleScrollEvent(event)
}
#endif
