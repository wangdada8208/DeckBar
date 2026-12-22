import XCTest

@testable import DeckBarCore

final class UsbCSystemProfilerParserTests: XCTestCase {
    func testParsesAllRequiredSpeedStrings() {
        let cases: [(String, Int)] = [
            ("Up to 480 Mb/s", 480),
            ("Up to 5 Gb/s", 5_000),
            ("Up to 10 Gb/s", 10_000),
            ("Up to 20 Gb/s", 20_000),
            ("Up to 40 Gb/s", 40_000),
            ("Up to 80 Gb/s", 80_000)
        ]
        for (text, expected) in cases {
            XCTAssertEqual(UsbCSystemProfilerParser.parseSpeedMbps(text), expected, text)
        }
    }

    func testParsesCompactAndUnderscoredSpeedVariants() {
        XCTAssertEqual(UsbCSystemProfilerParser.parseSpeedMbps("40Gb/s"), 40_000)
        XCTAssertEqual(UsbCSystemProfilerParser.parseSpeedMbps("up_to_5Gbps"), 5_000)
        XCTAssertEqual(UsbCSystemProfilerParser.parseSpeedMbps("high_speed"), 480)
        XCTAssertEqual(UsbCSystemProfilerParser.parseSpeedMbps("super_speed_plus_20"), 20_000)
        XCTAssertEqual(UsbCSystemProfilerParser.parseSpeedMbps("Up to 10 Gb/s x2"), 20_000)
        XCTAssertEqual(UsbCSystemProfilerParser.parseSpeedMbps("Up to 40 Gb/s x1"), 40_000)
        XCTAssertEqual(UsbCSystemProfilerParser.parseSpeedMbps("up_to_480Mb"), 480)
        XCTAssertEqual(UsbCSystemProfilerParser.parseSpeedMbps("up_to_5Gb"), 5_000)
        XCTAssertEqual(UsbCSystemProfilerParser.parseSpeedMbps("super_speed"), 5_000)
        XCTAssertEqual(UsbCSystemProfilerParser.parseSpeedMbps("super_speed_plus"), 10_000)
        XCTAssertEqual(UsbCSystemProfilerParser.parseSpeedMbps("full_speed"), 12)
    }

    func testParsesNestedUSBHubAndPreservesPhysicalPortIdentity() throws {
        let input = try parseFixture()

        let hub = try XCTUnwrap(input.usbDevices.first { $0.name == "USB3.0 Hub" })
        XCTAssertEqual(hub.physicalPortKey, "port-1")
        XCTAssertEqual(hub.depth, 0)
        XCTAssertEqual(hub.speedMbps, 5_000)
        XCTAssertTrue(hub.isHub)
        XCTAssertEqual(hub.childDeviceNames, ["Samsung Portable SSD T7"])

        let ssd = try XCTUnwrap(input.usbDevices.first { $0.name == "Samsung Portable SSD T7" })
        XCTAssertEqual(ssd.physicalPortKey, "port-1")
        XCTAssertEqual(ssd.depth, 1)
        XCTAssertEqual(ssd.speedMbps, 10_000)
        XCTAssertEqual(ssd.deviceKind, .externalStorage)
    }

    func testParsesThunderboltReceptacleSpeedLinkStatusAndGeneration() throws {
        let input = try parseFixture()
        XCTAssertEqual(input.thunderboltPorts.count, 2)

        let first = try XCTUnwrap(input.thunderboltPorts.first { $0.receptacleID == "1" })
        XCTAssertEqual(first.physicalPortKey, "port-1")
        XCTAssertEqual(first.deviceName, "CalDigit TS4")
        XCTAssertEqual(first.currentSpeedMbps, 40_000)
        XCTAssertTrue(first.isConnected)
        XCTAssertEqual(first.thunderboltGeneration, 4)

        let second = try XCTUnwrap(input.thunderboltPorts.first { $0.receptacleID == "2" })
        XCTAssertFalse(second.isConnected)
        XCTAssertNil(second.currentSpeedMbps)
    }

    func testParsesPowerAdapterAndNormalizesMilliUnits() throws {
        let input = try parseFixture()
        let adapter = try XCTUnwrap(input.powerAdapters.first)
        XCTAssertEqual(adapter.watts, 96)
        XCTAssertEqual(adapter.voltageVolts, 20)
        XCTAssertEqual(adapter.currentAmps, 4.8)
        XCTAssertEqual(adapter.source, "system_profiler")
    }

