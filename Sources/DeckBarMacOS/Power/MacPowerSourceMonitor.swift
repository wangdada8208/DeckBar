#if os(macOS)
import CoreFoundation
import IOKit.ps

@MainActor
final class MacPowerSourceMonitor {
    private let onChange: @MainActor () -> Void
    private var source: CFRunLoopSource?

    init(onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
    }

    func start() {
        guard source == nil, let registration = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let monitor = Unmanaged<MacPowerSourceMonitor>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated {
                monitor.onChange()
            }
        }, Unmanaged.passUnretained(self).toOpaque()) else { return }
        let source = registration.takeRetainedValue()
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    func stop() {
        if let source { CFRunLoopSourceInvalidate(source) }
        source = nil
    }
}
#endif
