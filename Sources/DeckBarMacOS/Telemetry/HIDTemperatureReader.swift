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

    func cpuTemperatureCelsius() -> Double? {
        guard let createClient: CreateClient = symbol("IOHIDEventSystemClientCreate"),
              let setMatching: SetMatching = symbol("IOHIDEventSystemClientSetMatching"),
              let copyServices: CopyServices = symbol("IOHIDEventSystemClientCopyServices"),
              let copyProperty: CopyProperty = symbol("IOHIDServiceClientCopyProperty"),
              let copyEvent: CopyEvent = symbol("IOHIDServiceClientCopyEvent"),
              let eventFloatValue: EventFloatValue = symbol("IOHIDEventGetFloatValue"),
              let client = createClient(kCFAllocatorDefault) else {
            return nil
        }
        defer { releaseOpaqueObject(client) }

        _ = setMatching(client, ["PrimaryUsagePage": 0xFF00, "PrimaryUsage": 5] as CFDictionary)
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
                || name.hasPrefix("PMU tdie") {
                cpuLikeTemperatures.append(value)
            }
        }

        return cpuLikeTemperatures.max() ?? allTemperatures.max()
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
