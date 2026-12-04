#if os(macOS)
import CoreFoundation
import Darwin
import DeckBarCore
import Foundation
import IOBluetooth
import IOKit

public actor MacBluetoothBatteryBackend: BluetoothBatteryBackend {
    private var lastProfilerFetchAt: Date?
    private var cachedProfilerDevices: [BluetoothPeripheralBattery] = []
    private let profilerCooldownSeconds: TimeInterval = 45

    public init() {}

    public func collectConnectedBatteries(allowAudioFallback: Bool) async -> [BluetoothPeripheralBattery] {
        let ioKitDevices = Self.collectIOKitHIDDevices()
        let connectedRecords = Self.collectIOBluetoothConnectedRecords()

        let needsAudioFallback = Self.shouldRunAudioFallback(
            ioKitDevices: ioKitDevices,
            connectedRecords: connectedRecords
        )

        var profilerDevices: [BluetoothPeripheralBattery] = []
        let now = Date()

        if allowAudioFallback && needsAudioFallback {
            let isCooldownElapsed = lastProfilerFetchAt.map { now.timeIntervalSince($0) >= profilerCooldownSeconds } ?? true
            if isCooldownElapsed {
                if let fetched = await Self.fetchSystemProfilerBluetooth() {
                    cachedProfilerDevices = fetched
                    lastProfilerFetchAt = Date()
                }
                profilerDevices = cachedProfilerDevices
            } else if let lastFetch = lastProfilerFetchAt, now.timeIntervalSince(lastFetch) < 120 {
                profilerDevices = cachedProfilerDevices
            }
        } else if let lastFetch = lastProfilerFetchAt, now.timeIntervalSince(lastFetch) < 120 {
            profilerDevices = cachedProfilerDevices
        }

        return BluetoothBatteryParser.merge(
            ioKitDevices: ioKitDevices,
            connectedRecords: connectedRecords,
            profilerDevices: profilerDevices
        )
    }

    private static func shouldRunAudioFallback(
        ioKitDevices: [BluetoothPeripheralBattery],
        connectedRecords: [BluetoothConnectedDeviceRecord]
    ) -> Bool {
        let ioKitKeys = Set(ioKitDevices.map { $0.name.lowercased() } + ioKitDevices.map(\.id))
        let hasAudioWithoutBattery = connectedRecords.contains { record in
            guard record.isConnected else { return false }
            let category = BluetoothPeripheralClassifier.classify(name: record.name, minorClass: record.minorClass)
            guard category == .headphones else { return false }
            let addressKey = record.address?.lowercased().filter { $0.isHexDigit }
            if let addressKey, ioKitKeys.contains(addressKey) {
                return false
            }
            return !ioKitKeys.contains(record.name.lowercased())
        }
        if hasAudioWithoutBattery {
            return true
        }
        return ioKitDevices.isEmpty && !connectedRecords.isEmpty
    }

    private static func collectIOKitHIDDevices() -> [BluetoothPeripheralBattery] {
        let serviceClasses = [
            "AppleDeviceManagementHIDEventService",
            "IOHIDDevice"
        ]
        let properties = serviceClasses.flatMap { registryProperties(matchingServiceClass: $0) }
        return BluetoothBatteryParser.parseIOKitHIDDevices(properties)
    }

    private static func registryProperties(matchingServiceClass serviceClass: String) -> [[String: Any]] {
        var iterator = io_iterator_t()
        guard let matching = IOServiceMatching(serviceClass),
              IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var result: [[String: Any]] = []
        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer { IOObjectRelease(service) }

            var propertiesReference: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(service, &propertiesReference, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let propertiesObject = propertiesReference?.takeRetainedValue(),
                  var properties = propertiesObject as? [String: Any] else {
                continue
            }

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

    private static func collectIOBluetoothConnectedRecords() -> [BluetoothConnectedDeviceRecord] {
        guard let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else {
            return []
        }

        var records: [BluetoothConnectedDeviceRecord] = []
        for device in paired where device.isConnected() {
            let address = device.addressString
            let name = (device.name?.isEmpty == false ? device.name : address) ?? "蓝牙设备"
            let minorClass = minorClassLabel(
                major: UInt32(device.deviceClassMajor),
                minor: UInt32(device.deviceClassMinor)
            )
            let id = address?.lowercased().filter { $0.isHexDigit } ?? name.lowercased()
            records.append(
                BluetoothConnectedDeviceRecord(
                    id: id,
                    name: name,
                    address: address,
                    minorClass: minorClass,
                    isConnected: true
                )
            )
        }
        return records
    }

    private static func minorClassLabel(major: UInt32, minor: UInt32) -> String? {
        switch major {
        case 0x04: // Audio / Video
            return "Headphones"
        case 0x05: // Peripheral
            if (minor & 0x20) != 0 {
                return "Mouse"
            }
            if (minor & 0x10) != 0 {
                return "Keyboard"
            }
            if (minor & 0x0F) == 0x01 || (minor & 0x0F) == 0x02 {
                return "Gamepad"
            }
            return nil
        default:
            return nil
        }
    }

    private static func fetchSystemProfilerBluetooth() async -> [BluetoothPeripheralBattery]? {
        guard let data = try? await BluetoothProfilerProcess.run(timeout: .seconds(3)) else {
            return nil
        }
        return try? BluetoothBatteryParser.parseSystemProfilerBluetooth(data: data)
    }
}

private final class BluetoothProfilerProcess: @unchecked Sendable {
    private let process: Process
    private let outputPipe: Pipe
    private let lock = NSLock()
    private var timedOut = false

    private init() {
        let process = Process()
        let outputPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        process.arguments = ["-json", "SPBluetoothDataType"]
        process.standardOutput = outputPipe
        process.standardError = FileHandle.nullDevice
        self.process = process
        self.outputPipe = outputPipe
    }

    static func run(timeout: Duration) async throws -> Data {
        let runner = BluetoothProfilerProcess()
        return try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask {
                try runner.runAndCollect()
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                try Task.checkCancellation()
                runner.terminate()
                try? await Task.sleep(for: .milliseconds(200))
                runner.forceKill()
                throw CancellationError()
            }
            guard let data = try await group.next() else {
                throw CancellationError()
            }
            group.cancelAll()
            return data
        }
    }

    private func runAndCollect() throws -> Data {
        try process.run()
        try? outputPipe.fileHandleForWriting.close()
        let data = outputPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if wasTimedOut() || process.terminationStatus != 0 {
            throw CancellationError()
        }
        return data
    }

    private func terminate() {
        lock.lock()
        timedOut = true
        lock.unlock()
        if process.isRunning {
            process.terminate()
        }
    }

    private func forceKill() {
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
