import XCTest

@testable import DeckBarCore

final class UsbCRealHardwareTests: XCTestCase {
    func testMacBookAirM1ChargingProducesExactlyTwoPortsWithActivePDChargerOnPort1() throws {
        let systemProfilerJSON = """
            {
              "SPPowerDataType": [
                {
                  "_name": "sppower_ac_charger_information",
                  "sppower_ac_charger_family": "0xe000400a",
                  "sppower_ac_charger_ID": "0x0000",
                  "sppower_ac_charger_watts": "30",
                  "sppower_battery_charger_connected": "TRUE",
                  "sppower_battery_is_charging": "TRUE"
                }
              ],
              "SPThunderboltDataType": [
                {
                  "_name": "thunderboltusb4_bus_1",
                  "device_name_key": "MacBook Air",
                  "receptacle_1_tag": {
                    "current_speed_key": "Up to 40 Gb/s",
                    "link_status_key": "0x100",
                    "receptacle_id_key": "2",
                    "receptacle_status_key": "receptacle_no_devices_connected"
                  }
                },
                {
                  "_name": "thunderboltusb4_bus_0",
                  "device_name_key": "MacBook Air",
                  "receptacle_1_tag": {
                    "current_speed_key": "Up to 40 Gb/s",
                    "link_status_key": "0x100",
                    "receptacle_id_key": "1",
                    "receptacle_status_key": "receptacle_no_devices_connected"
                  }
                }
              ],
              "SPUSBDataType": []
            }
            """

        // Sanitized real IORegistry structure from MacBookAir10,1 (Apple M1, macOS 27.3).
        // No serial numbers, UUIDs, UDIDs, or personal identifiers.
        let ioRegistryObjects: [[String: Any]] = [
            [
                "IOServiceClass": "IOPort",
                "IOObjectClass": "AppleTCControllerType10",
                "IORegistryEntryName": "Port-USB-C@1",
                "PortDescription": "Port-USB-C@1",
                "PortTypeDescription": "USB-C",
                "BuiltIn": true,
                "PortNumber": 1,
                "ConnectionActive": true,
                "FeaturesEnabled": ["TRM", "Power In"],
                "TransportsActive": ["CC"],
                "IORegistryEntryChildren": [
                    [
                        "IOObjectClass": "IOPortTransportStateCC",
                        "IORegistryEntryName": "CC",
                        "TransportTypeDescription": "CC",
                        "ParentPortNumber": 1,
                        "Active": true,
                        "Vendor ID (SOP)": 11009,
                        "Metadata": ["Vendor ID (SOP)": 11009]
                    ],
                    [
                        "IOObjectClass": "IOPortFeaturePowerIn",
                        "IORegistryEntryName": "Power In",
                        "FeatureTypeDescription": "Power In",
                        "Active": false
                    ]
                ]
            ],
            [
                "IOServiceClass": "IOPort",
                "IOObjectClass": "AppleTCControllerType10",
                "IORegistryEntryName": "Port-USB-C@2",
                "PortDescription": "Port-USB-C@2",
                "PortTypeDescription": "USB-C",
                "BuiltIn": true,
                "PortNumber": 2,
                "ConnectionActive": false,
                "FeaturesEnabled": ["TRM", "Power In"],
                "TransportsActive": [],
                "IORegistryEntryChildren": [
                    [
                        "IOObjectClass": "IOPortTransportStateCC",
                        "IORegistryEntryName": "CC",
                        "TransportTypeDescription": "CC",
                        "ParentPortNumber": 2,
                        "Active": false
                    ]
                ]
            ],
            [
                "IOServiceClass": "AppleT8103TypeCPhy",
                // Real IORegistryEntryGetName omits "@0"/"@1" and exposes zero-based AppleTypeCPhyID.
                "IORegistryEntryName": "AppleT8103TypeCPhy",
                "AppleTypeCPhyID": 0
            ],
            [
                "IOServiceClass": "AppleT8103TypeCPhy",
                "IORegistryEntryName": "AppleT8103TypeCPhy",
                "AppleTypeCPhyID": 1
            ],
            // All 14 real IOThunderboltPort nodes (7 per controller × 2 controllers)
            [
                "IOServiceClass": "IOThunderboltPort",
                "IORegistryEntryName": "IOThunderboltPort@7",
                "Description": "Thunderbolt Native Host Interface Adapter",
                "Port Number": 7,
                "Adapter Type": 2
            ],
            [
                "IOServiceClass": "IOThunderboltPort",
                "IORegistryEntryName": "IOThunderboltPort@1",
                "Description": "Thunderbolt Port",
                "Port Number": 1,
                "Socket ID": "1",
                "Lane": 1,
                "Adapter Type": 1
            ],
            [
                "IOServiceClass": "IOThunderboltPort",
                "IORegistryEntryName": "IOThunderboltPort@2",
                "Description": "Thunderbolt Port",
                "Port Number": 2,
                "Socket ID": "1",
                "Lane": 2,
                "Adapter Type": 1
            ],
            [
                "IOServiceClass": "IOThunderboltPort",
                "IORegistryEntryName": "IOThunderboltPort@3",
                "Description": "PCIe Adapter",
                "Port Number": 3,
                "Adapter Type": 1_048_833
            ],
            [
                "IOServiceClass": "IOThunderboltPort",
                "IORegistryEntryName": "IOThunderboltPort@4",
                "Description": "USB Adapter",
                "Port Number": 4,
                "Adapter Type": 2_097_409
            ],
            [
                "IOServiceClass": "IOThunderboltPort",
                "IORegistryEntryName": "IOThunderboltPort@5",
                "Description": "DP or HDMI Adapter",
                "Port Number": 5,
                "Adapter Type": 917761
            ],
            [
                "IOServiceClass": "IOThunderboltPort",
                "IORegistryEntryName": "IOThunderboltPort@6",
                "Description": "DP or HDMI Adapter",
                "Port Number": 6,
                "Adapter Type": 917761
            ],
            [
                "IOServiceClass": "IOThunderboltPort",
                "IORegistryEntryName": "IOThunderboltPort@7",
                "Description": "Thunderbolt Native Host Interface Adapter",
                "Port Number": 7,
                "Adapter Type": 2
            ],
            [
                "IOServiceClass": "IOThunderboltPort",
                "IORegistryEntryName": "IOThunderboltPort@1",
                "Description": "Thunderbolt Port",
                "Port Number": 1,
                "Socket ID": "2",
                "Lane": 1,
                "Adapter Type": 1
            ],
            [
                "IOServiceClass": "IOThunderboltPort",
                "IORegistryEntryName": "IOThunderboltPort@2",
                "Description": "Thunderbolt Port",
                "Port Number": 2,
                "Socket ID": "2",
                "Lane": 2,
                "Adapter Type": 1
            ],
            [
                "IOServiceClass": "IOThunderboltPort",
                "IORegistryEntryName": "IOThunderboltPort@3",
                "Description": "PCIe Adapter",
                "Port Number": 3,
                "Adapter Type": 1_048_833
            ],
            [
                "IOServiceClass": "IOThunderboltPort",
                "IORegistryEntryName": "IOThunderboltPort@4",
                "Description": "USB Adapter",
                "Port Number": 4,
                "Adapter Type": 2_097_409
            ],
            [
                "IOServiceClass": "IOThunderboltPort",
                "IORegistryEntryName": "IOThunderboltPort@5",
                "Description": "DP or HDMI Adapter",
                "Port Number": 5,
                "Adapter Type": 917761
            ],
            [
                "IOServiceClass": "IOThunderboltPort",
                "IORegistryEntryName": "IOThunderboltPort@6",
                "Description": "DP or HDMI Adapter",
                "Port Number": 6,
                "Adapter Type": 917761
            ],
            sanitizedSmartBatteryCharging()
        ]

        let spInput = try UsbCSystemProfilerParser.parse(data: Data(systemProfilerJSON.utf8))
        let ioInput = UsbCIORegistryParser.parseProperties(ioRegistryObjects)
        let statuses = UsbCInspectorService.makePortStatuses(from: spInput + ioInput)

        XCTAssertEqual(statuses.map(\.id), ["port-1", "port-2"])

        let port1 = statuses[0]
        XCTAssertEqual(port1.portKind, .usbC)
        XCTAssertEqual(port1.connectedDeviceName, "USB-C 电源适配器")
        XCTAssertEqual(port1.linkProtocol, "USB PD 充电")
        XCTAssertTrue(port1.isPowerDeliveryActive)
        XCTAssertEqual(port1.pdPowerWatts, 30)
        XCTAssertEqual(port1.pdVoltageVolts, 12)
        XCTAssertEqual(port1.pdCurrentAmps, 2.5)
        XCTAssertEqual(port1.realTimePowerWatts ?? .nan, 25.932, accuracy: 0.001)
        XCTAssertNil(port1.negotiatedSpeedMbps)
        XCTAssertNil(port1.bottleneckWarning)

        let port2 = statuses[1]
        XCTAssertEqual(port2.portKind, .usbC)
        XCTAssertNil(port2.connectedDeviceName)
        XCTAssertEqual(port2.linkProtocol, "未连接")
        XCTAssertFalse(port2.isPowerDeliveryActive)
        XCTAssertNil(port2.pdPowerWatts)
        XCTAssertNil(port2.realTimePowerWatts)
    }

