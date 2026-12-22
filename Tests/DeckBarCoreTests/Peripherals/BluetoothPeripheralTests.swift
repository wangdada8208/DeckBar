import Foundation
import XCTest
@testable import DeckBarCore

private actor StubBluetoothBackend: BluetoothBatteryBackend {
    var devices: [BluetoothPeripheralBattery]
    private(set) var requestedAudioFallbackFlags: [Bool] = []

    init(devices: [BluetoothPeripheralBattery]) {
        self.devices = devices
    }

    func collectConnectedBatteries(allowAudioFallback: Bool) async -> [BluetoothPeripheralBattery] {
        requestedAudioFallbackFlags.append(allowAudioFallback)
        return devices
    }
}

final class BluetoothPeripheralTests: XCTestCase {
    func testClassifierIdentifiesAllDeviceCategoriesByNameAndHIDUsage() {
        XCTAssertEqual(BluetoothPeripheralClassifier.classify(name: "Magic Mouse"), .mouse)
        XCTAssertEqual(BluetoothPeripheralClassifier.classify(name: "Logitech MX Master 3S"), .mouse)
        XCTAssertEqual(BluetoothPeripheralClassifier.classify(name: "Keychron K3 Pro"), .keyboard)
        XCTAssertEqual(BluetoothPeripheralClassifier.classify(name: "Magic Trackpad"), .trackpad)
        XCTAssertEqual(BluetoothPeripheralClassifier.classify(name: "AirPods Pro"), .headphones)
        XCTAssertEqual(BluetoothPeripheralClassifier.classify(name: "DualSense Wireless Controller"), .gamepad)
        XCTAssertEqual(BluetoothPeripheralClassifier.classify(name: "Xbox Wireless Controller"), .gamepad)
        XCTAssertEqual(BluetoothPeripheralClassifier.classify(name: "Custom Gadget", hidUsagePage: 0x01, hidUsage: 0x02), .mouse)
        XCTAssertEqual(BluetoothPeripheralClassifier.classify(name: "Custom Gadget", hidUsagePage: 0x01, hidUsage: 0x06), .keyboard)
        XCTAssertEqual(BluetoothPeripheralClassifier.classify(name: "Mystery Box"), .other)
    }

    func testLowBatteryThresholdExcludesChargingDevices() {
        let lowMouse = BluetoothPeripheralBattery(id: "m1", name: "Mouse", category: .mouse, batteryPercent: 20, isCharging: false)
        XCTAssertTrue(lowMouse.isLowBattery)
        XCTAssertEqual(lowMouse.semanticLevel, .low)

        let chargingLowMouse = BluetoothPeripheralBattery(id: "m2", name: "Mouse", category: .mouse, batteryPercent: 12, isCharging: true)
        XCTAssertFalse(chargingLowMouse.isLowBattery)
        XCTAssertEqual(chargingLowMouse.semanticLevel, .charging)

        let healthyKeyboard = BluetoothPeripheralBattery(id: "k1", name: "Keyboard", category: .keyboard, batteryPercent: 21, isCharging: false)
        XCTAssertFalse(healthyKeyboard.isLowBattery)
        XCTAssertEqual(healthyKeyboard.semanticLevel, .normal)

        let lowSubEarbud = BluetoothPeripheralBattery(
            id: "a1",
            name: "AirPods",
            category: .headphones,
            batteryPercent: 55,
            subBatteries: [
                BluetoothSubBattery(label: "左耳", percent: 15),
                BluetoothSubBattery(label: "右耳", percent: 80)
            ]
        )
        XCTAssertTrue(lowSubEarbud.isLowBattery)
        XCTAssertEqual(lowSubEarbud.semanticLevel, .low)
    }

    func testBatterySymbolMapping() {
        XCTAssertEqual(BluetoothPeripheralClassifier.batterySymbolName(percent: 15, isCharging: true), "bolt.fill")
        XCTAssertEqual(BluetoothPeripheralClassifier.batterySymbolName(percent: 90, isCharging: false), "battery.100")
        XCTAssertEqual(BluetoothPeripheralClassifier.batterySymbolName(percent: 60, isCharging: false), "battery.75")
        XCTAssertEqual(BluetoothPeripheralClassifier.batterySymbolName(percent: 35, isCharging: false), "battery.50")
        XCTAssertEqual(BluetoothPeripheralClassifier.batterySymbolName(percent: 15, isCharging: false), "battery.25")
        XCTAssertEqual(BluetoothPeripheralClassifier.batterySymbolName(percent: 5, isCharging: false), "battery.0")
    }

