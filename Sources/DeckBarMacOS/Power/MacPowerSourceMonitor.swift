#if os(macOS)
import CoreFoundation
import IOKit.ps

@MainActor
final class MacPowerSourceMonitor {
    private let onChange: @MainActor () -> Void
    private var registration: Registration?

    private final class CallbackBox: @unchecked Sendable {
        weak var monitor: MacPowerSourceMonitor?

        init(_ monitor: MacPowerSourceMonitor) {
            self.monitor = monitor
        }
    }

    private final class Registration {
        let source: CFRunLoopSource
        let box: CallbackBox

        init(_ source: CFRunLoopSource, box: CallbackBox) {
            self.source = source
            self.box = box
        }

        deinit {
            CFRunLoopSourceInvalidate(source)
            let box = self.box
            DispatchQueue.main.async { _ = box }
        }
    }

    init(onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
    }

    func start() {
        guard registration == nil else { return }
        let box = CallbackBox(self)
        guard let handle = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let box = Unmanaged<CallbackBox>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated {
                box.monitor?.onChange()
            }
        }, Unmanaged.passUnretained(box).toOpaque()) else { return }
        let source = handle.takeRetainedValue()
        registration = Registration(source, box: box)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    func stop() {
        registration = nil
    }
}
#endif
