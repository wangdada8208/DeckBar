#if os(macOS)
import CoreAudio
import CoreFoundation
import Darwin
import DeckBarCore
import Foundation
import IOKit

/// Bluetooth battery collection with **zero in-process Bluetooth TCC**.
///
/// Enumerating paired Bluetooth devices used to be called unconditionally
/// here. That enumeration maps to `kTCCServiceBluetoothAlways`,
/// so merely opening the peripherals tab prompted for Bluetooth
/// permission; because release builds are ad-hoc signed, the CDHash
/// changes every build and macOS treated each update as a new app,
/// re-prompting on every update. That call (and the framework import)
/// is gone for good.
///
/// Data sources, all TCC-free:
/// - IOKit HID registry properties (Apple HID peripherals report
///   `BatteryPercent` there), read without opening device sessions.
/// - CoreAudio HAL transport types to notice connected Bluetooth audio
///   devices (AirPods etc.), which HID cannot report battery for.
/// - `system_profiler SPBluetoothDataType` subprocess, run sparingly
///   (45s cooldown / 120s cache) only when `BluetoothAudioFallbackPolicy`
///   says a Bluetooth audio device lacks a battery reading.
public actor MacBluetoothBatteryBackend: BluetoothBatteryBackend {
    private var lastProfilerFetchAt: Date?
    private var cachedProfilerDevices: [BluetoothPeripheralBattery] = []

    public init() {}

    public func collectConnectedBatteries(allowAudioFallback: Bool) async -> [BluetoothPeripheralBattery] {
        let ioKitDevices = Self.collectIOKitHIDDevices()
        let audioNames = Self.connectedBluetoothAudioNames()

        let decision = BluetoothAudioFallbackPolicy.decide(inputs: .init(
            hidDeviceCount: ioKitDevices.count,
            hidNamesWithBattery: Set(ioKitDevices.map { $0.name.lowercased() }),
            bluetoothAudioNames: audioNames,
            allowAudioFallback: allowAudioFallback,
            lastProfilerFetchAt: lastProfilerFetchAt,
            cachedProfilerDevices: cachedProfilerDevices,
            now: Date()
        ))

        var profilerDevices: [BluetoothPeripheralBattery] = []
        if decision.runProfiler {
            if let fetched = await Self.fetchSystemProfilerBluetooth() {
                cachedProfilerDevices = fetched
            }
            // Stamp attempts as well as successes (B-05): a failing
            // `system_profiler` must not be respawned on every poll.
            lastProfilerFetchAt = Date()
            profilerDevices = cachedProfilerDevices
        } else if decision.useCachedProfiler {
            profilerDevices = cachedProfilerDevices
        }

        return BluetoothBatteryParser.merge(
            ioKitDevices: ioKitDevices,
            connectedRecords: [],
            profilerDevices: profilerDevices
        )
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

    /// Names of currently connected Bluetooth audio devices, detected
    /// purely through CoreAudio HAL property reads. Reading
    /// `kAudioDevicePropertyTransportType` never triggers Bluetooth TCC.
    private static func connectedBluetoothAudioNames() -> Set<String> {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size
        ) == noErr, size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.stride
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceIDs
        ) == noErr else {
            return []
        }

        var names = Set<String>()
        for deviceID in deviceIDs.prefix(count) where isAlive(deviceID) {
            guard let transport = transportType(of: deviceID),
                  transport == kAudioDeviceTransportTypeBluetooth
                    || transport == kAudioDeviceTransportTypeBluetoothLE,
                  let name = deviceName(of: deviceID), !name.isEmpty else {
                continue
            }
            names.insert(name.lowercased())
        }
        return names
    }

    private static func isAlive(_ deviceID: AudioDeviceID) -> Bool {
        propertyValue(deviceID, selector: kAudioDevicePropertyDeviceIsAlive, initial: UInt32(0)) == 1
    }

    private static func transportType(of deviceID: AudioDeviceID) -> UInt32? {
        propertyValue(deviceID, selector: kAudioDevicePropertyTransportType, initial: UInt32(0))
    }

    private static func deviceName(of deviceID: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: name))
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &name) == noErr,
              let retained = name?.takeRetainedValue() else {
            return nil
        }
        return retained as String
    }

    private static func propertyValue<T>(_ objectID: AudioObjectID, selector: AudioObjectPropertySelector, initial: T) -> T? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value) == noErr else {
            return nil
        }
        return value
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