    func testRejectsMalformedJSON() {
        XCTAssertThrowsError(try UsbCSystemProfilerParser.parse(data: Data("not json".utf8))) { error in
            XCTAssertEqual(error as? UsbCParserError, .invalidJSON)
        }
    }

    func testRejectsNonDictionaryRoot() {
        XCTAssertThrowsError(try UsbCSystemProfilerParser.parse(data: Data("[]".utf8))) { error in
            XCTAssertEqual(error as? UsbCParserError, .unsupportedRootObject)
        }
    }

    func testEmptyValidJSONProducesEmptyInput() throws {
        let input = try UsbCSystemProfilerParser.parse(data: Data("{}".utf8))
        XCTAssertTrue(input.usbDevices.isEmpty)
        XCTAssertTrue(input.thunderboltPorts.isEmpty)
        XCTAssertTrue(input.powerAdapters.isEmpty)
    }

    func testPhysicalPortKeyParsesSlashLocationAndNestedHexTopology() {
        XCTAssertEqual(UsbCPhysicalPortKey.make(fromLocationID: "0x02100000 / 2"), "port-1")
        XCTAssertEqual(UsbCPhysicalPortKey.make(fromLocationID: "0x02140000"), "port-1")
        XCTAssertEqual(UsbCPhysicalPortKey.make(fromLocationID: "0x03200000"), "port-2")
    }

    func testThunderboltParserDoesNotInventAConnectedDeviceForAnEmptyPort() throws {
        let json = """
            {
              "SPThunderboltDataType": [
                {
                  "_name": "ThunderboltBus",
                  "_items": [
                    {
                      "_name": "Thunderbolt 4 (USB-C) Port",
                      "receptacle_id": "4",
                      "link_status": "disconnected"
                    }
                  ]
                }
              ]
            }
            """
        let input = try UsbCSystemProfilerParser.parse(data: Data(json.utf8))
        let port = try XCTUnwrap(input.thunderboltPorts.first)
        XCTAssertFalse(port.isConnected)
        XCTAssertNil(port.deviceName)
        XCTAssertNil(port.currentSpeedMbps)
    }

    func testParsesRealWorldThunderboltReceptacleTagSchema() throws {
        let json = """
            {
              "SPThunderboltDataType": [
                {
                  "_name": "thunderbolt_bus",
                  "device_name_key": "Mac mini",
                  "_items": [
                    {
                      "_name": "UltraStudio Mini Recorder",
                      "device_name_key": "UltraStudio Mini Recorder",
                      "vendor_name_key": "Blackmagic Design",
                      "route_string_key": "1"
                    }
                  ],
                  "receptacle_1_tag": {
                    "current_speed_key": "Up to 10 Gb/s x1",
                    "link_status_key": "0x2",
                    "receptacle_id_key": "1",
                    "receptacle_status_key": "receptacle_connected"
                  },
                  "receptacle_2_tag": {
                    "current_speed_key": "Up to 10 Gb/s x1",
                    "link_status_key": "0x7",
                    "receptacle_id_key": "2",
                    "receptacle_status_key": "receptacle_disconnected"
                  }
                }
              ]
            }
            """
        let input = try UsbCSystemProfilerParser.parse(data: Data(json.utf8))
        XCTAssertEqual(input.thunderboltPorts.count, 2)

        let connected = try XCTUnwrap(input.thunderboltPorts.first { $0.receptacleID == "1" })
        XCTAssertTrue(connected.isConnected)
        XCTAssertEqual(connected.currentSpeedMbps, 10_000)
        XCTAssertEqual(connected.deviceName, "UltraStudio Mini Recorder")

        let empty = try XCTUnwrap(input.thunderboltPorts.first { $0.receptacleID == "2" })
        XCTAssertFalse(empty.isConnected)
        XCTAssertNil(empty.deviceName)
    }

