import Foundation

/// Pure decision logic for the `system_profiler` Bluetooth fallback.
public enum BluetoothAudioFallbackPolicy {
    public struct Decision: Equatable, Sendable {
        /// Whether a fresh `system_profiler` run is warranted right now.
        public var runProfiler: Bool
        /// Whether previously cached profiler devices may be merged.
        public var useCachedProfiler: Bool

        public init(runProfiler: Bool, useCachedProfiler: Bool) {
            self.runProfiler = runProfiler
            self.useCachedProfiler = useCachedProfiler
        }
    }

    /// Snapshots of everything the decision depends on, gathered by the
    /// backend's TCC-free probes (IOKit HID + CoreAudio transport types).
    public struct Inputs: Equatable, Sendable {
        public var hidDeviceCount: Int
        /// Names (lowercased) of HID devices that reported a battery.
        public var hidNamesWithBattery: Set<String>
        /// Names (lowercased) of connected Bluetooth audio devices seen
        /// through CoreAudio (`kAudioDevicePropertyTransportType`).
        public var bluetoothAudioNames: Set<String>
        public var allowAudioFallback: Bool
        public var lastProfilerFetchAt: Date?
        public var cachedProfilerDevices: [BluetoothPeripheralBattery]
        public var now: Date

        public init(
            hidDeviceCount: Int,
            hidNamesWithBattery: Set<String>,
            bluetoothAudioNames: Set<String>,
            allowAudioFallback: Bool,
            lastProfilerFetchAt: Date?,
            cachedProfilerDevices: [BluetoothPeripheralBattery],
            now: Date
        ) {
            self.hidDeviceCount = hidDeviceCount
            self.hidNamesWithBattery = hidNamesWithBattery
            self.bluetoothAudioNames = bluetoothAudioNames
            self.allowAudioFallback = allowAudioFallback
            self.lastProfilerFetchAt = lastProfilerFetchAt
            self.cachedProfilerDevices = cachedProfilerDevices
            self.now = now
        }
    }

    public static let cooldownSeconds: TimeInterval = 45
    public static let cacheLifetimeSeconds: TimeInterval = 120

    public static func decide(inputs: Inputs, force: Bool = false) -> Decision {
        let cacheAge = inputs.lastProfilerFetchAt.map { inputs.now.timeIntervalSince($0) }
        let cacheIsFresh = cacheAge.map { $0 < cacheLifetimeSeconds } ?? false
        let cooldownElapsed = cacheAge.map { $0 >= cooldownSeconds } ?? true

        let audioWithoutBattery = inputs.bluetoothAudioNames.contains { !inputs.hidNamesWithBattery.contains($0) }
        let needsFallback = audioWithoutBattery || inputs.hidDeviceCount == 0

        // When fallback is disallowed the caller must not see stale
        // cached devices either (the old backend leaked them through).
        let useCached = inputs.allowAudioFallback && cacheIsFresh && !inputs.cachedProfilerDevices.isEmpty

        return Decision(
            runProfiler: inputs.allowAudioFallback && (force || (needsFallback && cooldownElapsed)),
            useCachedProfiler: useCached
        )
    }
}
