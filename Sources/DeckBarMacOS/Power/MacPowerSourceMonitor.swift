#if os(macOS)
import CoreFoundation
import IOKit.ps

@MainActor
final class MacPowerSourceMonitor {
    private let onChange: @MainActor () -> Void
    private var registration: Registration?

    private final class Registration {
        let source: CFRunLoopSource

        init(_ source: CFRunLoopSource) { self.source = source }

        deinit { CFRunLoopSourceInvalidate(source) }
    }

    init(onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
    }

    func start() {
        guard registration == nil, let handle = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let monitor = Unmanaged<MacPowerSourceMonitor>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated {
                monitor.onChange()
            }
        }, Unmanaged.passUnretained(self).toOpaque()) else { return }
        let source = handle.takeRetainedValue()
        registration = Registration(source)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    func stop() {
        registration = nil
    }
}
#endif
