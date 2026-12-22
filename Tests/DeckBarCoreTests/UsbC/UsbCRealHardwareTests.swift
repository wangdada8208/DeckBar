import XCTest
@testable import DeckBarCore

final class UsbCRealHardwareTests: XCTestCase {
    func testMacBookAirM1ExternalMonitorWithUSBHubAndPDReverseCharging() throws {
        let systemProfilerJSON = """
        {
          "SPDisplaysDataType": [
            {
              "_name": "kHW_AppleM1Item",
              "spdisplays_ndrvs": [
                {
                  "_name": "T2755U",
                  "_spdisplays_display-product-id": "2724",
                  "_spdisplays_display-vendor-id": "2163",
                  "_spdisplays_pixels": "5120 x 2880",
                  "_spdisplays_resolution": "2560 x 1440 @ 75.00Hz",
                  "spdisplays_online": "spdisplays_yes"
                },
                {
                  "_name": "Color LCD",
                  "_spdisplays_display-product-id": "a045",
                  "_spdisplays_pixels": "5120 x 2880",
                  "_spdisplays_resolution": "2560 x 1440 @ 60.00Hz",
                  "spdisplays_connection_type": "spdisplays_internal",
                  "spdisplays_display_type": "spdisplays_built-in_retinaLCD",
                  "spdisplays_online": "spdisplays_yes"
                }
              ]
            }
          ],
          "SPPowerDataType": [
            {
              "_name": "sppower_ac_charger_information",
              "sppower_ac_charger_family": "0xe000400a",
              "sppower_ac_charger_ID": "0x0000",
              "sppower_ac_charger_watts": "90",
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

        // Sanitized real IORegistry capture from MacBookAir10,1 (Apple M1, macOS 27.3)
        // with USB-C monitor (DP Alt Mode + built-in USB 2.0 hub + 90W PD reverse charging).
        // Zero serial numbers, UUIDs, EDID blobs, or personal identifiers.
        let ioRegistryObjects: [[String: Any]] = [
            sanitizedMonitorIOPort1(includePowerSourceGrandchild: true),
            sanitizedIdleIOPort2(),
            [
                "IOServiceClass": "AppleT8103TypeCPhy",
                "IORegistryEntryName": "AppleT8103TypeCPhy",
                "AppleTypeCPhyID": 0,
                "AppleTypeCPhyDisplayPortPclk": [
                    "PCLK 1": [
                        "Clients": ["AppleATCDPAltModePort(atc0-dpphy)"],
                        "Link Rate": "5.40Gbps/lane (HBR2)"
                    ]
                ],
                "AppleTypeCPhyLane": [
                    "Lane 0": ["Transport": "DisplayPort", "Power Level": "on", "Client": "AppleATCDPAltModePort(atc0-dpphy)"],
                    "Lane 1": ["Transport": "DisplayPort", "Power Level": "on", "Client": "AppleATCDPAltModePort(atc0-dpphy)"]
                ],
                "AppleTypeCPhyUSB2": ["Transport": "USB2", "Power Level": "on", "Client": "AppleT8103USBXHCI"]
            ],
            [
                "IOServiceClass": "AppleT8103TypeCPhy",
                "IORegistryEntryName": "AppleT8103TypeCPhy",
                "AppleTypeCPhyID": 1,
                "AppleTypeCPhyDisplayPortPclk": [:],
                "AppleTypeCPhyLane": ["Lane 0": [:], "Lane 1": [:]],
                "AppleTypeCPhyUSB2": [:]
            ],
            [
                "IOServiceClass": "IOUSBHostDevice",
                "IORegistryEntryName": "USB2.0 Hub@00100000",
                "USB Product Name": "USB2.0 Hub",
                "Device Speed": 2,
                "locationID": 1_048_576,
                "idVendor": 1507,
                "idProduct": 1552
            ],
            [
                "IOServiceClass": "IOThunderboltPort",
                "IORegistryEntryName": "IOThunderboltPort",
                "Description": "Thunderbolt Port",
                "Port Number": 1,
                "Socket ID": "1",
                "Adapter Type": 1
            ],
            [
                "IOServiceClass": "IOThunderboltPort",
                "IORegistryEntryName": "IOThunderboltPort",
                "Description": "Thunderbolt Port",
                "Port Number": 1,
                "Socket ID": "2",
                "Adapter Type": 1
            ],
            sanitizedSmartBatteryMonitorPDCharging()
        ]

        let spInput = try UsbCSystemProfilerParser.parse(data: Data(systemProfilerJSON.utf8))
        let ioInput = UsbCIORegistryParser.parseProperties(ioRegistryObjects)

        // Ensure DisplayPort per-lane rate ("5.40Gbps/lane") never pollutes PHY USB/TB capability.
        let phyPort1 = ioInput.typeCPhys.first { $0.name == "AppleT8103TypeCPhy" && $0.physicalPortKey == "port-1" }
        XCTAssertNil(phyPort1?.capabilityMbps)
        XCTAssertEqual(phyPort1?.dpAltModeActive, true)

        let statuses = UsbCInspectorService.makePortStatuses(from: spInput + ioInput)
        XCTAssertEqual(statuses.map(\.id), ["port-1", "port-2"])

        let port1 = statuses[0]
        XCTAssertEqual(port1.portKind, .usbC)
        XCTAssertEqual(port1.connectedDeviceName, "T2755U")
        XCTAssertEqual(port1.linkProtocol, "DP Alt Mode")
        XCTAssertTrue(port1.dpAltModeActive)
        XCTAssertEqual(port1.dpDisplayName, "T2755U")
        XCTAssertEqual(port1.dpLinkRateText, "5.4 Gbps (HBR2)")
        XCTAssertEqual(port1.dpLaneCount, 4)
        XCTAssertEqual(port1.dpResolutionText, "2560 x 1440 @ 75.00Hz")
        XCTAssertTrue(port1.isPowerDeliveryActive)
        XCTAssertEqual(port1.pdPowerWatts, 90)
        XCTAssertEqual(port1.pdVoltageVolts, 20)
        XCTAssertEqual(port1.pdCurrentAmps, 4.5)
        XCTAssertEqual(port1.realTimePowerWatts ?? .nan, 46.357, accuracy: 0.001)
        XCTAssertEqual(port1.negotiatedSpeedMbps, 480)
        XCTAssertNil(port1.bottleneckWarning)
        XCTAssertEqual(port1.bottleneckSeverity, .none)

        let port2 = statuses[1]
        XCTAssertEqual(port2.portKind, .usbC)
        XCTAssertNil(port2.connectedDeviceName)
        XCTAssertEqual(port2.linkProtocol, "未连接")
        XCTAssertFalse(port2.dpAltModeActive)
        XCTAssertFalse(port2.isPowerDeliveryActive)
        XCTAssertNil(port2.pdPowerWatts)
        XCTAssertNil(port2.realTimePowerWatts)
    }

    func testPureDisplayPortAltModeMonitorWithoutUSBHubAndWithPDCharging() {
        let ioObjects: [[String: Any]] = [
            sanitizedMonitorIOPort1(includePowerSourceGrandchild: true),
            sanitizedIdleIOPort2(),
            [
                "IOServiceClass": "AppleSmartBattery",
                "ExternalConnected": true,
                "IsCharging": true,
                "PowerTelemetryData": ["SystemPowerIn": 44_200, "SystemLoad": 12_800, "BatteryPower": 31_400]
            ]
        ]

        let input = UsbCIORegistryParser.parseProperties(ioObjects)
        let statuses = UsbCInspectorService.makePortStatuses(from: input)

        XCTAssertEqual(statuses.map(\.id), ["port-1", "port-2"])
        let port1 = statuses[0]
        XCTAssertEqual(port1.connectedDeviceName, "T2755U")
        XCTAssertEqual(port1.linkProtocol, "DP Alt Mode")
        XCTAssertTrue(port1.dpAltModeActive)
        XCTAssertEqual(port1.dpLinkRateText, "5.4 Gbps (HBR2)")
        XCTAssertEqual(port1.dpLaneCount, 4)
        XCTAssertTrue(port1.isPowerDeliveryActive)
        XCTAssertEqual(port1.pdPowerWatts, 90)
        XCTAssertEqual(port1.pdVoltageVolts, 20)
        XCTAssertEqual(port1.pdCurrentAmps, 4.5)
        XCTAssertNil(port1.negotiatedSpeedMbps)
        XCTAssertNil(port1.bottleneckWarning)
    }

    func testMonitorWithSlowDownstreamExternalSSDStillWarns() {
        let input = UsbCInspectionInput(
            usbDevices: [
                UsbCUSBDeviceRecord(
                    name: "USB2.0 Hub",
                    deviceKind: .hub,
                    locationID: "0x00100000",
                    physicalPortKey: "port-1",
                    depth: 0,
                    speedMbps: 480,
                    childDeviceNames: ["Samsung Portable SSD T7"],
                    isHub: true
                )
            ],
            typeCPhys: [
                UsbCTypeCPhyRecord(
                    name: "Port-USB-C@1",
                    physicalPortKey: "port-1",
                    isConnectionActive: true,
                    dpAltModeActive: true,
                    dpDisplayName: "T2755U"
                )
            ]
        )

        let status = UsbCInspectorService.makePortStatuses(from: input).first
        XCTAssertEqual(status?.connectedDeviceName, "T2755U")
        XCTAssertEqual(status?.dpAltModeActive, true)
        XCTAssertEqual(status?.bottleneckSeverity, .critical)
    }

    func testUsbCPortStatusDecodesLegacyV012PayloadWithoutDisplayFields() throws {
        let legacyJSON = """
        {
          "id": "port-1",
          "connectedDeviceName": "USB-C 电源适配器",
          "linkProtocol": "USB PD 充电",
          "dpAltModeActive": false,
          "portKind": "usbC",
          "isPowerDeliveryActive": true
        }
        """
        let decoded = try JSONDecoder().decode(UsbCPortStatus.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.id, "port-1")
        XCTAssertNil(decoded.dpDisplayName)
        XCTAssertNil(decoded.dpLinkRateText)
        XCTAssertNil(decoded.dpLaneCount)
        XCTAssertNil(decoded.dpResolutionText)
        XCTAssertEqual(decoded.bottleneckSeverity, .none)
    }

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
                "Adapter Type": 1048833
            ],
            [
                "IOServiceClass": "IOThunderboltPort",
                "IORegistryEntryName": "IOThunderboltPort@4",
                "Description": "USB Adapter",
                "Port Number": 4,
                "Adapter Type": 2097409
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
                "Adapter Type": 1048833
            ],
            [
                "IOServiceClass": "IOThunderboltPort",
                "IORegistryEntryName": "IOThunderboltPort@4",
                "Description": "USB Adapter",
                "Port Number": 4,
                "Adapter Type": 2097409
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

    private func sanitizedMonitorIOPort1(includePowerSourceGrandchild: Bool) -> [String: Any] {
        var powerInChildren: [[String: Any]] = []
        if includePowerSourceGrandchild {
            powerInChildren.append([
                "IOObjectClass": "IOPortFeaturePowerSource",
                "IORegistryEntryName": "USB-PD [*]",
                "PowerSourceName": "USB-PD",
                "PowerSourceType": 2,
                "WinningPowerSourceOption": [
                    "Max Current (mA)": 4_500,
                    "Max Power (mW)": 90_000,
                    "Voltage (mV)": 20_000
                ]
            ])
        }
        var powerIn: [String: Any] = [
            "IOObjectClass": "IOPortFeaturePowerIn",
            "IORegistryEntryName": "Power In",
            "FeatureTypeDescription": "Power In",
            "Active": false
        ]
        if !powerInChildren.isEmpty {
            powerIn["IORegistryEntryChildren"] = powerInChildren
        }

        return [
            "IOServiceClass": "IOPort",
            "IOObjectClass": "AppleTCControllerType10",
            "IORegistryEntryName": "Port-USB-C@1",
            "PortDescription": "Port-USB-C@1",
            "PortTypeDescription": "USB-C",
            "BuiltIn": true,
            "PortNumber": 1,
            "ConnectionActive": true,
            "HPDAsserted": true,
            "DisplayPortPinAssignment": true,
            "FeaturesEnabled": ["TRM", "Power In"],
            "FeaturesSupported": ["TRM", "Power In"],
            "TransportsActive": ["CC", "USB2", "DisplayPort"],
            "IORegistryEntryChildren": [
                [
                    "IOObjectClass": "IOPortTransportStateCC",
                    "IORegistryEntryName": "CC",
                    "TransportTypeDescription": "CC",
                    "ParentPortNumber": 1,
                    "Active": true,
                    "Vendor ID (SOP)": 1_539,
                    "Metadata": ["Vendor ID (SOP)": 1_539]
                ],
                powerIn,
                [
                    "IOObjectClass": "IOPortTransportStateUSB2",
                    "IORegistryEntryName": "USB2",
                    "TransportTypeDescription": "USB2",
                    "ParentPortNumber": 1,
                    "Active": true,
                    "DataRateDescription": "480 Mbps (High Speed)",
                    "Product": "USB2.0 Hub",
                    "Vendor ID": 1_507,
                    "Product ID": 1_552
                ],
                [
                    "IOObjectClass": "IOPortTransportStateDisplayPort",
                    "IORegistryEntryName": "DisplayPort",
                    "TransportTypeDescription": "DisplayPort",
                    "ParentPortNumber": 1,
                    "Active": true,
                    "HPD_State": 2,
                    "HPD_StateDescription": "High",
                    "ProductName": "T2755U",
                    "ManufacturerName": "HKC",
                    "ProductID": 10_020,
                    "LinkRateDescription": "5.4 Gbps (HBR2)",
                    "LaneCount": 4,
                    "MaxLaneCount": 4,
                    "RoleDescription": "Source",
                    "Tunneled": false
                ]
            ]
        ]
    }

    private func sanitizedIdleIOPort2() -> [String: Any] {
        [
            "IOServiceClass": "IOPort",
            "IOObjectClass": "AppleTCControllerType10",
            "IORegistryEntryName": "Port-USB-C@2",
            "PortDescription": "Port-USB-C@2",
            "PortTypeDescription": "USB-C",
            "BuiltIn": true,
            "PortNumber": 2,
            "ConnectionActive": false,
            "HPDAsserted": false,
            "DisplayPortPinAssignment": 0,
            "FeaturesEnabled": ["TRM", "Power In"],
            "FeaturesSupported": ["TRM", "Power In"],
            "TransportsActive": [],
            "IORegistryEntryChildren": [
                [
                    "IOObjectClass": "IOPortTransportStateCC",
                    "IORegistryEntryName": "CC",
                    "TransportTypeDescription": "CC",
                    "ParentPortNumber": 2,
                    "Active": false
                ],
                [
                    "IOObjectClass": "IOPortFeaturePowerIn",
                    "IORegistryEntryName": "Power In",
                    "FeatureTypeDescription": "Power In",
                    "Active": false
                ]
            ]
        ]
    }

    private func sanitizedSmartBatteryMonitorPDCharging() -> [String: Any] {
        [
            "IOServiceClass": "AppleSmartBattery",
            "ExternalConnected": true,
            "IsCharging": true,
            "FullyCharged": false,
            "CurrentCapacity": 14,
            "AppleRawMaxCapacity": 3_764,
            "DesignCapacity": 4_382,
            "Voltage": 12_127,
            "InstantAmperage": 2_731,
            "Amperage": 2_731,
            "AvgTimeToFull": 143,
            "TimeRemaining": 143,
            "AvgTimeToEmpty": 65_535,
            "AdapterDetails": [
                "IsWireless": false,
                "AdapterID": 0,
                "AdapterVoltage": 20_000,
                "Watts": 90,
                "Current": 4_500
            ],
            "PowerDistribution": [
                "IPDInputPower": 48_000,
                "IPDInputCurrent": 2_400,
                "IPDInputVoltage": 20_000
            ],
            "PowerTelemetryData": [
                "SystemLoad": 13_278,
                "SystemPowerIn": 46_357,
                "BatteryPower": 33_079,
                "SystemVoltageIn": 19_693,
                "SystemCurrentIn": 2_353
            ],
            "PortControllerInfo": [
                [
                    "PortControllerMaxPower": 90_000,
                    "PortControllerPDst": 5,
                    "PortControllerNPDOs": 5,
                    "PortControllerFetStatus": 12,
                    "PortControllerAttachCount": 2,
                    "PortControllerDetachCount": 2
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
                    "FedVendorID": 1_539,
                    "FedExternalConnected": 1,
                    "FedDualRolePower": 1
                ],
                [
                    "FedPdSpecRevision": 0,
                    "FedVendorID": 0,
                    "FedExternalConnected": 0,
                    "FedDualRolePower": 0
                ]
            ]
        ]
    }
}
