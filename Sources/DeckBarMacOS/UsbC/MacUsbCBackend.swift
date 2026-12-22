#if os(macOS)
import Foundation
import CoreFoundation
import Darwin
import IOKit
import os
import DeckBarCore

public final class MacUsbCBackend: UsbCBackend, BackendHotplugObserving, @unchecked Sendable {
    public let hardwareEvents: AsyncStream<UsbCHardwareEvent>

    /// IOKit 热插拔类名清单（含 M1 Pro/Max T6000 与 M3 Pro/Max T6030；不存在的类名匹配为空结果，无副作用，需真机 10 型号矩阵复核）。
    public static let typeCPhyServiceClasses: [String] = [
        "AppleT8103TypeCPhy", "AppleT8112TypeCPhy", "AppleT8122TypeCPhy", "AppleT8132TypeCPhy",
        "AppleT6000TypeCPhy", "AppleT6020TypeCPhy", "AppleT6030TypeCPhy"
    ]

    private let eventContinuation: AsyncStream<UsbCHardwareEvent>.Continuation
    private let hotplugObserver: IOHotplugObserver
    private let cacheLock = NSLock()
    private var cachedSnapshot: UsbCInspectionInput?
    private var cachedAt: Date?
    private var inFlightTask: Task<UsbCInspectionInput, Error>?
    /// 短 TTL 合并窗口：连点刷新在窗口内直接复用结果，避免 system_profiler 子进程风暴。
    public static let cacheTTL: TimeInterval = 10
    private static let logger = Logger(subsystem: "DeckBar.UsbC", category: "MacUsbCBackend")

    public init() {
        let streamPair = AsyncStream<UsbCHardwareEvent>.makeStream(bufferingPolicy: .bufferingNewest(64))
        self.hardwareEvents = streamPair.stream
        self.eventContinuation = streamPair.continuation
        self.hotplugObserver = IOHotplugObserver { [continuation = streamPair.continuation] event in
            continuation.yield(event)
        }
        // 延迟注册：仅当 UsbCInspectorService.observe() 真正被订阅时才启动 6 个 IOKit 通知，冷启动零空转。
    }

    public func startHotplugObserving() {
        hotplugObserver.start()
    }

    deinit {
        hotplugObserver.stop()
        eventContinuation.finish()
    }

    public func collectSnapshot() async throws -> UsbCInspectionInput {
        try await collectSnapshot(force: false)
    }

    public func collectSnapshot(force: Bool) async throws -> UsbCInspectionInput {
        enum Action {
            case cached(UsbCInspectionInput)
            case existing(Task<UsbCInspectionInput, Error>)
            case started(Task<UsbCInspectionInput, Error>)
        }
        let action: Action = cacheLock.withLock {
            if !force, let cachedSnapshot, let cachedAt, Date().timeIntervalSince(cachedAt) < Self.cacheTTL {
                return .cached(cachedSnapshot)
            }
            if let inFlightTask {
                return .existing(inFlightTask)
            }
            let task = Task { [self] in try await collectSnapshotUncached() }
            inFlightTask = task
            return .started(task)
        }
        switch action {
        case let .cached(snapshot):
            return snapshot
        case let .existing(task):
            return try await task.value
        case let .started(task):
            do {
                let result = try await task.value
                cacheLock.withLock {
                    cachedSnapshot = result
                    cachedAt = Date()
                    inFlightTask = nil
                }
                return result
            } catch {
                cacheLock.withLock { inFlightTask = nil }
                throw error
            }
        }
    }

    private func collectSnapshotUncached() async throws -> UsbCInspectionInput {
        async let profilerInput = collectSystemProfilerInputOrNil()
        let ioRegistryInput = collectIORegistryInput()
        let systemProfilerInput = await profilerInput
        if systemProfilerInput == nil {
            Self.logger.fault("system_profiler USB-C collection failed; falling back to IORegistry only")
        }
        return (systemProfilerInput ?? UsbCInspectionInput()) + ioRegistryInput
    }