    func testMagSafe3ChargingDistinguishesMagSafeFromTwoIdleUSBCPorts() {
        let ioObjects: [[String: Any]] = [
            [
                "IOServiceClass": "IOPort",
                "IORegistryEntryName": "Port-USB-C@1",
                "PortDescription": "Port-USB-C@1",
                "PortTypeDescription": "USB-C",
                "BuiltIn": true,
                "PortNumber": 1,
                "ConnectionActive": false,
                "FeaturesEnabled": ["TRM", "Power In"]
            ],
            [
                "IOServiceClass": "IOPort",
                "IORegistryEntryName": "Port-USB-C@2",
                "PortDescription": "Port-USB-C@2",
                "PortTypeDescription": "USB-C",
                "BuiltIn": true,
                "PortNumber": 2,
                "ConnectionActive": false,
                "FeaturesEnabled": ["TRM", "Power In"]
            ],
            [
                "IOServiceClass": "IOPort",
                "IORegistryEntryName": "Port-MagSafe 3@1",
                "PortDescription": "Port-MagSafe 3@1",
                "PortTypeDescription": "MagSafe 3",
                "BuiltIn": true,
                "PortNumber": 1,
                "ConnectionActive": true,
                "FeaturesEnabled": ["Power In"]
            ],
            [
                "IOServiceClass": "AppleSmartBattery",
                "ExternalConnected": true,
                "AdapterDetails": [
                    "Watts": 67,
                    "AdapterVoltage": 20_000,
                    "Current": 3_350,
                    "IsWireless": false
                ],
                "PowerTelemetryData": [
                    "SystemPowerIn": 61_500,
                    "SystemLoad": 14_200,
                    "BatteryPower": 47_300
                ]
            ]
        ]

        let input = UsbCIORegistryParser.parseProperties(ioObjects)
        let statuses = UsbCInspectorService.makePortStatuses(from: input)

        XCTAssertEqual(statuses.map(\.id), ["port-1", "port-2", "magsafe-1"])
        XCTAssertEqual(statuses[0].linkProtocol, "未连接")
        XCTAssertEqual(statuses[1].linkProtocol, "未连接")
        XCTAssertEqual(statuses[2].portKind, .magSafe)
        XCTAssertEqual(statuses[2].linkProtocol, "MagSafe 充电")
        XCTAssertEqual(statuses[2].connectedDeviceName, "MagSafe 3 电源适配器")
        XCTAssertEqual(statuses[2].pdPowerWatts, 67)
        XCTAssertEqual(statuses[2].pdVoltageVolts, 20)
        XCTAssertEqual(statuses[2].pdCurrentAmps, 3.35)
        XCTAssertTrue(statuses[2].isPowerDeliveryActive)
        XCTAssertEqual(statuses[2].realTimePowerWatts ?? .nan, 61.5, accuracy: 0.001)
    }

