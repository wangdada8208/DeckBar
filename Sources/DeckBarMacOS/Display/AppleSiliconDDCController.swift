#if os(macOS)
import CoreFoundation
import CoreGraphics
import Darwin
import DeckBarCore
import Foundation
import IOKit

typealias IOAVServiceRef = UnsafeMutableRawPointer
private typealias IOAVServiceCreateWithServiceFn = @convention(c) (CFAllocator?, io_service_t) -> IOAVServiceRef?
private typealias IOAVServiceWriteI2CFn = @convention(c) (IOAVServiceRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
private typealias IOAVServiceReadI2CFn = @convention(c) (IOAVServiceRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn

struct DDCDisplayIdentity: Equatable, Sendable {
    let vendor: UInt32
    let product: UInt32
    let serial: UInt32
}

protocol DDCControlling: Sendable {
    func hasService(for displayID: CGDirectDisplayID) async -> Bool
    func invalidate() async
    func writeVCP(displayID: CGDirectDisplayID, code: UInt8, value: UInt16) async throws
    func readVCP(displayID: CGDirectDisplayID, code: UInt8) async throws -> DDCVCPFeatureReply
}

final class AppleSiliconDDCController: @unchecked Sendable, DDCControlling {
    private let ioQueue = DispatchQueue(label: "DeckBar.display.ddc", qos: .userInitiated)
    private let ioQueueSpecificKey = DispatchSpecificKey<Void>()
    private var serviceCache = DDCServiceCache<IOAVServiceRef>()

    private let createService: IOAVServiceCreateWithServiceFn?
    private let writeI2C: IOAVServiceWriteI2CFn?
    private let readI2C: IOAVServiceReadI2CFn?
    private let enumerateServicesHandler: (@Sendable () -> [CGDirectDisplayID: IOAVServiceRef])?
    private let writePayloadHandler: (@Sendable (IOAVServiceRef, [UInt8]) throws -> Void)?
    private let readReplyHandler: (@Sendable (IOAVServiceRef) throws -> [UInt8])?
    private let releaseServiceHandler: @Sendable (IOAVServiceRef) -> Void
    private let retryWaitsMicroseconds: [useconds_t]

    // I2C slave address 0x37 is the DDC display write address (0x6E) >> 1;
    // data address 0x51 is the host source address.
    private static let i2cSlaveAddress: UInt32 = UInt32(DDCCICodec.displayWriteAddress >> 1)
    private static let i2cDataAddress: UInt32 = UInt32(DDCCICodec.hostSourceAddress)
    private static let i2cAlternateDataAddress: UInt32 = 0
    private static let defaultRetryWaitsMicroseconds: [useconds_t] = [45_000, 80_000, 120_000]

    init() {
        ioQueue.setSpecific(key: ioQueueSpecificKey, value: ())
        let ioKitHandle = PrivateFramework.openOnce([
            "/System/Library/Frameworks/IOKit.framework/IOKit"
        ])
        createService = PrivateFramework.symbol("IOAVServiceCreateWithService", from: ioKitHandle)
        writeI2C = PrivateFramework.symbol("IOAVServiceWriteI2C", from: ioKitHandle)
        readI2C = PrivateFramework.symbol("IOAVServiceReadI2C", from: ioKitHandle)
        enumerateServicesHandler = nil
        writePayloadHandler = nil
        readReplyHandler = nil
        releaseServiceHandler = Self.release
        retryWaitsMicroseconds = Self.defaultRetryWaitsMicroseconds
    }

    init(
        enumerateServices: @escaping @Sendable () -> [CGDirectDisplayID: IOAVServiceRef],
        writePayload: @escaping @Sendable (IOAVServiceRef, [UInt8]) throws -> Void,
        readReply: @escaping @Sendable (IOAVServiceRef) throws -> [UInt8],
        releaseService: @escaping @Sendable (IOAVServiceRef) -> Void = { _ in },
        retryWaitsMicroseconds: [useconds_t] = [0, 0, 0]
    ) {
        ioQueue.setSpecific(key: ioQueueSpecificKey, value: ())
        createService = nil
        writeI2C = nil
        readI2C = nil
        enumerateServicesHandler = enumerateServices
        writePayloadHandler = writePayload
        readReplyHandler = readReply
        releaseServiceHandler = releaseService
        self.retryWaitsMicroseconds = retryWaitsMicroseconds
    }

    func hasService(for displayID: CGDirectDisplayID) async -> Bool {
        await withCheckedContinuation { continuation in
            ioQueue.async { continuation.resume(returning: self.service(for: displayID) != nil) }
        }
    }

    private func service(for displayID: CGDirectDisplayID) -> IOAVServiceRef? {
        serviceCache.service(
            for: displayID,
            enumerate: {
                if let enumerateServicesHandler {
                    return enumerateServicesHandler()
                }
                return self.enumerateServicesByDisplay()
            },
            release: releaseServiceHandler
        )
    }

    func invalidate() async {
        await withCheckedContinuation { continuation in
            ioQueue.async {
                self.serviceCache.invalidate(release: self.releaseServiceHandler)
                continuation.resume()
            }
        }
    }

    deinit {
        // W4: `serviceCache` is ioQueue-owned; releasing from an
        // arbitrary deinit thread races `invalidate()` and can double-
        // release. Hop onto ioQueue (or run inline if deinit already
        // happens on it) so release+clear are atomic vs queue work.
        if DispatchQueue.getSpecific(key: ioQueueSpecificKey) != nil {
            releaseCachedServicesOnQueue()
        } else {
            ioQueue.sync { self.releaseCachedServicesOnQueue() }
        }
    }

    private func releaseCachedServicesOnQueue() {
        serviceCache.releaseAll(release: releaseServiceHandler)
    }

    private static func release(_ service: IOAVServiceRef) {
        Unmanaged<AnyObject>.fromOpaque(service).release()
    }

    func writeVCP(displayID: CGDirectDisplayID, code: UInt8, value: UInt16) async throws {
        try await perform { try self.writeVCPOnQueue(displayID: displayID, code: code, value: value) }
    }

    func readVCP(displayID: CGDirectDisplayID, code: UInt8) async throws -> DDCVCPFeatureReply {
        try await perform { try self.readVCPOnQueue(displayID: displayID, code: code) }
    }

    private func perform<Value: Sendable>(_ operation: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            ioQueue.async { continuation.resume(with: Result(catching: operation)) }
        }
    }

    private func writeVCPOnQueue(displayID: CGDirectDisplayID, code: UInt8, value: UInt16) throws {
        if writePayloadHandler == nil {
            guard createService != nil, writeI2C != nil else {
                throw DeckBarError.unsupported("IOAVService is not available on this Mac")
            }
        }
        guard let service = service(for: displayID) else {
            throw DeckBarError.unsupported("No working DDC channel for display \(displayID)")
        }
        let packet = DDCCICodec.encodeSetVCP(code: code, value: value)
        let payload = try DDCCICodec.ioavPayload(fromPacket: packet)
        do {
            if let writePayloadHandler {
                try writePayloadHandler(service, payload)
            } else {
                try writePayload(payload, service: service)
            }
        } catch {
            dropCachedService(for: displayID)
            throw error
        }
    }

    private func readVCPOnQueue(displayID: CGDirectDisplayID, code: UInt8) throws -> DDCVCPFeatureReply {
        if writePayloadHandler == nil || readReplyHandler == nil {
            guard createService != nil, writeI2C != nil, readI2C != nil else {
                throw DeckBarError.unsupported("IOAVService is not available on this Mac")
            }
        }
        guard let service = service(for: displayID) else {
            throw DeckBarError.unsupported("No working DDC channel for display \(displayID)")
        }
        let packet = DDCCICodec.encodeGetVCP(code: code)
        let payload = try DDCCICodec.ioavPayload(fromPacket: packet)
        // Slow displays may need longer than a single 45ms wait; retry the
        // whole Get with increasing waits, then drop the cached channel.
        var lastError: Error = DeckBarError.operationFailed("DDC read failed")
        for wait in retryWaitsMicroseconds {
            do {
                if let writePayloadHandler {
                    try writePayloadHandler(service, payload)
                } else {
                    try writePayload(payload, service: service)
                }
            } catch {
                dropCachedService(for: displayID)
                throw error
            }
            if wait > 0 {
                usleep(wait)
            }
            do {
                let replyBytes: [UInt8]
                if let readReplyHandler {
                    replyBytes = try readReplyHandler(service)
                } else {
                    replyBytes = try readReply(service: service)
                }
                // A valid decoded reply — including `.unsupportedVCPCode` —
                // proves the I2C channel is healthy, so keep the cached handle.
                return try DDCCICodec.decodeGetVCPReply(replyBytes)
            } catch {
                lastError = error
            }
        }
        dropCachedService(for: displayID)
        throw lastError
    }

    /// Must be called on ioQueue. Drops only the failed display's handle and
    /// marks it for scoped recovery on its next access, keeping other healthy
    /// cached display handles intact.
    private func dropCachedService(for displayID: CGDirectDisplayID) {
        serviceCache.dropService(for: displayID, release: releaseServiceHandler)
    }

    private func writePayload(_ payload: [UInt8], service: IOAVServiceRef) throws {
        guard let writeI2C else { throw DeckBarError.unsupported("IOAVServiceWriteI2C unavailable") }
        var payloadCopy = payload
        let result: IOReturn = payloadCopy.withUnsafeMutableBytes { buffer in
            guard let baseAddress = buffer.baseAddress else { return kIOReturnBadArgument }
            return writeI2C(service, Self.i2cSlaveAddress, Self.i2cDataAddress, baseAddress, UInt32(buffer.count))
        }
        guard result == kIOReturnSuccess else {
            throw DeckBarError.operationFailed("DDC write failed with IOReturn \(result)")
        }
    }

    private func readReply(service: IOAVServiceRef) throws -> [UInt8] {
        guard let readI2C else { throw DeckBarError.unsupported("IOAVServiceReadI2C unavailable") }
        for dataAddress in [Self.i2cDataAddress, Self.i2cAlternateDataAddress] {
            var reply = [UInt8](repeating: 0, count: 11)
            let result: IOReturn = reply.withUnsafeMutableBytes { buffer in
                guard let baseAddress = buffer.baseAddress else { return kIOReturnBadArgument }
                return readI2C(service, 0x37, dataAddress, baseAddress, UInt32(buffer.count))
            }
            if result == kIOReturnSuccess, reply.contains(where: { $0 != 0 }) {
                return reply
            }
        }
        throw DeckBarError.operationFailed("DDC read failed")
    }

    private func enumerateServicesByDisplay() -> [CGDirectDisplayID: IOAVServiceRef] {
        #if arch(arm64)
        guard createService != nil, readI2C != nil else { return [:] }
        let externalDisplays = onlineExternalDisplays()
        guard !externalDisplays.isEmpty else { return [:] }

        var orderedServices: [IOAVServiceRef] = []
        var identities: [DDCDisplayIdentity?] = []

        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        guard root != IO_OBJECT_NULL else { return [:] }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryCreateIterator(
            root,
            kIOServicePlane,
            IOOptionBits(kIORegistryIterateRecursively),
            &iterator
        ) == KERN_SUCCESS else {
            IOObjectRelease(root)
            return [:]
        }

        var entry = IOIteratorNext(iterator)
        while entry != IO_OBJECT_NULL {
            if Self.ioClassName(entry) == "DCPAVServiceProxy",
               let createService,
               let readI2C {
                let location = IORegistryEntryCreateCFProperty(entry, "Location" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
                if location == nil || location == "External",
                   let service = createService(kCFAllocatorDefault, entry) {
                    var probe = [UInt8](repeating: 0, count: 32)
                    let probeResult = probe.withUnsafeMutableBytes { buffer in
                        guard let baseAddress = buffer.baseAddress else { return kIOReturnBadArgument }
                        return readI2C(service, Self.i2cSlaveAddress, Self.i2cDataAddress, baseAddress, UInt32(buffer.count))
                    }
                    if probeResult == kIOReturnSuccess {
                        orderedServices.append(service)
                        identities.append(Self.identity(for: entry))
                    } else {
                        Self.release(service)
                    }
                }
            }

            IOObjectRelease(entry)
            entry = IOIteratorNext(iterator)
        }
        IOObjectRelease(iterator)
        IOObjectRelease(root)

        let matches = Self.matchServices(identities: identities, displays: externalDisplays)
        var result: [CGDirectDisplayID: IOAVServiceRef] = [:]
        for (displayID, serviceIndex) in matches where orderedServices.indices.contains(serviceIndex) {
            result[displayID] = orderedServices[serviceIndex]
        }
        let matchedIndices = Set(matches.values)
        for (index, service) in orderedServices.enumerated() where !matchedIndices.contains(index) {
            Self.release(service)
        }
        return result
        #else
        return [:]
        #endif
    }

    private func onlineExternalDisplays() -> [(id: CGDirectDisplayID, identity: DDCDisplayIdentity)] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).filter { CGDisplayIsBuiltin($0) == 0 }.map {
            (
                id: $0,
                identity: DDCDisplayIdentity(
                    vendor: CGDisplayVendorNumber($0),
                    product: CGDisplayModelNumber($0),
                    serial: CGDisplaySerialNumber($0)
                )
            )
        }
    }

    private static func matchServices(
        identities: [DDCDisplayIdentity?],
        displays: [(id: CGDirectDisplayID, identity: DDCDisplayIdentity)]
    ) -> [CGDirectDisplayID: Int] {
        var result: [CGDirectDisplayID: Int] = [:]
        var availableServices = Set(identities.indices)

        // Only pair when the candidate is unique: with several identical
        // displays/services any positional pairing can control the wrong
        // monitor. Unpaired displays simply fall back to software dimming.
        for display in displays {
            let candidates = availableServices.filter { identities[$0] == display.identity }
            if candidates.count == 1, let index = candidates.first {
                result[display.id] = index
                availableServices.remove(index)
            }
        }

        for display in displays where result[display.id] == nil {
            let candidates = availableServices.filter {
                guard let identity = identities[$0] else { return false }
                return identity.vendor == display.identity.vendor && identity.product == display.identity.product
            }
            if candidates.count == 1, let index = candidates.first {
                result[display.id] = index
                availableServices.remove(index)
            }
        }

        return result
    }

    /// Walks the AVService entry's ancestor chain looking for the
    /// DisplayAttributes of its own display. Registry iteration order does
    /// not guarantee a DisplayAttributes entry sits next to its AVService,
    /// so "most recently seen identity" heuristics mis-pair multi-display
    /// setups; ancestry does not.
    private static func identity(for serviceEntry: io_service_t) -> DDCDisplayIdentity? {
        var entryToCheck = serviceEntry
        var ownedEntry: io_service_t = IO_OBJECT_NULL
        defer {
            if ownedEntry != IO_OBJECT_NULL { IOObjectRelease(ownedEntry) }
        }
        for _ in 0..<16 {
            if let displayAttributes = IORegistryEntryCreateCFProperty(entryToCheck, "DisplayAttributes" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
               let productAttributes = displayAttributes["ProductAttributes"] as? [String: Any],
               let identity = identity(from: productAttributes) {
                return identity
            }
            var parent: io_service_t = IO_OBJECT_NULL
            guard IORegistryEntryGetParentEntry(entryToCheck, kIOServicePlane, &parent) == KERN_SUCCESS,
                  parent != IO_OBJECT_NULL else { return nil }
            if ownedEntry != IO_OBJECT_NULL { IOObjectRelease(ownedEntry) }
            ownedEntry = parent
            entryToCheck = parent
        }
        return nil
    }

    private static func identity(from productAttributes: [String: Any]) -> DDCDisplayIdentity? {
        func u32(_ value: Any?) -> UInt32? {
            if let value = value as? UInt32 { return value }
            if let value = value as? NSNumber { return value.uint32Value }
            if let value = value as? Int { return UInt32(bitPattern: Int32(truncatingIfNeeded: value)) }
            return nil
        }
        guard let vendor = u32(productAttributes["LegacyManufacturerID"]),
              let product = u32(productAttributes["ProductID"]) else { return nil }
        return DDCDisplayIdentity(
            vendor: vendor,
            product: product,
            serial: u32(productAttributes["SerialNumber"]) ?? 0
        )
    }

    private static func ioClassName(_ entry: io_service_t) -> String? {
        let buffer = UnsafeMutablePointer<CChar>.allocate(capacity: 128)
        defer { buffer.deallocate() }
        guard IOObjectGetClass(entry, buffer) == KERN_SUCCESS else { return nil }
        return String(cString: buffer)
    }
}
#endif