    private func collectSystemProfilerInputOrNil() async -> UsbCInspectionInput? {
        guard let result = try? await MacCommandRunner.run(
            executablePath: "/usr/sbin/system_profiler",
            arguments: ["-json", "SPDisplaysDataType", "SPUSBDataType", "SPThunderboltDataType", "SPPowerDataType"],
            timeout: .seconds(4),
            captureStandardError: false
        ), result.terminationStatus == 0 else { return nil }
        return try? UsbCSystemProfilerParser.parse(data: result.stdout)
    }

    private func collectIORegistryInput() -> UsbCInspectionInput {
        let serviceClasses = ["AppleSmartBattery", "AppleARMPMUCharger", "IOUSBHostDevice"] + Self.typeCPhyServiceClasses + ["IOThunderboltPort"]
        var properties = ioPortDictionariesWithChildren()
        properties.append(contentsOf: serviceClasses.flatMap { registryProperties(matchingServiceClass: $0) })
        return UsbCIORegistryParser.parseProperties(properties)
    }

    private func ioPortDictionariesWithChildren() -> [[String: Any]] {
        var iterator = io_iterator_t()
        guard let matching = IOServiceMatching("IOPort"),
              IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var result: [[String: Any]] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard var properties = registryDictionary(for: service, serviceClass: "IOPort") else { continue }
            let children = childDictionaries(of: service, maxDepth: 2)
            if !children.isEmpty {
                properties["IORegistryEntryChildren"] = children
            }
            result.append(properties)
        }
        return result
    }

    private func childDictionaries(of service: io_registry_entry_t, maxDepth: Int) -> [[String: Any]] {
        guard maxDepth > 0 else { return [] }
        var childIterator = io_iterator_t()
        guard IORegistryEntryGetChildIterator(service, kIOServicePlane, &childIterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(childIterator) }

        var children: [[String: Any]] = []
        while case let child = IOIteratorNext(childIterator), child != 0 {
            defer { IOObjectRelease(child) }
            guard var childDict = registryDictionary(for: child, serviceClass: nil) else { continue }
            if maxDepth > 1 {
                let className = (childDict["IOObjectClass"] as? String)?.lowercased() ?? ""
                let featureType = (childDict["FeatureTypeDescription"] as? String)?.lowercased() ?? ""
                if className.contains("featurepowerin") || featureType == "power in" {
                    let grandchildren = childDictionaries(of: child, maxDepth: maxDepth - 1)
                    if !grandchildren.isEmpty {
                        childDict["IORegistryEntryChildren"] = grandchildren
                    }
                }
            }
            children.append(childDict)
        }
        return children
    }

    private func registryDictionary(for service: io_registry_entry_t, serviceClass: String?) -> [String: Any]? {
        var propertiesReference: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &propertiesReference, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let propertiesObject = propertiesReference?.takeRetainedValue(),
              var properties = propertiesObject as? [String: Any] else {
            return nil
        }
        if let serviceClass {
            properties["IOServiceClass"] = serviceClass
        }
        var classBuffer = [CChar](repeating: 0, count: 128)
        if IOObjectGetClass(service, &classBuffer) == KERN_SUCCESS {
            let className = classBuffer.withUnsafeBufferPointer { pointer in
                pointer.baseAddress.map { String(cString: $0) }
            }
            if let className, !className.isEmpty {
                properties["IOObjectClass"] = className
            }
        }
        if let entryName = MacIORegistry.registryEntryName(service), !entryName.isEmpty {
            properties["IORegistryEntryName"] = entryName
        }
        return properties
    }

    private func registryProperties(matchingServiceClass serviceClass: String) -> [[String: Any]] {
        MacIORegistry.properties(matchingServiceClass: serviceClass, includeServiceClass: true)
    }

}

private final class IOHotplugCallbackContext {
    weak var observer: IOHotplugObserver?
    let event: UsbCHardwareEvent

    init(observer: IOHotplugObserver, event: UsbCHardwareEvent) {
        self.observer = observer
        self.event = event
    }
}

private final class IOHotplugObserver: @unchecked Sendable {

