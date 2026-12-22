import XCTest
@testable import DeckBarCore

final class UsbCBottleneckAnalyzerTests: XCTestCase {
    func testExternalSSDAt480MbpsOnHighSpeedPortProducesCableWarning() {
        let result = analyze(
            deviceKind: .externalStorage,
            capability: 40_000,
            speed: 480,
            hasUSB4: true
        )

        XCTAssertEqual(result.bottleneckSeverity, .critical)
        XCTAssertEqual(result.linkProtocol, "USB 2.0")
        XCTAssertTrue(result.bottleneckWarning?.contains("suspected charging or USB 2.0 cable") == true)
        XCTAssertTrue(result.bottleneckWarning?.contains("negotiated specs") == true)
    }

    func testDockAt480MbpsOnThunderboltPortProducesCableWarning() {
        let result = analyze(
            deviceKind: .dock,
            capability: 40_000,
            speed: 480,
            thunderboltGeneration: 4
        )

        XCTAssertEqual(result.bottleneckSeverity, .critical)
        XCTAssertTrue(result.bottleneckWarning?.contains("external dock") == true)
    }

    func testBandwidthSensitiveChildDeviceBehindHubStillTriggersWarning() {
        let input = UsbCAnalysisInput(
            isConnected: true,
            connectedDeviceName: "USB3.0 Hub",
            deviceKind: .hub,
            downstreamDeviceNames: ["NVMe SSD Enclosure"],
            physicalCapabilityMbps: 40_000,
            negotiatedSpeedMbps: 480,
            hasUSB4Capability: true
        )
        let result = UsbCBottleneckAnalyzer.analyze(input)

        XCTAssertEqual(result.bottleneckSeverity, .critical)
        XCTAssertTrue(result.bottleneckWarning?.contains("external drive") == true)
    }

    // P2-2: negotiatedSpeed == 0 is the "not reported" sentinel, not a
    // negotiated 480 Mbps link — it must never raise a critical warning
    // that contradicts the "速率未报告" protocol label.
    func testZeroNegotiatedSpeedProducesNoWarning() {
        let result = analyze(
            deviceKind: .externalStorage,
            capability: 40_000,
            speed: 0,
            hasUSB4: true
        )
        XCTAssertNil(result.bottleneckWarning)
        XCTAssertEqual(result.bottleneckSeverity, .none)
        XCTAssertTrue(result.linkProtocol.contains("Speed Not Reported"))
    }

    func testUSB2MouseDoesNotProduceFalseCableWarning() {
        let result = analyze(
            deviceKind: .humanInterface,
            capability: 40_000,
            speed: 480,
            hasUSB4: true
        )

        XCTAssertNil(result.bottleneckWarning)
        XCTAssertEqual(result.bottleneckSeverity, .none)
    }

    func testEmptyPortDoesNotInventSpeedCableOrPowerSpecifications() {
        let input = UsbCAnalysisInput(
            isConnected: false,
            physicalCapabilityMbps: 40_000,
            hasUSB4Capability: true
        )
        let result = UsbCBottleneckAnalyzer.analyze(input)

        XCTAssertEqual(result.linkProtocol, "Not Connected")
        XCTAssertNil(result.bottleneckWarning)
        XCTAssertNil(result.powerDeliverySummary)
        XCTAssertTrue(result.honestyNote.contains("currently negotiated specs"))
    }

    func testLowSpeedUnknownDeviceDoesNotInventCableLimit() {
        let result = analyze(
            deviceKind: .unknown,
            capability: 40_000,
            speed: 480,
            hasUSB4: true
        )

        XCTAssertNil(result.bottleneckWarning)
    }

    func testStorageAt5GbpsOnHighSpeedPortGetsHonestYellowWarning() {
        let result = analyze(
            deviceKind: .externalStorage,
            capability: 40_000,
            speed: 5_000,
            hasUSB4: true
        )

        XCTAssertEqual(result.bottleneckSeverity, .warning)
        XCTAssertTrue(result.bottleneckWarning?.contains("device's own limit") == true)
        XCTAssertTrue(result.bottleneckWarning?.contains("currently negotiated specs only") == true)
    }

