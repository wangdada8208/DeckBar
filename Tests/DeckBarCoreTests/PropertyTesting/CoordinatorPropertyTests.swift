import DeckBarCore
import Foundation
import XCTest

final class CoordinatorPropertyTests: XCTestCase, @unchecked Sendable {
    // v0.2.0 4c9c7c5: one USB-C scan must publish a coherent result to the coordinator.
    @MainActor
    func testUSBCScanPublishesSameSnapshotThatCallerReceives() async {
        await assertAsyncProperty(
            generator: { $0.array(0...8) { $0.int(1...40) } },
            shrink: PropertyShrink.array,
            check: { [self] speeds in
                let devices = speeds.enumerated().map { index, speed in
                    UsbCUSBDeviceRecord(
                        name: "Drive \(index)", physicalPortKey: "port-\(index)", speedMbps: speed * 1000)
                }
                let usb = UsbCInspectorService(backend: IntegrationUsbCBackend(input: .init(usbDevices: devices)))
                let telemetry = MockTelemetryBackend(snapshot: snapshot(temperature: 45))
                let coordinator = makeCoordinator(telemetry: telemetry, usb: usb)
                let returned = await coordinator.refreshUsbCPorts()
                let state = await coordinator.state
                return returned == state.usbCPorts && state.usbCError == nil
                    && Set(returned.map(\.id)) == Set(devices.compactMap(\.physicalPortKey))
                    && Set(returned.compactMap(\.connectedDeviceName)) == Set(devices.map(\.name))
            }
        )
    }

    // v0.4.0 2107301: refreshing helper readiness must preserve the install attempt's status.
    @MainActor
    func testInstallFeedbackSurvivesReadinessRefresh() async {
        await assertAsyncProperty(
            generator: { $0.string() }, shrink: PropertyShrink.string,
            check: { [self] detail in
                let telemetry = MockTelemetryBackend(snapshot: snapshot(temperature: 45))
                let failure = ClamshellHelperStatus.unavailable("Installer \(detail)")
                let coordinator = makeCoordinator(
                    telemetry: telemetry, clamshell: TestClamshellInstaller(status: failure))
                let result = await coordinator.installClamshellHelper()
                let state = await coordinator.state
                return result == failure && state.clamshellHelperStatus == .ready
            }
        )
    }

    // v0.5.0 19d73c3: idle telemetry may omit temperature, so enable must sample it before arming.
    @MainActor
    func testIdleClamshellChecksTemperatureBeforeTryingToArm() async {
        let threshold = Int(ClamshellSafetyConfig().temperatureThresholdCelsius)
        await assertAsyncProperty(
            generator: { $0.int(-15...15) }, shrink: PropertyShrink.int,
            check: { [self] offset in
                let temperature = Double(threshold + offset)
                let telemetry = MockTelemetryBackend(snapshot: snapshot(temperature: temperature))
                let helper = IntegrationClamshellBackend()
                let coordinator = makeCoordinator(telemetry: telemetry, clamshell: helper)
                await coordinator.setClamshellEnabled(true)
                let profiles = await telemetry.requestedProfiles
                let writes = await helper.writes
                let state = await coordinator.state
                return profiles == [.backgroundTemperature] && state.telemetry?.cpuTempCelsius == temperature
                    && writes == (offset < 0 ? [true] : []) && state.clamshellArmed == (offset < 0)
            }
        )
    }

    private func makeCoordinator(
        telemetry: MockTelemetryBackend, usb: UsbCInspectorService? = nil,
        clamshell: (any ClamshellBackend)? = nil
    ) -> DeckBarCoordinator {
        DeckBarCoordinator(
            displayBackend: MockDisplayBackend(displays: []), telemetryBackend: telemetry,
            powerBackend: MockPowerBackend(battery: .init(percentage: nil, isCharging: false, isOnACPower: true)),
            usbCInspector: usb, clamshellBackend: clamshell)
    }

    private func snapshot(temperature: Double) -> SystemSnapshot {
        SystemSnapshot(
            timestamp: Date(timeIntervalSince1970: 0), cpuTotal: 0.2, cpuPerformanceCores: nil, cpuEfficiencyCores: nil,
            memoryUsedBytes: 1, memoryTotalBytes: 2, memoryPressure: .normal, diskFreeBytes: 1, diskReadBytesPerSec: 0,
            diskWriteBytesPerSec: 0, cpuTempCelsius: temperature, fanRpm: [], systemPowerWatts: nil,
            netDownBytesPerSec: 0, netUpBytesPerSec: 0)
    }
}

private struct TestClamshellInstaller: ClamshellBackend {
    let status: ClamshellHelperStatus
    func helperStatus() -> ClamshellHelperStatus { .ready }
    func installHelper() -> ClamshellHelperStatus { status }
    func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?) {
        (true, nil)
    }
    func disarmSafely() async -> Bool { true }
}