    private let handler: @Sendable (UsbCHardwareEvent) -> Void
    private let queue = DispatchQueue(label: "DeckBar.UsbC.IOHotplugObserver", qos: .utility)
    private let queueSpecificKey = DispatchSpecificKey<Void>()
    private let lock = NSLock()
    private var notificationPort: IONotificationPortRef?
    private var notificationIterators: [io_iterator_t] = []
    private var callbackContexts: [IOHotplugCallbackContext] = []
    private var isStarted = false

    init(handler: @escaping @Sendable (UsbCHardwareEvent) -> Void) {
        self.handler = handler
        queue.setSpecific(key: queueSpecificKey, value: ())
    }

    func start() {
        lock.lock()
        if isStarted {
            lock.unlock()
            return
        }
        isStarted = true
        lock.unlock()

        queue.async { [self] in
            self.installNotifications()
        }
    }

    func stop() {
        // W3: `queue.sync` from `deinit` deadlocks when the last release
        // happens on `queue` itself (callback dropping the final ref).
        // If already on the queue, the serial queue guarantees this is
        // the only in-flight block, so tear down inline; otherwise sync
        // onto the queue to drain in-flight callbacks first (UAF guard:
        // contexts must outlive any passUnretained callback in flight).
        if DispatchQueue.getSpecific(key: queueSpecificKey) != nil {
            teardownOnQueue()
        } else {
            queue.sync { [self] in teardownOnQueue() }
        }
    }

    private func teardownOnQueue() {
        lock.lock()
        let port = notificationPort
        notificationPort = nil
        let iterators = notificationIterators
        notificationIterators.removeAll()
        let contexts = callbackContexts
        callbackContexts.removeAll()
        isStarted = false
        lock.unlock()
        for iterator in iterators {
            IOObjectRelease(iterator)
        }
        if let port {
            IONotificationPortDestroy(port)
        }
        _ = contexts // 屏障内释放，确保在途回调全部完成后再回收。
    }

    fileprivate func emit(_ event: UsbCHardwareEvent) {
        handler(event)
    }

    private func installNotifications() {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        IONotificationPortSetDispatchQueue(port, queue)

        let registrations: [(String, UsbCHardwareEvent)] = [
            ("IOUSBHostDevice", .usbDeviceArrived),
            ("IOThunderboltPort", .thunderboltPortChanged),
            ("IOPortTransportStateDisplayPort", .thunderboltPortChanged),
            ("AppleARMPMUCharger", .powerSourceChanged)
        ]

        var installedIterators: [io_iterator_t] = []
        var contexts: [IOHotplugCallbackContext] = []

        for (serviceClass, event) in registrations {
            for notificationName in [kIOFirstMatchNotification, kIOTerminatedNotification] {
                let context = IOHotplugCallbackContext(observer: self, event: event)
                contexts.append(context)
                var iterator = io_iterator_t()
                let result = IOServiceAddMatchingNotification(
                    port,
                    notificationName,
                    IOServiceMatching(serviceClass),
                    deckBarIOServiceMatchingCallback,
                    Unmanaged.passUnretained(context).toOpaque(),
                    &iterator
                )
                if result == KERN_SUCCESS {
                    installedIterators.append(iterator)
                    drain(iterator: iterator)
                } else if iterator != 0 {
                    IOObjectRelease(iterator)
                }
            }
        }

        lock.lock()
        if isStarted {
            notificationPort = port
            notificationIterators = installedIterators
            callbackContexts = contexts
            lock.unlock()
        } else {
            lock.unlock()
            for iterator in installedIterators {
                IOObjectRelease(iterator)
            }
            IONotificationPortDestroy(port)
        }
    }

    private func drain(iterator: io_iterator_t) {
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            IOObjectRelease(service)
        }
    }
}

private func deckBarIOServiceMatchingCallback(reference: UnsafeMutableRawPointer?, iterator: io_iterator_t) {
    while true {
        let service = IOIteratorNext(iterator)
        if service == 0 { break }
        IOObjectRelease(service)
    }

    guard let reference else { return }
    let context = Unmanaged<IOHotplugCallbackContext>.fromOpaque(reference).takeUnretainedValue()
    context.observer?.emit(context.event)
}

#endif
