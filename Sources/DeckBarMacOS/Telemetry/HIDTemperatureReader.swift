#if os(macOS)
import CoreFoundation
import Darwin
import Foundation

final class HIDTemperatureReader: @unchecked Sendable {
    private typealias CreateClient = @convention(c) (CFAllocator?) -> UnsafeMutableRawPointer?
    private typealias SetMatching = @convention(c) (UnsafeMutableRawPointer?, CFDictionary?) -> Int32
    private typealias CopyServices = @convention(c) (UnsafeMutableRawPointer?) -> Unmanaged<CFArray>?
    private typealias CopyProperty = @convention(c) (UnsafeRawPointer, CFString) -> Unmanaged<CFString>?
    private typealias CopyEvent = @convention(c) (UnsafeRawPointer, Int64, Int32, Int64) -> UnsafeMutableRawPointer?
    private typealias EventFloatValue = @convention(c) (UnsafeRawPointer, Int32) -> Double

    private let ioKitHandle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)

    private lazy var client: UnsafeMutableRawPointer? = {
        guard let createClient: CreateClient = symbol("IOHIDEventSystemClientCreate"),
            let setMatching: SetMatching = symbol("IOHIDEventSystemClientSetMatching"),
            let client = createClient(kCFAllocatorDefault)
        else { return nil }
        _ = setMatching(client, ["PrimaryUsagePage": 0xFF00, "PrimaryUsage": 5] as CFDictionary)
        return client
    }()
    private lazy var copyServices: CopyServices? = symbol("IOHIDEventSystemClientCopyServices")
    private lazy var copyProperty: CopyProperty? = symbol("IOHIDServiceClientCopyProperty")
    private lazy var copyEvent: CopyEvent? = symbol("IOHIDServiceClientCopyEvent")
    private lazy var eventFloatValue: EventFloatValue? = symbol("IOHIDEventGetFloatValue")

    deinit {
        if let client { releaseOpaqueObject(client) }
        // Deliberately no `dlclose`: function pointers taken from this
        // handle stay callable for the life of the process. Unloading
        // IOKit here would make any later use of those pointers UB, so
        // the handle is retained for the process lifetime instead.
        _ = ioKitHandle
    }

    func cpuTemperatureCelsius() -> Double? {
        guard let client, let copyServices, let copyProperty, let copyEvent, let eventFloatValue else { return nil }
        guard let services = copyServices(client)?.takeRetainedValue() else { return nil }

        var cpuLikeTemperatures: [Double] = []
        var allTemperatures: [Double] = []
        let count = CFArrayGetCount(services)
        for index in 0..<count {
            guard let opaqueService = CFArrayGetValueAtIndex(services, index) else { continue }
            var name = ""
            if let productName = copyProperty(opaqueService, "Product" as CFString)?.takeRetainedValue() {
                name = productName as String
            }
            guard let event = copyEvent(opaqueService, 15, 0, 0) else { continue }
            let value = eventFloatValue(event, Int32(15 << 16))
            releaseOpaqueObject(event)
            guard value.isFinite, value > 0, value < 150 else { continue }

            allTemperatures.append(value)
            if name.hasPrefix("pACC MTR Temp Sensor")
                || name.hasPrefix("PMGR SOC Die Temp")
                || name.hasPrefix("PMU tdie")
            {
                cpuLikeTemperatures.append(value)
            }
        }

        // No fallback to arbitrary sensors: a battery/SSD probe must
        // never be presented as CPU temperature. Returning nil here
        // correctly falls through to the SMC path in the caller.
        return cpuLikeTemperatures.max()
    }

    private func symbol<T>(_ name: String) -> T? {
        guard let ioKitHandle, let pointer = dlsym(ioKitHandle, name) else { return nil }
        return unsafeBitCast(pointer, to: T.self)
    }

    private func releaseOpaqueObject(_ pointer: UnsafeRawPointer) {
        Unmanaged<AnyObject>.fromOpaque(pointer).release()
    }
}
#endif