    func testSortingPlacesLowBatteryFirstThenCategoryThenUnknownLast() {
        let devices = [
            BluetoothPeripheralBattery(id: "u1", name: "Unknown Headphone", category: .headphones, batteryPercent: nil),
            BluetoothPeripheralBattery(id: "k1", name: "Zebra Keyboard", category: .keyboard, batteryPercent: 85),
            BluetoothPeripheralBattery(id: "m1", name: "Healthy Mouse", category: .mouse, batteryPercent: 75),
            BluetoothPeripheralBattery(id: "l1", name: "Low Keyboard", category: .keyboard, batteryPercent: 18),
            BluetoothPeripheralBattery(id: "l2", name: "Critical Mouse", category: .mouse, batteryPercent: 6)
        ]

        let sorted = BluetoothPeripheralClassifier.sort(devices)
        XCTAssertEqual(sorted.map(\.id), ["l2", "l1", "m1", "k1", "u1"])
    }

    func testParseIOKitHIDDevicesIgnoresInternalNonBluetoothAndReadsChargingFlag() {
        let dictionaries: [[String: Any]] = [
            [
                "Product": "Apple Internal Keyboard / Trackpad",
                "Transport": "SPI",
                "BatteryPercent": 100
            ],
            [
                "Product": "Magic Mouse",
                "Transport": "Bluetooth",
                "DeviceAddress": "AA-BB-CC-DD-EE-01",
                "BatteryPercent": 18,
                "BatteryStatusFlags": 0,
                "PrimaryUsagePage": 0x01,
                "PrimaryUsage": 0x02
            ],
            [
                "Product": "Magic Keyboard",
                "Transport": "Bluetooth Low Energy",
                "DeviceAddress": "AA-BB-CC-DD-EE-02",
                "BatteryPercent": 64,
                "BatteryStatusFlags": 1,
                "PrimaryUsagePage": 0x01,
                "PrimaryUsage": 0x06
            ]
        ]

        let parsed = BluetoothBatteryParser.parseIOKitHIDDevices(dictionaries)
        XCTAssertEqual(parsed.count, 2)
        XCTAssertEqual(parsed[0].name, "Magic Mouse")
        XCTAssertEqual(parsed[0].category, .mouse)
        XCTAssertTrue(parsed[0].isLowBattery)
        XCTAssertFalse(parsed[0].isCharging)

        XCTAssertEqual(parsed[1].name, "Magic Keyboard")
        XCTAssertEqual(parsed[1].category, .keyboard)
        XCTAssertTrue(parsed[1].isCharging)
    }

    func testParseSystemProfilerBluetoothExtractsMainAndAirPodsSubBatteries() throws {
        let json = """
        {
          "SPBluetoothDataType": [
            {
              "device_connected": [
                {
                  "AirPods Pro": {
                    "device_address": "11:22:33:44:55:66",
                    "device_minorType": "Headphones",
                    "device_batteryLevelLeft": "18%",
                    "device_batteryLevelRight": "88%",
                    "device_batteryLevelCase": "64%"
                  }
                },
                {
                  "MX Master 3S": {
                    "device_address": "AA:BB:CC:DD:EE:FF",
                    "device_minorType": "Mouse",
                    "device_batteryLevelMain": "75%"
                  }
                }
              ]
            }
          ]
        }
        """
        let parsed = try BluetoothBatteryParser.parseSystemProfilerBluetooth(data: Data(json.utf8))
        XCTAssertEqual(parsed.count, 2)

        let airpods = try XCTUnwrap(parsed.first { $0.name == "AirPods Pro" })
        XCTAssertEqual(airpods.category, .headphones)
        XCTAssertEqual(airpods.batteryPercent, 18)
        XCTAssertTrue(airpods.isLowBattery)
        XCTAssertEqual(airpods.subBatteries.map(\.label), ["左耳", "右耳", "充电盒"])
        XCTAssertEqual(airpods.subBatteries.map(\.percent), [18, 88, 64])

        let mouse = try XCTUnwrap(parsed.first { $0.name == "MX Master 3S" })
        XCTAssertEqual(mouse.category, .mouse)
        XCTAssertEqual(mouse.batteryPercent, 75)
    }