    func testDisconnectedChargerDoesNotReportChargingOnBattery() throws {
        let json = """
            {
              "SPPowerDataType": [
                {
                  "_name": "sppower_ac_charger_information",
                  "sppower_ac_charger_watts": "30",
                  "sppower_battery_charger_connected": "FALSE",
                  "sppower_battery_is_charging": "FALSE"
                }
              ]
            }
            """
        let spInput = try UsbCSystemProfilerParser.parse(data: Data(json.utf8))
        XCTAssertTrue(spInput.powerAdapters.isEmpty)

        let ioInput = UsbCIORegistryParser.parseProperties([
            [
                "IOServiceClass": "AppleSmartBattery",
                "ExternalConnected": false,
                "AdapterDetails": ["Watts": 30, "AdapterVoltage": 12_000, "Current": 2_500]
            ]
        ])
        XCTAssertTrue(ioInput.powerAdapters.isEmpty)
    }

    func testSmartBatteryTelemetryParserReadsLiveChargingPowerAndTimeToFull() {
        let battery = SmartBatteryTelemetryParser.parse(
            smartBattery: sanitizedSmartBatteryCharging(),
            isOnACPower: true,
            percentage: BatteryPercentage(clamping: 16),
            isCharging: true
        )

        XCTAssertEqual(battery.percentage?.value, 16)
        XCTAssertTrue(battery.isCharging)
        XCTAssertTrue(battery.isOnACPower)
        XCTAssertFalse(battery.isFullyCharged)
        XCTAssertEqual(battery.systemLoadWatts ?? .nan, 9.577, accuracy: 0.001)
        XCTAssertEqual(battery.inputPowerWatts ?? .nan, 25.932, accuracy: 0.001)
        XCTAssertEqual(battery.powerWatts ?? .nan, 16.355475, accuracy: 0.001)
        XCTAssertEqual(battery.adapterWatts, 30)
        XCTAssertEqual(battery.adapterVoltageVolts, 12)
        XCTAssertEqual(battery.adapterCurrentAmps, 2.5)
        XCTAssertEqual(battery.timeToFullMinutes, 185)
        XCTAssertNil(battery.timeToEmptyMinutes)
        XCTAssertEqual(BatteryFormatting.timeEstimateSummary(for: battery), "约 3 小时 5 分钟充满")
        XCTAssertEqual(BatteryFormatting.adapterSpecSummary(for: battery), "30 W · 12V 2.5A")
    }