    func testP0HugeSpeedTextDoesNotTrapAndReturnsNil() {
        // P0 回归：畸形超大速率不得触发 Int(Double) 溢出 trap（SIGILL）。
        XCTAssertNil(UsbCSpeedParser.parseSpeedMbps("999999999999999999 Gb/s"))
        XCTAssertNil(UsbCSpeedParser.parseSpeedMbps("999999999999999999999999999999 Gb/s"))
        XCTAssertNil(UsbCSpeedParser.parseSpeedMbps("999999999999999999 Mb/s"))
        XCTAssertNil(UsbCSpeedParser.parseSpeedMbps("1e999 Gb/s"))
        XCTAssertNil(UsbCSpeedParser.parseSpeedMbps(String(repeating: "9", count: 400) + " Gb/s"))
    }

    func testSpeedNumberAnchorsToUnitNotGenerationPrefix() {
        // P1-1 回归：前缀数字（Gen/USB4/Thunderbolt 代际）不得污染速率（10 倍误报根治）。
        XCTAssertEqual(UsbCSpeedParser.parseSpeedMbps("Gen2 10Gb/s"), 10_000)
        XCTAssertEqual(UsbCSpeedParser.parseSpeedMbps("USB4 40Gb/s"), 40_000)
        XCTAssertEqual(UsbCSpeedParser.parseSpeedMbps("Thunderbolt 4 40Gb/s"), 40_000)
        XCTAssertEqual(UsbCSpeedParser.parseSpeedMbps("USB3 Up to 5 Gb/s"), 5_000)
        XCTAssertEqual(UsbCSpeedParser.parseSpeedMbps("x2 10Gb/s"), 10_000)
    }

    func testLaneMultiplierRequiresStandaloneToken() {
        // P1-2 回归：x20/x40 不得当倍率；独立 x2/x4 才生效。
        XCTAssertEqual(UsbCSpeedParser.parseSpeedMbps("10 Gb/s x20"), 10_000)
        XCTAssertEqual(UsbCSpeedParser.parseSpeedMbps("10 Gb/s x40"), 10_000)
        XCTAssertEqual(UsbCSpeedParser.parseSpeedMbps("10 Gb/s x2"), 20_000)
        XCTAssertEqual(UsbCSpeedParser.parseSpeedMbps("Up to 40 Gb/s x1"), 40_000)
    }

    func testSuperSpeedPlusRequiresExactToken20() {
        XCTAssertEqual(UsbCSpeedParser.parseSpeedMbps("SuperSpeedPlus 120"), 10_000)
        XCTAssertEqual(UsbCSpeedParser.parseSpeedMbps("super_speed_plus_20"), 20_000)
        XCTAssertEqual(UsbCSpeedParser.parseSpeedMbps("Low-Speed"), 2)
    }

    private func parseFixture() throws -> UsbCInspectionInput {
        let json = """
            {
              "SPUSBDataType": [
                {
                  "_name": "USB3.1 Bus",
                  "host_controller": "AppleUSBXHCI",
                  "_items": [
                    {
                      "_name": "USB3.0 Hub",
                      "location_id": "0x02100000 / 2",
                      "device_speed": "Up to 5 Gb/s",
                      "vendor_id": "0x05e3",
                      "product_id": "0x0612",
                      "_items": [
                        {
                          "_name": "Samsung Portable SSD T7",
                          "location_id": "0x02110000 / 3",
                          "device_speed": "Up to 10 Gb/s",
                          "vendor_id": "0x04e8",
                          "product_id": "0x61f5"
                        }
                      ]
                    }
                  ]
                }
              ],
              "SPThunderboltDataType": [
                {
                  "_name": "ThunderboltBus",
                  "_items": [
                    {
                      "_name": "Thunderbolt 4 (USB-C) Port",
                      "receptacle_id": "1",
                      "current_speed_key": "40Gb/s",
                      "link_status": "connected",
                      "device_name": "CalDigit TS4"
                    },
                    {
                      "_name": "Thunderbolt 4 (USB-C) Port",
                      "receptacle_id": "2",
                      "link_status": "disconnected"
                    }
                  ]
                }
              ],
              "SPPowerDataType": [
                {
                  "sppower_battery_charger": {
                    "sppower_ac_charger_watts": "96",
                    "sppower_ac_charger_voltage": "20000",
                    "sppower_ac_charger_amperage": "4800",
                    "sppower_ac_charger_description": "96W USB-C Power Adapter"
                  }
                }
              ]
            }
            """
        return try UsbCSystemProfilerParser.parse(data: Data(json.utf8))
    }
}
