#if os(macOS)
import CoreFoundation
import IOKit.ps

@MainActor
final class MacPowerSourceMonitor {
    private let onChange: @MainActor () -> Void
    private var registration: Registration?

    private final class Registration {
        let source: CFRunLoopSource
        /// Strongly held so the C callback context can never dangle:
        /// the source stays invalidated (in `deinit`) only after this
        /// reference is gone, and `stop()` drops it synchronously.
        let monitor: MacPowerSourceMonitor

        init(_ source: CFRunLoopSource, monitor: MacPowerSourceMonitor) {
            self.source = source
            self.monitor = monitor
        }

        deinit { CFRunLoopSourceInvalidate(source) }
    }

    init(onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
    }

    func start() {
        guard registration == nil,
            let handle = IOPSNotificationCreateRunLoopSource(
                { context in
                    guard let context else { return }
                    let monitor = Unmanaged<MacPowerSourceMonitor>.fromOpaque(context).takeUnretainedValue()
                    MainActor.assumeIsolated {
                        monitor.onChange()
                    }
                }, Unmanaged.passUnretained(self).toOpaque())
        else { return }
        let source = handle.takeRetainedValue()
        registration = Registration(source, monitor: self)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    func stop() {
        registration = nil
    }
}
#endif