    func testMergePreservesIOKitDevicesWhenConnectedRecordsEmptyAndEnrichesSubBatteries() {
        let ioKit = [
            BluetoothPeripheralBattery(id: "aabbccddeeff", name: "MX Master", category: .mouse, batteryPercent: 80)
        ]
        let profiler = [
            BluetoothPeripheralBattery(
                id: "112233445566",
                name: "AirPods",
                category: .headphones,
                batteryPercent: 60,
                subBatteries: [BluetoothSubBattery(label: "左耳", percent: 60)]
            )
        ]

        let merged = BluetoothBatteryParser.merge(ioKitDevices: ioKit, profilerDevices: profiler)
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged.map(\.id), ["aabbccddeeff", "112233445566"])
    }

    // B-03: firmware sentinels (-1 = unknown, 255 = full-scale) and other
    // out-of-range percents must be rejected, never clamped into a fake
    // 0% (false low-battery alarm) or fake 100% (false full reading).
    func testSentinelPercentsAreRejectedNotClamped() throws {
        let dictionaries: [[String: Any]] = [
            ["Product": "Magic Mouse", "Transport": "Bluetooth", "BatteryPercent": -1],
            ["Product": "Magic Keyboard", "Transport": "Bluetooth", "BatteryPercent": 255],
            ["Product": "Magic Trackpad", "Transport": "Bluetooth", "BatteryPercent": 101],
            ["Product": "MX Master", "Transport": "Bluetooth", "BatteryPercent": 0]
        ]
        let parsed = BluetoothBatteryParser.parseIOKitHIDDevices(dictionaries)
        XCTAssertEqual(parsed.map(\.name), ["MX Master"])
        XCTAssertEqual(parsed.first?.batteryPercent, 0)

        let profilerJSON = """
        {
          "SPBluetoothDataType": [
            {
              "device_connected": [
                {
                  "AirPods": {
                    "device_batteryLevelLeft": "-1%",
                    "device_batteryLevelRight": "255%",
                    "device_batteryLevelCase": "50%"
                  }
                }
              ]
            }
          ]
        }
        """
        let profiler = try BluetoothBatteryParser.parseSystemProfilerBluetooth(data: Data(profilerJSON.utf8))
        let airpods = try XCTUnwrap(profiler.first)
        XCTAssertEqual(airpods.subBatteries.map(\.label), ["充电盒"])
        XCTAssertEqual(airpods.subBatteries.map(\.percent), [50])
        // Only the case reported a valid reading; the headline percent
        // must stay unknown rather than adopting the case value.
        XCTAssertNil(airpods.batteryPercent)
    }

    // B-07: a wired device whose serial merely contains "-" is not a
    // Bluetooth device; only an explicit Bluetooth transport/flag or a
    // strict BD_ADDR-shaped address qualifies.
    func testHIDParserRejectsWiredSerialWithDashButAcceptsBDAddrShape() {
        let dictionaries: [[String: Any]] = [
            ["Product": "USB Keyboard", "SerialNumber": "SN-1234-ABCD", "BatteryPercent": 80],
            ["Product": "BLE Mouse", "DeviceAddress": "AA:BB:CC:DD:EE:FF", "BatteryPercent": 66]
        ]
        let parsed = BluetoothBatteryParser.parseIOKitHIDDevices(dictionaries)
        XCTAssertEqual(parsed.map(\.name), ["BLE Mouse"])
        XCTAssertNotNil(parsed.first?.id.hasPrefix("aabbccddeeff"))
    }

    // P1-1: a third-party Bluetooth HID device with no `Transport` key and
    // a non-BD_ADDR serial must not silently vanish when it reports a
    // battery level and its HID usage identifies it as a mouse-class
    // peripheral. Wired USB markers (transport/name) still reject, and a
    // generic unidentifiable device stays rejected.
    func testHIDParserAcceptsTransportlessBluetoothMouseButRejectsGenericDevice() {
        let dictionaries: [[String: Any]] = [
            ["Product": "TrackBall", "SerialNumber": "SN-9X2-QP11", "BatteryPercent": 71,
             "PrimaryUsagePage": 1, "PrimaryUsage": 2],
            ["Product": "Mystery Gadget", "SerialNumber": "SN-77-ZZ", "BatteryPercent": 55]
        ]
        let parsed = BluetoothBatteryParser.parseIOKitHIDDevices(dictionaries)
        XCTAssertEqual(parsed.map(\.name), ["TrackBall"])
        XCTAssertEqual(parsed.first?.category, .mouse)
        XCTAssertEqual(parsed.first?.batteryPercent, 71)
    }

    // B-01: the profiler snapshot is fresher than the HID reading, so it
    // must win for percent and charging state. A stale HID percent (85%)
    // or a sticky isCharging=true must never mask the newer 12%.
    func testMergePrefersFresherProfilerReadingAndClearsStickyCharging() {
        let staleHID = BluetoothPeripheralBattery(
            id: "aabbccddeeff", name: "MX Master", category: .mouse,
            batteryPercent: 85, isCharging: true
        )
        let freshProfiler = BluetoothPeripheralBattery(
            id: "aabbccddeeff", name: "MX Master", category: .mouse,
            batteryPercent: 12, isCharging: false
        )
        let merged = BluetoothBatteryParser.merge(
            ioKitDevices: [staleHID], profilerDevices: [freshProfiler]
        )
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged.first?.batteryPercent, 12)
        XCTAssertEqual(merged.first?.isCharging, false)
        XCTAssertEqual(merged.first?.isLowBattery, true)
    }

    // B-02: two different physical devices that share a name must never
    // be merged on the name channel alone, whether or not addresses are
    // known. Address matches stay exact.
    func testMergeKeepsSameNamedDevicesSeparate() {
        let first = BluetoothPeripheralBattery(
            id: "111111111111", name: "MX Master 3", category: .mouse, batteryPercent: 90
        )
        let second = BluetoothPeripheralBattery(
            id: "222222222222", name: "MX Master 3", category: .mouse, batteryPercent: 30
        )
        let withAddresses = BluetoothBatteryParser.merge(
            ioKitDevices: [first, second], profilerDevices: []
        )
        XCTAssertEqual(withAddresses.count, 2)
        XCTAssertEqual(Set(withAddresses.map(\.id)), ["111111111111", "222222222222"])

        let namelessFirst = BluetoothPeripheralBattery(
            id: "hid-mx master 3", name: "MX Master 3", category: .mouse, batteryPercent: 90
        )
        let namelessSecond = BluetoothPeripheralBattery(
            id: "hid-mx master 3", name: "MX Master 3", category: .mouse, batteryPercent: 30
        )
        let withoutAddresses = BluetoothBatteryParser.merge(
            ioKitDevices: [namelessFirst, namelessSecond], profilerDevices: []
        )
        XCTAssertEqual(withoutAddresses.count, 2)
        XCTAssertEqual(Set(withoutAddresses.map(\.batteryPercent)), [90, 30])
        XCTAssertEqual(Set(withoutAddresses.map(\.id)).count, 2)
    }

    func testCoordinatorRefreshesBluetoothPeripherals() async {
        let backend = StubBluetoothBackend(devices: [
            BluetoothPeripheralBattery(id: "bt-1", name: "Magic Trackpad", category: .trackpad, batteryPercent: 92)
        ])
        let coordinator = DeckBarCoordinator(
            displayBackend: MockDisplayBackend(displays: []),
            telemetryBackend: MockTelemetryBackend(snapshot: SystemSnapshot(
                timestamp: Date(), cpuTotal: 0, cpuPerformanceCores: nil, cpuEfficiencyCores: nil,
                memoryUsedBytes: 1, memoryTotalBytes: 2, memoryPressure: .normal,
                diskFreeBytes: 1, diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0,
                cpuTempCelsius: nil, fanRpm: [], systemPowerWatts: nil, netDownBytesPerSec: 0, netUpBytesPerSec: 0
            )),
            powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
            bluetoothBatteryBackend: backend
        )

        let result = await coordinator.refreshBluetoothPeripherals(allowAudioFallback: false)
        let state = await coordinator.state
        let flags = await backend.requestedAudioFallbackFlags
        XCTAssertEqual(result.map(\.id), ["bt-1"])
        XCTAssertEqual(state.bluetoothPeripherals.map(\.id), ["bt-1"])
        XCTAssertEqual(flags, [false])
    }

    // MARK: - BluetoothAudioFallbackPolicy (pure decision, injected probes)
    // The backend probes are zero-TCC (IOKit HID + CoreAudio transport
    // types); the policy decides when the `system_profiler` subprocess
    // may run. No paired-device enumeration is ever consulted.

    private func fallbackInputs(
        hidNames: Set<String> = [],
        audioNames: Set<String> = [],
        allowFallback: Bool = true,
        lastFetchAt: Date? = nil,
        cached: [BluetoothPeripheralBattery] = [],
        now: Date = Date(timeIntervalSince1970: 1_000_000)
    ) -> BluetoothAudioFallbackPolicy.Inputs {
        BluetoothAudioFallbackPolicy.Inputs(
            hidDeviceCount: hidNames.isEmpty && cached.isEmpty ? 0 : max(hidNames.count, cached.isEmpty ? 1 : 0),
            hidNamesWithBattery: hidNames,
            bluetoothAudioNames: audioNames,
            allowAudioFallback: allowFallback,
            lastProfilerFetchAt: lastFetchAt,
            cachedProfilerDevices: cached,
            now: now
        )
    }

    func testFallbackPolicyPureHIDWithoutAudioNeverRunsProfiler() {
        let decision = BluetoothAudioFallbackPolicy.decide(inputs: fallbackInputs(
            hidNames: ["magic mouse", "magic keyboard"]
        ))
        XCTAssertFalse(decision.runProfiler)
        XCTAssertFalse(decision.useCachedProfiler)
    }

    func testFallbackPolicyBluetoothAudioWithoutHIDBatteryRunsProfiler() {
        // AirPods connected (CoreAudio) but HID reported no battery for them.
        let decision = BluetoothAudioFallbackPolicy.decide(inputs: fallbackInputs(
            hidNames: ["magic mouse"],
            audioNames: ["airpods pro"]
        ))
        XCTAssertTrue(decision.runProfiler)
    }

    func testFallbackPolicyAudioAlreadyCoveredByHIDSkipsProfiler() {
        let decision = BluetoothAudioFallbackPolicy.decide(inputs: fallbackInputs(
            hidNames: ["airpods pro"],
            audioNames: ["airpods pro"]
        ))
        XCTAssertFalse(decision.runProfiler)
    }

    func testFallbackPolicyCooldownServesFreshCacheWithoutRefetch() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let cachedDevice = BluetoothPeripheralBattery(
            id: "112233445566", name: "AirPods Pro", category: .headphones, batteryPercent: 40
        )
        let decision = BluetoothAudioFallbackPolicy.decide(inputs: fallbackInputs(
            audioNames: ["airpods pro"],
            lastFetchAt: now.addingTimeInterval(-10),
            cached: [cachedDevice],
            now: now
        ))
        XCTAssertFalse(decision.runProfiler)
        XCTAssertTrue(decision.useCachedProfiler)
    }

    func testFallbackPolicyDisallowedFallbackNeverLeaksCache() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let cachedDevice = BluetoothPeripheralBattery(
            id: "112233445566", name: "AirPods Pro", category: .headphones, batteryPercent: 40
        )
        let decision = BluetoothAudioFallbackPolicy.decide(inputs: fallbackInputs(
            audioNames: ["airpods pro"],
            allowFallback: false,
            lastFetchAt: now.addingTimeInterval(-10),
            cached: [cachedDevice],
            now: now
        ))
        XCTAssertFalse(decision.runProfiler)
        XCTAssertFalse(decision.useCachedProfiler)
    }
}

