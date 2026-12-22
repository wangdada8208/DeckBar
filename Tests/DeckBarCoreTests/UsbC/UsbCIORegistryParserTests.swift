import XCTest
@testable import DeckBarCore

final class UsbCIORegistryParserTests: XCTestCase {
    func testParsesAppleARMPMUChargerAdapterDetails() throws {
        let input = try parseIORegistryFixture()
        let adapter = try XCTUnwrap(input.powerAdapters.first)

        XCTAssertEqual(adapter.watts, 100)
        XCTAssertEqual(adapter.voltageVolts, 20)
        XCTAssertEqual(adapter.currentAmps, 5)
        XCTAssertEqual(adapter.description, "100W USB-C Power Adapter")
        XCTAssertFalse(adapter.isWireless)
        XCTAssertEqual(adapter.physicalPortKey, "port-1")
        XCTAssertEqual(adapter.source, "ioreg")
    }

    func testParsesUSBHostDeviceNumericSpeedAndHexLocation() throws {
        let input = try parseIORegistryFixture()
        let device = try XCTUnwrap(input.usbDevices.first { $0.name == "Samsung Portable SSD T7" })

        XCTAssertEqual(device.speedMbps, 10_000)
        XCTAssertEqual(device.locationID, "0x02100000")
        XCTAssertEqual(device.physicalPortKey, "port-1")
        XCTAssertEqual(device.deviceKind, .externalStorage)
    }

    func testParsesTypeCPhyCapabilityGenerationAndChargingRole() throws {
        let input = try parseIORegistryFixture()
        let phy = try XCTUnwrap(input.typeCPhys.first)

        XCTAssertEqual(phy.physicalPortKey, "port-1")
        XCTAssertEqual(phy.capabilityMbps, 40_000)
        XCTAssertEqual(phy.thunderboltGeneration, 4)
        XCTAssertTrue(phy.isChargingPort)
    }

    func testTypeCPhyAtSignZeroBasedNameMapsToOneBasedPhysicalPort() throws {
        let parsed = UsbCIORegistryParser.parseProperties([
            [
                "IOServiceClass": "AppleT8132TypeCPhy",
                "IORegistryEntryName": "AppleT8132TypeCPhy@0",
                "SupportedProtocols": "USB4, Thunderbolt 4"
            ]
        ])
        let phy = try XCTUnwrap(parsed.typeCPhys.first)
        XCTAssertEqual(phy.physicalPortKey, "port-1")
    }

    func testParsesThunderboltPort() throws {
        let input = try parseIORegistryFixture()
        let port = try XCTUnwrap(input.thunderboltPorts.first { $0.receptacleID == "2" })

        XCTAssertEqual(port.physicalPortKey, "port-2")
        XCTAssertEqual(port.deviceName, "Thunderbolt 5 SSD")
        XCTAssertEqual(port.currentSpeedMbps, 80_000)
        XCTAssertEqual(port.thunderboltGeneration, 5)
        XCTAssertTrue(port.isConnected)
    }

    func testIgnoresUnrelatedIORegistryNodes() throws {
        let input = try parseIORegistryFixture()
        XCTAssertEqual(input.powerAdapters.count, 1)
        XCTAssertEqual(input.usbDevices.count, 1)
        XCTAssertEqual(input.typeCPhys.count, 1)
        XCTAssertEqual(input.thunderboltPorts.count, 1)
    }

    func testRejectsMalformedPropertyList() {
        XCTAssertThrowsError(try UsbCIORegistryParser.parsePropertyList(data: Data("not plist".utf8))) { error in
            XCTAssertEqual(error as? UsbCParserError, .invalidPropertyList)
        }
    }