    func testSmartBatteryTelemetryParserRejectsSentinelsAndFormatsDischargingAndFull() {
        let calculating = SmartBatteryTelemetryParser.parse(
            smartBattery: [
                "AvgTimeToFull": 65_535,
                "TimeRemaining": 65_535,
                "AvgTimeToEmpty": 65_535,
                "PowerTelemetryData": ["SystemLoad": 6_420]
            ],
            isOnACPower: true,
            percentage: BatteryPercentage(clamping: 40),
            isCharging: true
        )
        XCTAssertNil(calculating.timeToFullMinutes)
        XCTAssertEqual(calculating.systemLoadWatts ?? .nan, 6.42, accuracy: 0.001)
        XCTAssertEqual(BatteryFormatting.timeEstimateSummary(for: calculating), "正在计算充满时间")

        let discharging = SmartBatteryTelemetryParser.parse(
            smartBattery: [
                "AvgTimeToEmpty": 320,
                "AvgTimeToFull": 65_535,
                "InstantAmperage": -850,
                "Voltage": 11_400
            ],
            isOnACPower: false,
            percentage: BatteryPercentage(clamping: 72),
            isCharging: false
        )
        XCTAssertEqual(discharging.timeToEmptyMinutes, 320)
        XCTAssertNil(discharging.timeToFullMinutes)
        XCTAssertEqual(BatteryFormatting.timeEstimateSummary(for: discharging), "预计可用 5 小时 20 分钟")

        let full = SmartBatteryTelemetryParser.parse(
            smartBattery: ["FullyCharged": true],
            isOnACPower: true,
            percentage: BatteryPercentage(clamping: 100),
            isCharging: false
        )
        XCTAssertTrue(full.isFullyCharged)
        XCTAssertEqual(BatteryFormatting.timeEstimateSummary(for: full), "已充满")
    }

    func testBatteryDurationChineseFormatting() {
        XCTAssertEqual(BatteryFormatting.durationChinese(minutes: 0), "即将充满")
        XCTAssertEqual(BatteryFormatting.durationChinese(minutes: 45), "45 分钟")
        XCTAssertEqual(BatteryFormatting.durationChinese(minutes: 120), "2 小时")
        XCTAssertEqual(BatteryFormatting.durationChinese(minutes: 185), "3 小时 5 分钟")
    }

    private func sanitizedSmartBatteryCharging() -> [String: Any] {
        [
            "IOServiceClass": "AppleSmartBattery",
            "ExternalConnected": true,
            "IsCharging": true,
            "FullyCharged": false,
            "CurrentCapacity": 16,
            "AppleRawMaxCapacity": 3_644,
            "DesignCapacity": 4_382,
            "Voltage": 11_575,
            "InstantAmperage": 1_413,
            "Amperage": 1_413,
            "AvgTimeToFull": 185,
            "TimeRemaining": 185,
            "AvgTimeToEmpty": 65_535,
            "AdapterDetails": [
                "IsWireless": false,
                "AdapterID": 0,
                "AdapterVoltage": 12_000,
                "Watts": 30,
                "Current": 2_500
            ],
            "PowerDistribution": [
                "IPDInputPower": 27_600,
                "IPDInputCurrent": 2_300,
                "IPDInputVoltage": 12_000
            ],
            "PowerTelemetryData": [
                "SystemLoad": 9_577,
                "SystemPowerIn": 25_932,
                "BatteryPower": 16_355,
                "SystemVoltageIn": 11_528,
                "SystemCurrentIn": 2_249
            ],
            "PortControllerInfo": [
                [
                    "PortControllerMaxPower": 30_000,
                    "PortControllerPDst": 5,
                    "PortControllerNPDOs": 3,
                    "PortControllerFetStatus": 140,
                    "PortControllerAttachCount": 1,
                    "PortControllerDetachCount": 0
                ],
                [
                    "PortControllerMaxPower": 0,
                    "PortControllerPDst": 0,
                    "PortControllerNPDOs": 0,
                    "PortControllerFetStatus": 0,
                    "PortControllerAttachCount": 0,
                    "PortControllerDetachCount": 0
                ]
            ],
            "FedDetails": [
                [
                    "FedPdSpecRevision": 2,
                    "FedVendorID": 11009
                ],
                [
                    "FedPdSpecRevision": 0,
                    "FedVendorID": 0
                ]
            ]
        ]
    }
}