extension BluetoothPeripheralTests {
    func testConnectedDevicesWithoutBatterySurviveBothProfilerLayouts() throws {
        let json = """
        {"SPBluetoothDataType":[
          {"device_connected":[{"X12":{"device_minorType":"Headset"}},{"Unknown":{}}],
           "device_not_connected":[{"Offline":{}}]},
          {"devices_connected":[{"_name":"K5","device_minorClassOfDevice":"Keyboard"}]}
        ]}
        """
        let devices = try BluetoothBatteryParser.parseSystemProfilerBluetooth(data: Data(json.utf8))
        XCTAssertEqual(devices.count, 3)
        XCTAssertTrue(devices.allSatisfy { $0.isConnected && $0.batteryPercent == nil })
        XCTAssertEqual(devices.first { $0.name == "X12" }?.category, .headphones)
        XCTAssertEqual(devices.first { $0.name == "K5" }?.category, .keyboard)
    }

    func testAudioFallbackAddsOnlyMissingNamesAndKeepsBattery() {
        let existing = BluetoothPeripheralBattery(id: "1", name: "Bose", category: .headphones, batteryPercent: 72)
        let devices = BluetoothBatteryParser.addingAudioDevices(["BOSE", "Sony", "sony"], to: [existing])
        XCTAssertEqual(devices.count, 2)
        XCTAssertTrue(devices.contains(existing))
        XCTAssertTrue(devices.contains { $0.name == "Sony" && $0.category == .headphones && $0.isConnected && $0.batteryPercent == nil })
    }

