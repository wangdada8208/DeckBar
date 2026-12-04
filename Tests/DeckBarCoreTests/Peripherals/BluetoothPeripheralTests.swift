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

        let merged = BluetoothBatteryParser.merge(ioKitDevices: ioKit, connectedRecords: [], profilerDevices: profiler)
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged.map(\.id), ["aabbccddeeff", "112233445566"])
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
}
