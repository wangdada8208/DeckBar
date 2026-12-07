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
        MacIORegistry.properties(matchingServiceClass: serviceClass)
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
        guard let result = try? await MacCommandRunner.run(
            executablePath: "/usr/sbin/system_profiler",
            arguments: ["-json", "SPBluetoothDataType"],
            timeout: .seconds(3),
            captureStandardError: false
        ), result.terminationStatus == 0 else { return nil }
        return try? BluetoothBatteryParser.parseSystemProfilerBluetooth(data: result.stdout)
    }
}

#endif