    func testFirstEmptyScanAndManualRefreshDuringCooldown() {
        XCTAssertTrue(BluetoothAudioFallbackPolicy.decide(inputs: fallbackInputs()).runProfiler)
        var inputs = fallbackInputs(hidNames: ["mouse"], lastFetchAt: Date(timeIntervalSince1970: 999999))
        XCTAssertFalse(BluetoothAudioFallbackPolicy.decide(inputs: inputs).runProfiler)
        XCTAssertTrue(BluetoothAudioFallbackPolicy.decide(inputs: inputs, force: true).runProfiler)
        inputs.allowAudioFallback = false
        XCTAssertFalse(BluetoothAudioFallbackPolicy.decide(inputs: inputs, force: true).runProfiler)
    }

    func testBluetoothHIDTransportsAndUSBPrecedence() {
        let devices = BluetoothBatteryParser.parseIOKitHIDDevices([
            ["Transport": "Bluetooth", "Product": "A"],
            ["Transport": "BluetoothLowEnergy", "Product": "B"],
            ["Transport": "Bluetooth LE", "Product": "C"],
            ["BluetoothDevice": true, "Product": "D"],
            ["Transport": "USB", "Product": "E", "SerialNumber": "001122334455", "BatteryPercent": 74]
        ])
        XCTAssertEqual(devices.map(\.name).sorted(), ["A", "B", "C", "D"])
    }

