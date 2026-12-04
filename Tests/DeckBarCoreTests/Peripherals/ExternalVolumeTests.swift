import Foundation
import XCTest
@testable import DeckBarCore

private actor StubExternalVolumeBackend: ExternalVolumeBackend {
    var volumes: [ExternalVolumeInfo]
    var ejectResults: [String: VolumeEjectResult] = [:]
    private(set) var ejectedIDs: [String] = []

    init(volumes: [ExternalVolumeInfo]) {
        self.volumes = volumes
    }

    func setVolumes(_ newVolumes: [ExternalVolumeInfo]) {
        volumes = newVolumes
    }

    func setEjectResult(_ result: VolumeEjectResult, for volumeID: String) {
        ejectResults[volumeID] = result
    }

    func listExternalVolumes() async -> [ExternalVolumeInfo] {
        volumes
    }

    func ejectVolume(at mountPath: String, volumeID: String, volumeName: String) async -> VolumeEjectResult {
        ejectedIDs.append(volumeID)
        if let configured = ejectResults[volumeID] {
            if configured.succeeded {
                volumes.removeAll { $0.id == volumeID }
            }
            return configured
        }
        volumes.removeAll { $0.id == volumeID }
        return VolumeEjectResult(volumeID: volumeID, volumeName: volumeName, succeeded: true, message: "已推出")
    }
}

final class ExternalVolumeTests: XCTestCase {
    func testFormatCapacityFormatsMegabytesGigabytesAndTerabytes() {
        XCTAssertEqual(ExternalVolumePolicy.formatCapacity(0), "0 MB")
        XCTAssertEqual(ExternalVolumePolicy.formatCapacity(500_000), "< 1 MB")
        XCTAssertEqual(ExternalVolumePolicy.formatCapacity(512_000_000), "512 MB")
        XCTAssertEqual(ExternalVolumePolicy.formatCapacity(256_000_000_000), "256 GB")
        XCTAssertEqual(ExternalVolumePolicy.formatCapacity(428_500_000_000), "428.5 GB")
        XCTAssertEqual(ExternalVolumePolicy.formatCapacity(1_250_000_000_000), "1.25 TB")
        XCTAssertEqual(ExternalVolumePolicy.formatCapacity(2_000_000_000_000), "2 TB")
    }

    func testAvailableRatioHandlesZeroAndClampsBounds() {
        XCTAssertEqual(ExternalVolumePolicy.availableRatio(availableBytes: 100, totalBytes: 0), 0)
        XCTAssertEqual(ExternalVolumePolicy.availableRatio(availableBytes: 250, totalBytes: 1000), 0.25, accuracy: 0.0001)
        XCTAssertEqual(ExternalVolumePolicy.availableRatio(availableBytes: 1500, totalBytes: 1000), 1.0, accuracy: 0.0001)
    }

    func testSlowUSB2DetectionRequiresUSBAndKnownLowSpeed() {
        XCTAssertTrue(ExternalVolumePolicy.isSlowUSB2(busKind: .usb, speedMbps: 480))
        XCTAssertTrue(ExternalVolumePolicy.isSlowUSB2(busKind: .usb, speedMbps: 12))
        XCTAssertFalse(ExternalVolumePolicy.isSlowUSB2(busKind: .usb, speedMbps: 5_000))
        XCTAssertFalse(ExternalVolumePolicy.isSlowUSB2(busKind: .usb, speedMbps: 10_000))
        XCTAssertFalse(ExternalVolumePolicy.isSlowUSB2(busKind: .usb, speedMbps: nil))
        XCTAssertFalse(ExternalVolumePolicy.isSlowUSB2(busKind: .thunderbolt, speedMbps: nil))
        XCTAssertFalse(ExternalVolumePolicy.isSlowUSB2(busKind: .unknown, speedMbps: 480))
    }

    func testProtocolDisplayNameAvoidsFalseLabelWhenSpeedUnknown() {
        XCTAssertEqual(ExternalVolumePolicy.protocolDisplayName(busKind: .usb, speedMbps: 480), "USB 2.0")
        XCTAssertEqual(ExternalVolumePolicy.protocolDisplayName(busKind: .usb, speedMbps: 5_000), "USB 3.0")
        XCTAssertEqual(ExternalVolumePolicy.protocolDisplayName(busKind: .usb, speedMbps: 10_000), "USB 3.1")
        XCTAssertEqual(ExternalVolumePolicy.protocolDisplayName(busKind: .usb, speedMbps: 20_000), "USB 3.2")
        XCTAssertEqual(ExternalVolumePolicy.protocolDisplayName(busKind: .thunderbolt, speedMbps: 40_000), "雷雳 / USB4")
        XCTAssertEqual(ExternalVolumePolicy.protocolDisplayName(busKind: .sdCard, speedMbps: nil), "SD 读卡器")
        XCTAssertNil(ExternalVolumePolicy.protocolDisplayName(busKind: .usb, speedMbps: nil))
        XCTAssertNil(ExternalVolumePolicy.protocolDisplayName(busKind: .unknown, speedMbps: nil))
    }