    func testNetworkAdapterAt480MbpsProducesCableWarning() {
        let input = UsbCAnalysisInput(
            isConnected: true,
            connectedDeviceName: "USB-C 10GbE Adapter",
            deviceKind: .networkAdapter,
            physicalCapabilityMbps: 40_000,
            negotiatedSpeedMbps: 480
        )
        let result = UsbCBottleneckAnalyzer.analyze(input)

        XCTAssertEqual(result.bottleneckSeverity, .critical)
        XCTAssertTrue(result.bottleneckWarning?.contains("external network adapter") == true)
    }

    func testThunderbolt4LinkRecognition() {
        let input = UsbCAnalysisInput(
            isConnected: true,
            deviceKind: .dock,
            negotiatedSpeedMbps: 40_000,
            usesThunderboltLink: true,
            thunderboltGeneration: 4
        )
        XCTAssertEqual(UsbCBottleneckAnalyzer.analyze(input).linkProtocol, "Thunderbolt 4")
    }

    func testThunderbolt5LinkRecognition() {
        let input = UsbCAnalysisInput(
            isConnected: true,
            deviceKind: .externalStorage,
            negotiatedSpeedMbps: 80_000,
            usesThunderboltLink: true,
            thunderboltGeneration: 5
        )
        XCTAssertEqual(UsbCBottleneckAnalyzer.analyze(input).linkProtocol, "Thunderbolt 5")
    }

    func testUSB4At40GbpsRecognition() {
        let input = UsbCAnalysisInput(
            isConnected: true,
            deviceKind: .externalStorage,
            physicalCapabilityMbps: 40_000,
            negotiatedSpeedMbps: 40_000,
            hasUSB4Capability: true
        )
        XCTAssertEqual(UsbCBottleneckAnalyzer.analyze(input).linkProtocol, "USB4（40 Gb/s）")
    }

    func testUSB4At20GbpsRecognition() {
        let input = UsbCAnalysisInput(
            isConnected: true,
            deviceKind: .externalStorage,
            physicalCapabilityMbps: 40_000,
            negotiatedSpeedMbps: 20_000,
            hasUSB4Capability: true
        )
        XCTAssertEqual(UsbCBottleneckAnalyzer.analyze(input).linkProtocol, "USB4（20 Gb/s）")
    }

    func testUSB4DeviceOnThunderboltCapablePortIsNotMislabeledAsThunderbolt() {
        let input = UsbCAnalysisInput(
            isConnected: true,
            deviceKind: .externalStorage,
            physicalCapabilityMbps: 40_000,
            negotiatedSpeedMbps: 40_000,
            usesThunderboltLink: false,
            thunderboltGeneration: 4,
            hasUSB4Capability: true
        )
        XCTAssertEqual(UsbCBottleneckAnalyzer.analyze(input).linkProtocol, "USB4（40 Gb/s）")
    }

    func testUSB32Gen2Recognition() {
        let input = UsbCAnalysisInput(
            isConnected: true,
            deviceKind: .externalStorage,
            negotiatedSpeedMbps: 10_000
        )
        XCTAssertEqual(UsbCBottleneckAnalyzer.analyze(input).linkProtocol, "USB 3.2 Gen 2（10 Gb/s）")
    }

    func testPD60WSummary() {
        XCTAssertEqual(
            UsbCBottleneckAnalyzer.powerDeliverySummary(voltageVolts: 20, currentAmps: 3, watts: 60),
            "PD 20V × 3A = 60W"
        )
    }

    func testPD100WSummaryMentions5AEMarkerCable() {
        XCTAssertEqual(
            UsbCBottleneckAnalyzer.powerDeliverySummary(voltageVolts: 20, currentAmps: 5, watts: 100),
            "PD 20V × 5A = 100W (5A E-Marker cable negotiated)"
        )
    }

