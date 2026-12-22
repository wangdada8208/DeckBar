import XCTest

@testable import DeckBarCore

final class UsbCInspectorServiceTests: XCTestCase {
    func testMergesUSBThunderboltPHYAndPowerEvidenceForOnePhysicalPort() {
        let input = UsbCInspectionInput(
            usbDevices: [
                UsbCUSBDeviceRecord(
                    name: "Samsung Portable SSD T7",
                    locationID: "0x02200000",
                    physicalPortKey: "port-2",
                    speedMbps: 480
                )
            ],
            thunderboltPorts: [
                UsbCThunderboltPortRecord(
                    receptacleID: "2",
                    portName: "Thunderbolt 4 Port",
                    linkStatus: "disconnected",
                    thunderboltGeneration: 4
                )
            ],
            typeCPhys: [
                UsbCTypeCPhyRecord(
                    name: "USB-C Port 2", physicalPortKey: "port-2", capabilityMbps: 40_000, thunderboltGeneration: 4)
            ],
            powerAdapters: [
                UsbCPowerAdapterInfo(
                    watts: 100, voltageVolts: 20, currentAmps: 5, description: "100W USB-C Power Adapter",
                    physicalPortKey: "port-2", source: "ioreg")
            ]
        )

        let statuses = UsbCInspectorService.makePortStatuses(from: input)
        XCTAssertEqual(statuses.count, 1)
        let status = statuses[0]
        XCTAssertEqual(status.id, "port-2")
        XCTAssertEqual(status.connectedDeviceName, "Samsung Portable SSD T7")
        XCTAssertEqual(status.linkProtocol, "USB 2.0")
        XCTAssertEqual(status.negotiatedSpeedMbps, 480)
        XCTAssertEqual(status.pdVoltageVolts, 20)
        XCTAssertEqual(status.pdCurrentAmps, 5)
        XCTAssertEqual(status.pdPowerWatts, 100)
        XCTAssertTrue(status.bottleneckWarning?.contains("疑似充电线或 USB 2.0 低速线") == true)
    }

    func testEmptyThunderboltPortIsShownWithoutInventedSpecifications() {
        let input = UsbCInspectionInput(
            thunderboltPorts: [
                UsbCThunderboltPortRecord(
                    receptacleID: "1",
                    portName: "Thunderbolt 4 Port",
                    linkStatus: "disconnected",
                    thunderboltGeneration: 4
                )
            ]
        )

        let status = UsbCInspectorService.makePortStatuses(from: input)[0]
        XCTAssertEqual(status.id, "port-1")
        XCTAssertNil(status.connectedDeviceName)
        XCTAssertEqual(status.linkProtocol, "未连接")
        XCTAssertNil(status.negotiatedSpeedMbps)
        XCTAssertNil(status.pdPowerWatts)
        XCTAssertNil(status.bottleneckWarning)
    }

    func testPhysicalPortsUseStableNumericOrdering() {
        let input = UsbCInspectionInput(
            thunderboltPorts: [
                UsbCThunderboltPortRecord(receptacleID: "10", linkStatus: "disconnected"),
                UsbCThunderboltPortRecord(receptacleID: "2", linkStatus: "disconnected"),
                UsbCThunderboltPortRecord(receptacleID: "1", linkStatus: "disconnected")
            ]
        )

        XCTAssertEqual(UsbCInspectorService.makePortStatuses(from: input).map(\.id), ["port-1", "port-2", "port-10"])
    }

    func testUnkeyedPowerAdapterIsAssignedOnlyToSingleEvidenceBackedChargingPHY() {
        let input = UsbCInspectionInput(
            typeCPhys: [
                UsbCTypeCPhyRecord(
                    name: "USB-C Port 1", physicalPortKey: "port-1", capabilityMbps: 40_000, isChargingPort: true),
                UsbCTypeCPhyRecord(name: "USB-C Port 2", physicalPortKey: "port-2", capabilityMbps: 40_000)
            ],
            powerAdapters: [
                UsbCPowerAdapterInfo(
                    watts: 96, voltageVolts: 20, currentAmps: 4.8, description: "96W USB-C Power Adapter",
                    source: "system_profiler")
            ]
        )

        let statuses = UsbCInspectorService.makePortStatuses(from: input)
        XCTAssertEqual(statuses.first { $0.id == "port-1" }?.pdPowerWatts, 96)
        XCTAssertNil(statuses.first { $0.id == "port-2" }?.pdPowerWatts)
    }

