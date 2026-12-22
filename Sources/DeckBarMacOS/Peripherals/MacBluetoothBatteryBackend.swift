#if os(macOS)
import DeckBarCore
import Foundation

public actor MacBluetoothBatteryBackend: BluetoothBatteryBackend {
    private var lastProfilerFetchAt: Date?
    private var cachedProfilerDevices: [BluetoothPeripheralBattery] = []

    public init() {}

    public func collectConnectedBatteries(allowAudioFallback: Bool) async -> [BluetoothPeripheralBattery] {
        await collectConnectedBatteries(allowAudioFallback: allowAudioFallback, force: false)
    }

    public func collectConnectedBatteries(allowAudioFallback: Bool, force: Bool) async -> [BluetoothPeripheralBattery] {
        let ioKitDevices = Self.collectIOKitHIDDevices()
        let audioNames = Set(AirPodsAudioHardware.audioDevices(bluetoothOnly: true).map { $0.name.lowercased() })

        let decision = BluetoothAudioFallbackPolicy.decide(
            inputs: .init(
                hidDeviceCount: ioKitDevices.count(where: \.hasValidBatteryReading),
                hidNamesWithBattery: Set(ioKitDevices.filter(\.hasValidBatteryReading).map { $0.name.lowercased() }),
                bluetoothAudioNames: audioNames,
                allowAudioFallback: allowAudioFallback,
                lastProfilerFetchAt: lastProfilerFetchAt,
                cachedProfilerDevices: cachedProfilerDevices,
                now: Date()
            ), force: force)

        var profilerDevices: [BluetoothPeripheralBattery] = []
        if decision.runProfiler {
            cachedProfilerDevices = await Self.fetchSystemProfilerBluetooth() ?? []
            // Stamp attempts as well as successes (B-05): a failing
            // `system_profiler` must not be respawned on every poll.
            lastProfilerFetchAt = Date()
            profilerDevices = cachedProfilerDevices
        } else if decision.useCachedProfiler {
            profilerDevices = cachedProfilerDevices
        }

        return BluetoothBatteryParser.merge(
            ioKitDevices: ioKitDevices,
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

    private static func fetchSystemProfilerBluetooth() async -> [BluetoothPeripheralBattery]? {
        guard
            let result = try? await MacCommandRunner.run(
                executablePath: "/usr/sbin/system_profiler",
                arguments: ["-json", "SPBluetoothDataType"],
                timeout: .seconds(6),
                captureStandardError: false
            ), result.terminationStatus == 0
        else { return nil }
        return try? BluetoothBatteryParser.parseSystemProfilerBluetooth(data: result.stdout)
    }
}

#endif
