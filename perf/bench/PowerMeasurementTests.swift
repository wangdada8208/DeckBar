#if os(macOS)
import AppKit
import Darwin
import DeckBarCore
import Foundation
import XCTest
@testable import DeckBarMacOS

final class PowerMeasurementTests: XCTestCase {
    @MainActor
    func testMeasure() async throws {
        let scenario = try XCTUnwrap(ProcessInfo.processInfo.environment["DECKBAR_MEASUREMENT_SCENARIO"])
        _ = NSApplication.shared
        UserDefaults.standard.set(true, forKey: "app.hasCompletedOnboarding")
        UserDefaults.standard.set(true, forKey: "clipboard.recordingEnabled")
        UserDefaults.standard.set(false, forKey: "updates.autoCheckEnabled")
        let quotaHub = AgentQuotaHub(providers: MacAgentQuotaProviderFactory.makeDefaultProviders())
        let displayBackend = MacDisplayBackend()
        let model = DeckBarAppModel(
            coordinator: DeckBarCoordinator(
                displayBackend: displayBackend,
                telemetryBackend: MacTelemetryBackend(),
                powerBackend: MacPowerBackend(),
                usbCInspector: UsbCInspectorService(backend: MacUsbCBackend()),
                clamshellBackend: MacClamshellBackend(),
                agentQuotaHub: quotaHub,
                externalVolumeBackend: MacExternalVolumeBackend(),
                bluetoothBatteryBackend: MacBluetoothBatteryBackend()
            ),
            agentQuotaHub: quotaHub,
            quotaNotifier: MeasurementQuotaNotifier(),
            startupDisplayBackend: displayBackend,
            enablesLiveHardwareMonitors: true
        )
        model.showsMenuBarSummary = scenario == "menu" || scenario == "low-power-notification"
        model.enabledMenuBarMetrics = [.cpu, .network]
        let menu = MenuBarController(model: model)
        defer {
            model.stop()
            NSStatusBar.system.removeStatusItem(menu.statusItem)
        }
        model.start()
        if scenario == "network-detail" {
            model.setDisplayedTab(.system)
            model.setPopoverVisible(true)
            model.processDrilldown.setActiveCategory(.network)
        }
        try await Task.sleep(for: .seconds(4))
        if scenario == "sleep-notification" {
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
        }
        if scenario == "low-power-notification" {
            PowerMeasurementCounters.simulatedLowPower = true
            NotificationCenter.default.post(name: .NSProcessInfoPowerStateDidChange, object: ProcessInfo.processInfo)
        }
        try await Task.sleep(for: .milliseconds(100))
        PowerMeasurementCounters.reset()
        let before = try processUsage()
        let start = DispatchTime.now().uptimeNanoseconds
        try await Task.sleep(for: .seconds(17))
        let end = DispatchTime.now().uptimeNanoseconds
        let after = try processUsage()
        let counters = PowerMeasurementCounters.snapshot()
        if scenario == "network-detail" {
            XCTAssertGreaterThan(counters["processScan", default: 0], 0)
        }
        if scenario == "menu" || scenario == "low-power-notification" {
            XCTAssertGreaterThan(counters["telemetry", default: 0], 0)
        }
        if scenario == "sleep-notification" {
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        }
        let usage = try Dictionary(uniqueKeysWithValues: after.map { name, value in
            let prior = try XCTUnwrap(before[name])
            XCTAssertGreaterThanOrEqual(value, prior, name)
            return (name, value - prior)
        })
        var timebase = mach_timebase_info_data_t()
        XCTAssertEqual(mach_timebase_info(&timebase), KERN_SUCCESS)
        XCTAssertGreaterThan(timebase.denom, 0)
        let volume = try URL(fileURLWithPath: "/").resourceValues(forKeys: [
            .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
        ])
        let runtime: [String: Any] = [
            "window_ns": end - start,
            "rusage_deltas": usage,
            "callbacks": counters,
            "memory_page_bytes": getpagesize(),
            "mach_timebase_numerator": timebase.numer,
            "mach_timebase_denominator": timebase.denom,
            "storage_available_bytes": volume.volumeAvailableCapacity.map { $0 as Any } ?? NSNull(),
            "storage_important_usage_bytes": volume.volumeAvailableCapacityForImportantUsage.map { $0 as Any } ?? NSNull(),
            "low_power_reported_by_os": ProcessInfo.processInfo.isLowPowerModeEnabled,
            "simulated_low_power": PowerMeasurementCounters.simulatedLowPower,
            "system_telemetry_published": model.telemetry.snapshot != nil,
            "process_network_status": String(describing: model.processDrilldown.snapshot.networkStatus),
        ]
        let data = try JSONSerialization.data(withJSONObject: runtime, options: [.sortedKeys])
        print("DECKBAR_MEASUREMENT \(String(decoding: data, as: UTF8.self))")
    }

    private func processUsage() throws -> [String: UInt64] {
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        XCTAssertEqual(result, 0)
        var counters = [
            "ri_user_time": usage.ri_user_time,
            "ri_system_time": usage.ri_system_time,
            "ri_pkg_idle_wkups": usage.ri_pkg_idle_wkups,
            "ri_interrupt_wkups": usage.ri_interrupt_wkups,
            "ri_diskio_byteswritten": usage.ri_diskio_byteswritten,
        ]
        var energy = rusage_info_v6()
        let energyResult = withUnsafeMutablePointer(to: &energy) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0)
            }
        }
        if energyResult == 0 { counters["ri_energy_nj"] = energy.ri_energy_nj }
        return counters
    }
}

private struct MeasurementQuotaNotifier: QuotaAlertSending {
    func send(_ alert: QuotaAlert) async -> Bool { false }
}
#endif