    func testUnkeyedPowerAdapterIsNotGuessedWhenNoPortEvidenceExists() {
        let input = UsbCInspectionInput(
            typeCPhys: [
                UsbCTypeCPhyRecord(name: "USB-C Port 1", physicalPortKey: "port-1", capabilityMbps: 40_000),
                UsbCTypeCPhyRecord(name: "USB-C Port 2", physicalPortKey: "port-2", capabilityMbps: 40_000)
            ],
            powerAdapters: [
                UsbCPowerAdapterInfo(
                    watts: 96, voltageVolts: 20, currentAmps: 4.8, description: "96W USB-C Power Adapter",
                    source: "system_profiler")
            ]
        )

        let statuses = UsbCInspectorService.makePortStatuses(from: input)
        XCTAssertTrue(statuses.allSatisfy { $0.pdPowerWatts == nil })
    }

    func testBackendInspectionReturnsStatuses() async throws {
        let input = UsbCInspectionInput(
            usbDevices: [
                UsbCUSBDeviceRecord(name: "USB-C 10GbE Adapter", physicalPortKey: "port-3", speedMbps: 10_000)
            ]
        )
        let service = UsbCInspectorService(backend: StaticUsbCBackend(input: input))
        let statuses = try await service.inspect()

        XCTAssertEqual(statuses.count, 1)
        XCTAssertEqual(statuses[0].id, "port-3")
        XCTAssertEqual(statuses[0].linkProtocol, "USB 3.2 Gen 2（10 Gb/s）")
    }

    func testObserveYieldsInitialSnapshot() async throws {
        let input = UsbCInspectionInput(
            usbDevices: [
                UsbCUSBDeviceRecord(name: "Samsung Portable SSD T7", physicalPortKey: "port-1", speedMbps: 10_000)
            ]
        )
        let service = UsbCInspectorService(backend: StaticUsbCBackend(input: input))
        var iterator = service.observe().makeAsyncIterator()
        let statuses = try await iterator.next()

        XCTAssertEqual(statuses?.first?.connectedDeviceName, "Samsung Portable SSD T7")
    }

    func testEmptyInputReturnsEmptyArrayImmediately() async throws {
        let service = UsbCInspectorService(backend: StaticUsbCBackend(input: UsbCInspectionInput()))
        let startedAt = Date()
        let statuses = try await service.inspect(timeout: 0.05)
        XCTAssertEqual(statuses, [])
        XCTAssertLessThan(Date().timeIntervalSince(startedAt), 0.5)
    }

    func testInspectionTimeoutReturnsInsteadOfHangingForever() async {
        let service = UsbCInspectorService(backend: HangingUsbCBackend())
        let startedAt = Date()

        do {
            _ = try await service.inspect(timeout: 0.05)
            XCTFail("A hanging backend must not produce a successful inspection")
        } catch {
            XCTAssertEqual(error as? UsbCInspectionError, .timedOut)
        }
        XCTAssertLessThan(Date().timeIntervalSince(startedAt), 1)
    }
}

private struct StaticUsbCBackend: UsbCBackend {
    let input: UsbCInspectionInput

    var hardwareEvents: AsyncStream<UsbCHardwareEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    func collectSnapshot() async throws -> UsbCInspectionInput {
        input
    }
    func testHubDownstreamSlowSSDIsNotSwallowedByHubSpeed() {
        // P1-4 回归：Hub 5Gbps 时下游 480Mbps SSD 必须以其速率触发警告，不能静音。
        let input = UsbCInspectionInput(
            usbDevices: [
                UsbCUSBDeviceRecord(
                    name: "USB3.0 Hub", locationID: "0x02100000", physicalPortKey: "port-1", depth: 0, speedMbps: 5_000,
                    childDeviceNames: ["Samsung Portable SSD T7"], isHub: true),
                UsbCUSBDeviceRecord(
                    name: "Samsung Portable SSD T7", locationID: "0x02110000", physicalPortKey: "port-1", depth: 1,
                    speedMbps: 480)
            ],
            typeCPhys: [UsbCTypeCPhyRecord(name: "USB-C Port 1", physicalPortKey: "port-1", capabilityMbps: 40_000)]
        )
        let status = UsbCInspectorService.makePortStatuses(from: input).first { $0.id == "port-1" }
        XCTAssertEqual(status?.negotiatedSpeedMbps, 480)
        XCTAssertEqual(status?.bottleneckSeverity, .critical)
        XCTAssertTrue(status?.bottleneckWarning?.contains("疑似充电线") == true)
    }