    func testPD140WSummaryMentionsEPRAndEMarkerCable() {
        XCTAssertEqual(
            UsbCBottleneckAnalyzer.powerDeliverySummary(voltageVolts: 28, currentAmps: 5, watts: 140),
            "PD 28V × 5A = 140W (PD 3.1 EPR, 5A E-Marker cable negotiated)"
        )
    }

    func testPD240WSummaryMentionsEPRAndEMarkerCable() {
        XCTAssertEqual(
            UsbCBottleneckAnalyzer.powerDeliverySummary(voltageVolts: 48, currentAmps: 5, watts: 240),
            "PD 48V × 5A = 240W (PD 3.1 EPR, 5A E-Marker cable negotiated)"
        )
    }

    func testLowNegotiatedPowerIsMarkedAsCurrentAndLow() {
        XCTAssertEqual(
            UsbCBottleneckAnalyzer.powerDeliverySummary(voltageVolts: 5, currentAmps: 2.4, watts: 12),
            "PD 5V × 2.4A = 12W (Low negotiated power)"
        )
    }

    func testComputedPowerIsUsedWhenWattsAreMissing() {
        XCTAssertEqual(
            UsbCBottleneckAnalyzer.powerDeliverySummary(voltageVolts: 20, currentAmps: 3, watts: nil),
            "PD 20V × 3A = 60W"
        )
    }

    func testNoPowerDataProducesNoPowerSummary() {
        XCTAssertNil(UsbCBottleneckAnalyzer.powerDeliverySummary(voltageVolts: nil, currentAmps: nil, watts: nil))
    }


    func test480WithoutCapabilityEvidenceStillWarnsButNotesMissingEvidence() {
        let input = UsbCAnalysisInput(
            isConnected: true,
            connectedDeviceName: "Portable SSD",
            deviceKind: .externalStorage,
            downstreamDeviceNames: [],
            physicalCapabilityMbps: nil,
            negotiatedSpeedMbps: 480
        )
        let result = UsbCBottleneckAnalyzer.analyze(input)
        XCTAssertEqual(result.bottleneckSeverity, .critical)
        XCTAssertTrue(result.bottleneckWarning?.contains("port capability not reported") == true)
    }

    func testZeroOrNegativeWattsFallsBackToVoltageTimesCurrent() {
        XCTAssertEqual(
            UsbCBottleneckAnalyzer.powerDeliverySummary(voltageVolts: 20, currentAmps: 3, watts: 0),
            "PD 20V × 3A = 60W"
        )
    }

    func testEMarkerAnnotationRequiresNear5AAmpContract() {
        // 3.1A 不得标 5A E-Marker 线材。
        XCTAssertEqual(
            UsbCBottleneckAnalyzer.powerDeliverySummary(voltageVolts: 5, currentAmps: 3.1, watts: 15.5),
            "PD 5V × 3.1A = 15.5W (Low negotiated power)"
        )
    }

    func testLinkProtocolHandlesZeroAndOutOfRangeSpeeds() {
        func protocolFor(_ speed: Int) -> String {
            UsbCBottleneckAnalyzer.analyze(UsbCAnalysisInput(isConnected: true, negotiatedSpeedMbps: speed)).linkProtocol
        }
        XCTAssertEqual(protocolFor(0), "USB-C (Speed Not Reported)")
        XCTAssertEqual(protocolFor(-1), "Abnormal Speed")
        XCTAssertEqual(protocolFor(200_000), "Abnormal Speed")
    }

    private func analyze(
        deviceKind: UsbCDeviceKind,
        capability: Int?,
        speed: Int?,
        thunderboltGeneration: Int? = nil,
        hasUSB4: Bool = false
    ) -> UsbCAnalysisResult {
        UsbCBottleneckAnalyzer.analyze(
            UsbCAnalysisInput(
                isConnected: true,
                connectedDeviceName: "Test Device",
                deviceKind: deviceKind,
                physicalCapabilityMbps: capability,
                negotiatedSpeedMbps: speed,
                thunderboltGeneration: thunderboltGeneration,
                hasUSB4Capability: hasUSB4
            )
        )
    }
}