    func testHIDParserExactKeyPrecedenceAndNormalizedFallback() throws {
        let devices = BluetoothBatteryParser.parseIOKitHIDDevices([
            [
                "TRANSPORT": "USB",
                "Transport": "Bluetooth",
                "PRODUCT": "Wrong Name",
                "Product": "Exact Mouse",
                "BATTERY_PERCENT": 99,
                "BatteryPercent": 42,
                "DeviceAddress": "AA:BB:CC:DD:EE:11"
            ],
            [
                "TRANSPORT-TYPE": "ignored",
                "T-R-A-N-S-P-O-R-T": "Bluetooth Low Energy",
                "P-R-O-D-U-C-T": "Normalized Keyboard",
                "BATTERY-PERCENT": 77,
                "IS-CHARGING": "true",
                "DEVICE-ADDRESS": "AA:BB:CC:DD:EE:22"
            ]
        ])

        XCTAssertEqual(devices.count, 2)
        let exact = try XCTUnwrap(devices.first { $0.name == "Exact Mouse" })
        XCTAssertEqual(exact.batteryPercent, 42)
        XCTAssertEqual(exact.id, "aabbccddee11")

        let normalized = try XCTUnwrap(devices.first { $0.name == "Normalized Keyboard" })
        XCTAssertEqual(normalized.batteryPercent, 77)
        XCTAssertTrue(normalized.isCharging)
        XCTAssertEqual(normalized.id, "aabbccddee22")
    }

    func testHIDParserPreservesExplicitBluetoothOnUnexpectedNonUSBTransportAndRejectsUSBOverride() {
        let devices = BluetoothBatteryParser.parseIOKitHIDDevices([
            [
                "Transport": "SPI",
                "BluetoothDevice": true,
                "Product": "Bridge Bluetooth Mouse",
                "BatteryPercent": 58
            ],
            [
                "Transport": "USB",
                "BluetoothDevice": true,
                "Product": "Wired USB Mouse",
                "BatteryPercent": 90
            ],
            [
                "Transport": "I2C",
                "Product": "Internal Touchbar",
                "BatteryPercent": 100
            ],
            [
                "Product": "Transportless Sentinel Mouse",
                "PrimaryUsagePage": 0x01,
                "PrimaryUsage": 0x02,
                "BatteryPercent": 255
            ],
            [
                "Product": "Transportless Keyboard",
                "PrimaryUsagePage": 0x01,
                "PrimaryUsage": 0x06,
                "BatteryPercent": 84
            ]
        ])

        XCTAssertEqual(devices.map(\.name), ["Bridge Bluetooth Mouse", "Transportless Keyboard"])
        XCTAssertEqual(devices.first { $0.name == "Bridge Bluetooth Mouse" }?.batteryPercent, 58)
        XCTAssertEqual(devices.first { $0.name == "Transportless Keyboard" }?.category, .keyboard)
    }
}