    func testPowerAdapterTripleIsNotMixedAcrossSources() {
        // P1-8 回归：65W(20V/3.25A) 与 100W(20V/5A) 不得拼成 100W/20V/3.25A。
        let merged = UsbCInspectorService.richerPowerAdapter(
            UsbCPowerAdapterInfo(
                watts: 65, voltageVolts: 20, currentAmps: 3.25, physicalPortKey: "port-1", source: "ioreg"),
            UsbCPowerAdapterInfo(
                watts: 100, voltageVolts: 20, currentAmps: 5, physicalPortKey: "port-1", source: "system_profiler")
        )
        XCTAssertEqual(merged.watts, 65)
        XCTAssertEqual(merged.currentAmps, 3.25)
        XCTAssertEqual(merged.voltageVolts, 20)
    }

    func testNoEvidenceDoesNotInventUSB4Or40GbpsCapability() {
        // P1-5 回归：普通 20G USB 设备不得自动获得 USB4 标签；无 TB 记录不得造 40G 能力。
        let input = UsbCInspectionInput(
            usbDevices: [UsbCUSBDeviceRecord(name: "USB 3.2 Drive", physicalPortKey: "port-1", speedMbps: 20_000)]
        )
        let status = UsbCInspectorService.makePortStatuses(from: input).first
        XCTAssertEqual(status?.linkProtocol, "USB 3.2 Gen 2×2（20 Gb/s）")
        XCTAssertNil(UsbCInspectorService.inferredPhysicalCapability(thunderbolt: nil, phy: nil))
    }

    func testDisconnectedThunderboltPlusIsolatedPowerDoesNotFakeConnected() {
        // P2-6 回归：TB 明确 disconnected 时孤立电源记录不单独证明已连接。
        let input = UsbCInspectionInput(
            thunderboltPorts: [UsbCThunderboltPortRecord(receptacleID: "1", linkStatus: "disconnected")],
            powerAdapters: [
                UsbCPowerAdapterInfo(
                    watts: 96, voltageVolts: 20, currentAmps: 4.8, physicalPortKey: "port-1", source: "system_profiler")
            ]
        )
        let status = UsbCInspectorService.makePortStatuses(from: input).first { $0.id == "port-1" }
        XCTAssertEqual(status?.linkProtocol, "未连接")
        XCTAssertNil(status?.connectedDeviceName)
    }

    func testSetupAndGroupStatusesAreNotConnectedAndTb50IsNotTB5() {
        // P1-9 回归：子串污染不得判已连接/高代际。
        XCTAssertFalse(UsbCThunderboltPortRecord.inferConnected(linkStatus: "setup", deviceName: nil))
        XCTAssertFalse(UsbCThunderboltPortRecord.inferConnected(linkStatus: "group", deviceName: nil))
        XCTAssertTrue(UsbCThunderboltPortRecord.inferConnected(linkStatus: "link up", deviceName: nil))
        XCTAssertNil(UsbCValueExtractor.inferThunderboltGeneration(strings: ["tb50"]))
        XCTAssertEqual(UsbCValueExtractor.inferThunderboltGeneration(strings: ["TB3 port", "TB5 adapter"]), 5)
    }

}

private struct HangingUsbCBackend: UsbCBackend {
    var hardwareEvents: AsyncStream<UsbCHardwareEvent> {
        AsyncStream { continuation in
            continuation.finish()
        }
    }

    func collectSnapshot() async throws -> UsbCInspectionInput {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        throw CancellationError()
    }
}