    func testParsesWirelessFlagWhenPresent() throws {
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><array><dict>
          <key>IOServiceClass</key><string>AppleARMPMUCharger</string>
          <key>AdapterDetails</key><dict>
            <key>Watts</key><integer>15</integer>
            <key>Voltage</key><integer>9000</integer>
            <key>Current</key><integer>1670</integer>
            <key>Description</key><string>Wireless Charger</string>
            <key>IsWireless</key><true/>
          </dict>
        </dict></array></plist>
        """
        let input = try UsbCIORegistryParser.parsePropertyList(data: Data(plist.utf8))
        let adapter = try XCTUnwrap(input.powerAdapters.first)
        XCTAssertTrue(adapter.isWireless)
        XCTAssertEqual(adapter.voltageVolts, 9)
        XCTAssertEqual(adapter.currentAmps, 1.67)
    }

    func testNormalizedDictionaryPrefersExactKeyOverCollidingNormalizedKey() {
        let query = KeyQuery(["PortNumber", "port_number"])
        XCTAssertEqual(query.normalizedKeys, ["portnumber"])

        let dict = NormalizedDictionary([
            "PORT-NUMBER": 9,
            "PortNumber": 2
        ])
        XCTAssertEqual(dict.int(for: query), 2)
        XCTAssertTrue(dict.containsNormalizedKey("portnumber"))
        XCTAssertFalse(dict.containsNormalizedKey("missingkey"))
    }

    func testNormalizedDictionaryFallsBackToCaseAndPunctuationInsensitiveKeys() {
        let parsed = UsbCIORegistryParser.parseProperties([
            [
                "io-service-class": "AppleARMPMUCharger",
                "PORT-NUMBER": "3",
                "ADAPTER-DETAILS": [
                    "ADAPTER-WATTS": 96,
                    "ADAPTER-VOLTAGE": 20000,
                    "ADAPTER-CURRENT": 4800,
                    "DESCRIPTION": "96W Normalized Adapter",
                    "IS-WIRELESS": "false"
                ]
            ],
            [
                "io-service-class": "IOUSBHostDevice",
                "USB-Product-Name": "Normalized NVMe Enclosure",
                "DEVICE-SPEED": 4,
                "LOCATION-ID": 0x02200000,
                "ID-VENDOR": "0x0bda",
                "ID-PRODUCT": "0x9210"
            ],
            [
                "io-service-class": "IOThunderboltPort",
                "RECEPTACLE-ID": "4",
                "CURRENT-SPEED-KEY": "40Gb/s",
                "LINK-STATUS": "connected",
                "DEVICE-NAME": "Normalized TB4 Dock",
                "ThunderboltVersion": "Thunderbolt 4"
            ]
        ])

        XCTAssertEqual(parsed.powerAdapters.count, 1)
        XCTAssertEqual(parsed.powerAdapters.first?.watts, 96)
        XCTAssertEqual(parsed.powerAdapters.first?.voltageVolts, 20)
        XCTAssertEqual(parsed.powerAdapters.first?.currentAmps, 4.8)
        XCTAssertEqual(parsed.powerAdapters.first?.physicalPortKey, "port-3")

        XCTAssertEqual(parsed.usbDevices.count, 1)
        XCTAssertEqual(parsed.usbDevices.first?.name, "Normalized NVMe Enclosure")
        XCTAssertEqual(parsed.usbDevices.first?.speedMbps, 10_000)
        XCTAssertEqual(parsed.usbDevices.first?.physicalPortKey, "port-2")

        XCTAssertEqual(parsed.thunderboltPorts.count, 1)
        XCTAssertEqual(parsed.thunderboltPorts.first?.receptacleID, "4")
        XCTAssertEqual(parsed.thunderboltPorts.first?.deviceName, "Normalized TB4 Dock")
        XCTAssertEqual(parsed.thunderboltPorts.first?.currentSpeedMbps, 40_000)
    }

    func testIORegistryParserExactKeyPrecedenceOverCollidingNormalizedKey() throws {
        let parsed = UsbCIORegistryParser.parseProperties([
            [
                "IOServiceClass": "AppleARMPMUCharger",
                "PORT_NUMBER": 9,
                "port_number": 1,
                "AdapterDetails": [
                    "WATTS": 140,
                    "Watts": 67,
                    "Description": "67W Exact Key Adapter"
                ]
            ]
        ])

        let adapter = try XCTUnwrap(parsed.powerAdapters.first)
        XCTAssertEqual(adapter.watts, 67)
        XCTAssertEqual(adapter.physicalPortKey, "port-1")
    }

    private func parseIORegistryFixture() throws -> UsbCInspectionInput {
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <array>
          <dict>
            <key>IOServiceClass</key><string>AppleARMPMUCharger</string>
            <key>PortNumber</key><integer>1</integer>
            <key>AdapterDetails</key>
            <dict>
              <key>Watts</key><integer>100</integer>
              <key>Voltage</key><integer>20000</integer>
              <key>Current</key><integer>5000</integer>
              <key>Description</key><string>100W USB-C Power Adapter</string>
              <key>IsWireless</key><false/>
            </dict>
          </dict>
          <dict>
            <key>IOServiceClass</key><string>IOUSBHostDevice</string>
            <key>USB Product Name</key><string>Samsung Portable SSD T7</string>
            <key>Device Speed</key><integer>4</integer>
            <key>locationID</key><integer>34603008</integer>
            <key>idVendor</key><string>0x04e8</string>
            <key>idProduct</key><string>0x61f5</string>
          </dict>
          <dict>
            <key>IOServiceClass</key><string>AppleT8112TypeCPhy</string>
            <key>IORegistryEntryName</key><string>USB-C Port 1</string>
            <key>PortNumber</key><integer>1</integer>
            <key>SupportedProtocols</key><string>USB4, Thunderbolt 4</string>
            <key>PowerRole</key><string>Source</string>
          </dict>
          <dict>
            <key>IOServiceClass</key><string>IOThunderboltPort</string>
            <key>receptacle_id</key><string>2</string>
            <key>current_speed_key</key><string>80Gb/s</string>
            <key>link_status</key><string>connected</string>
            <key>device_name</key><string>Thunderbolt 5 SSD</string>
            <key>ThunderboltVersion</key><string>Thunderbolt 5</string>
          </dict>
          <dict>
            <key>IOServiceClass</key><string>IOPlatformExpertDevice</string>
            <key>IORegistryEntryName</key><string>Root</string>
          </dict>
        </array>
        </plist>
        """
        return try UsbCIORegistryParser.parsePropertyList(data: Data(plist.utf8))
    }
}
