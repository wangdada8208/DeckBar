#if os(macOS)
import Foundation
import CoreFoundation
import Darwin
import IOKit
import DeckBarCore

public enum MacUsbCCollectionError: Error, Equatable, Sendable {
    case processFailed(terminationStatus: Int32)
    case collectionTimedOut
}

public final class MacUsbCBackend: UsbCBackend, @unchecked Sendable {
    public let hardwareEvents: AsyncStream<UsbCHardwareEvent>

    private let eventContinuation: AsyncStream<UsbCHardwareEvent>.Continuation
    private let hotplugObserver: IOHotplugObserver

    public init() {
        let streamPair = AsyncStream<UsbCHardwareEvent>.makeStream()
        self.hardwareEvents = streamPair.stream
        self.eventContinuation = streamPair.continuation
        self.hotplugObserver = IOHotplugObserver { [continuation = streamPair.continuation] event in
            continuation.yield(event)
        }
        self.hotplugObserver.start()
    }

    deinit {
        hotplugObserver.stop()
        eventContinuation.finish()
    }

    public func collectSnapshot() async throws -> UsbCInspectionInput {
        async let profilerInput = collectSystemProfilerInputOrNil()
        let ioRegistryInput = collectIORegistryInput()
        let systemProfilerInput = await profilerInput
        return (systemProfilerInput ?? UsbCInspectionInput()) + ioRegistryInput
    }

    private func collectSystemProfilerInputOrNil() async -> UsbCInspectionInput? {
        guard let data = try? await MonitoredProcess.run(
            executablePath: "/usr/sbin/system_profiler",
            arguments: ["-json", "SPUSBDataType", "SPThunderboltDataType", "SPPowerDataType"],
            timeout: .seconds(4)
        ) else {
            return nil
        }
        return try? UsbCSystemProfilerParser.parse(data: data)
    }

    private func collectIORegistryInput() -> UsbCInspectionInput {
        let serviceClasses = [
            "AppleARMPMUCharger",
            "IOUSBHostDevice",
            "AppleT8103TypeCPhy",
            "AppleT8112TypeCPhy",
            "AppleT8122TypeCPhy",
            "AppleT8132TypeCPhy",
            "AppleT6020TypeCPhy",
            "IOThunderboltPort"
        ]
        let properties = serviceClasses.flatMap { registryProperties(matchingServiceClass: $0) }
        return UsbCIORegistryParser.parseProperties(properties)
    }

    private func registryProperties(matchingServiceClass serviceClass: String) -> [[String: Any]] {
        var iterator = io_iterator_t()
        let matching = IOServiceMatching(serviceClass)
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return []
        }
        defer {
            IOObjectRelease(iterator)
        }

        var result: [[String: Any]] = []
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer {
                IOObjectRelease(service)
            }

            var propertiesReference: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(service, &propertiesReference, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let propertiesObject = propertiesReference?.takeRetainedValue(),
                  var properties = propertiesObject as? [String: Any] else {
                continue
            }
            properties["IOServiceClass"] = serviceClass
            var entryNameBuffer = [CChar](repeating: 0, count: 128)
            if IORegistryEntryGetName(service, &entryNameBuffer) == KERN_SUCCESS {
                let entryName = entryNameBuffer.withUnsafeBufferPointer { buffer -> String? in
                    guard let baseAddress = buffer.baseAddress else { return nil }
                    return String(cString: baseAddress)
                }
                if let entryName, !entryName.isEmpty {
                    properties["IORegistryEntryName"] = entryName
                }
            }
            result.append(properties)
        }
        return result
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
    private let lock = NSLock()
    private var notificationPort: IONotificationPortRef?
    private var notificationIterators: [io_iterator_t] = []
    private var callbackContexts: [IOHotplugCallbackContext] = []
    private var isStarted = false

    init(handler: @escaping @Sendable (UsbCHardwareEvent) -> Void) {
        self.handler = handler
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
        lock.lock()
        let port = notificationPort
        notificationPort = nil
        let iterators = notificationIterators
        notificationIterators.removeAll()
        callbackContexts.removeAll()
        isStarted = false
        lock.unlock()

        for iterator in iterators {
            IOObjectRelease(iterator)
        }
        if let port {
            IONotificationPortDestroy(port)
        }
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

private final class MonitoredProcess: @unchecked Sendable {
    let process: Process
    let outputPipe: Pipe
    private let lock = NSLock()
    private var timedOut = false

    init(executablePath: String, arguments: [String]) {
        let process = Process()
        let outputPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.standardOutput = outputPipe
        process.standardError = FileHandle.nullDevice
        self.process = process
        self.outputPipe = outputPipe
    }

    static func run(executablePath: String, arguments: [String], timeout: Duration) async throws -> Data {
        let monitoredProcess = MonitoredProcess(executablePath: executablePath, arguments: arguments)
        return try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask {
                try monitoredProcess.runAndCollectOutput()
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                try Task.checkCancellation()
                monitoredProcess.markTimedOutAndTerminate()
                try? await Task.sleep(for: .milliseconds(250))
                monitoredProcess.forceKillIfRunning()
                throw MacUsbCCollectionError.collectionTimedOut
            }

            guard let output = try await group.next() else {
                throw MacUsbCCollectionError.collectionTimedOut
            }
            group.cancelAll()
            return output
        }
    }

    private func runAndCollectOutput() throws -> Data {
        try process.run()
        try? outputPipe.fileHandleForWriting.close()
        let outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        if wasTimedOut() {
            throw MacUsbCCollectionError.collectionTimedOut
        }
        guard process.terminationStatus == 0 else {
            throw MacUsbCCollectionError.processFailed(terminationStatus: process.terminationStatus)
        }
        return outputData
    }

    private func markTimedOutAndTerminate() {
        lock.lock()
        timedOut = true
        lock.unlock()
        if process.isRunning {
            process.terminate()
        }
    }

    private func forceKillIfRunning() {
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
    }

    private func wasTimedOut() -> Bool {
        lock.lock()
        let value = timedOut
        lock.unlock()
        return value
    }
}
#endif