    func testVolumeFilteringExcludesInternalNetworkAndTimeMachineSnapshots() {
        XCTAssertFalse(ExternalVolumePolicy.shouldIncludeVolume(mountPath: "/", isLocal: true, isInternal: true, isRemovable: false, isEjectable: false))
        XCTAssertFalse(ExternalVolumePolicy.shouldIncludeVolume(mountPath: "/Volumes/Macintosh HD", isLocal: true, isInternal: true, isRemovable: false, isEjectable: false))
        XCTAssertFalse(ExternalVolumePolicy.shouldIncludeVolume(mountPath: "/Volumes/NAS", isLocal: false, isInternal: false, isRemovable: true, isEjectable: true))
        XCTAssertFalse(ExternalVolumePolicy.shouldIncludeVolume(mountPath: "/Volumes/.timemachine/backup", isLocal: true, isInternal: false, isRemovable: true, isEjectable: true))
        XCTAssertFalse(ExternalVolumePolicy.shouldIncludeVolume(mountPath: "/Volumes/Recovery", isLocal: true, isInternal: false, isRemovable: false, isEjectable: false))
        XCTAssertTrue(ExternalVolumePolicy.shouldIncludeVolume(mountPath: "/Volumes/Samsung T7", isLocal: true, isInternal: false, isRemovable: true, isEjectable: true))
    }

    func testNormalizeAndSortPlacesSlowUSB2FirstThenSortsByName() {
        let inputs = [
            ExternalVolumeRawInput(
                id: "fast-z",
                name: "Zebra NVMe",
                mountPath: "/Volumes/Zebra NVMe",
                totalBytes: 2_000_000_000_000,
                availableBytes: 1_000_000_000_000,
                usbSpeedMbps: 10_000,
                busKind: .usb,
                isLocal: true,
                isInternal: false,
                isRemovable: true,
                isEjectable: true
            ),
            ExternalVolumeRawInput(
                id: "fast-a",
                name: "Alpha SSD",
                mountPath: "/Volumes/Alpha SSD",
                totalBytes: 1_000_000_000_000,
                availableBytes: 500_000_000_000,
                usbSpeedMbps: 40_000,
                busKind: .thunderbolt,
                isLocal: true,
                isInternal: false,
                isRemovable: false,
                isEjectable: true
            ),
            ExternalVolumeRawInput(
                id: "slow-usb",
                name: "Slow Flash",
                mountPath: "/Volumes/Slow Flash",
                totalBytes: 128_000_000_000,
                availableBytes: 64_000_000_000,
                usbSpeedMbps: 480,
                busKind: .usb,
                isLocal: true,
                isInternal: false,
                isRemovable: true,
                isEjectable: true
            ),
            ExternalVolumeRawInput(
                id: "internal",
                name: "Macintosh HD",
                mountPath: "/",
                totalBytes: 500_000_000_000,
                availableBytes: 200_000_000_000,
                usbSpeedMbps: nil,
                busKind: .unknown,
                isLocal: true,
                isInternal: true,
                isRemovable: false,
                isEjectable: false
            )
        ]

        let sorted = ExternalVolumePolicy.normalizeAndSort(inputs, ejectingIDs: ["fast-a"])
        XCTAssertEqual(sorted.map(\.id), ["slow-usb", "fast-a", "fast-z"])
        XCTAssertTrue(sorted[0].isSlowUSB2)
        XCTAssertEqual(sorted[0].linkProtocol, "USB 2.0")
        XCTAssertTrue(sorted[1].isEjecting)
        XCTAssertFalse(sorted[2].isSlowUSB2)
    }

    func testFriendlyEjectErrorMessagesForBusyAndPermissionFailures() {
        let busy = ExternalVolumePolicy.friendlyEjectErrorMessage(
            volumeName: "Backup",
            errorDescription: "Resource busy",
            posixCode: 16
        )
        XCTAssertTrue(busy.contains("Backup"))
        XCTAssertTrue(busy.contains("占用"))

        let denied = ExternalVolumePolicy.friendlyEjectErrorMessage(
            volumeName: "WorkDisk",
            errorDescription: "Operation not permitted",
            posixCode: 1
        )
        XCTAssertTrue(denied.contains("WorkDisk"))
        XCTAssertTrue(denied.contains("权限"))
    }

    func testCoordinatorRefreshesAndEjectsVolumes() async {
        let vol1 = ExternalVolumeInfo(id: "v1", name: "Disk 1", mountPath: "/Volumes/Disk 1", totalBytes: 1000, availableBytes: 500)
        let vol2 = ExternalVolumeInfo(id: "v2", name: "Disk 2", mountPath: "/Volumes/Disk 2", totalBytes: 2000, availableBytes: 800)
        let backend = StubExternalVolumeBackend(volumes: [vol1, vol2])
        await backend.setEjectResult(
            VolumeEjectResult(volumeID: "v2", volumeName: "Disk 2", succeeded: false, message: "被占用"),
            for: "v2"
        )

        let coordinator = DeckBarCoordinator(
            displayBackend: MockDisplayBackend(displays: []),
            telemetryBackend: MockTelemetryBackend(snapshot: SystemSnapshot(
                timestamp: Date(), cpuTotal: 0, cpuPerformanceCores: nil, cpuEfficiencyCores: nil,
                memoryUsedBytes: 1, memoryTotalBytes: 2, memoryPressure: .normal,
                diskFreeBytes: 1, diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0,
                cpuTempCelsius: nil, fanRpm: [], systemPowerWatts: nil, netDownBytesPerSec: 0, netUpBytesPerSec: 0
            )),
            powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
            externalVolumeBackend: backend
        )

        let listed = await coordinator.refreshExternalVolumes()
        XCTAssertEqual(listed.map(\.id), ["v1", "v2"])

        let single = await coordinator.ejectExternalVolume(id: "v1")
        XCTAssertEqual(single?.succeeded, true)
        let afterSingle = await coordinator.state.externalVolumes
        XCTAssertEqual(afterSingle.map(\.id), ["v2"])

        let all = await coordinator.ejectAllExternalVolumes()
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all.first?.succeeded, false)
        let afterAll = await coordinator.state.externalVolumes
        XCTAssertEqual(afterAll.map(\.id), ["v2"])
    }
}
