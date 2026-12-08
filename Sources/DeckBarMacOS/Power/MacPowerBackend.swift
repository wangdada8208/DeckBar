#if os(macOS)
import CoreFoundation
import DeckBarCore
import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt

actor MacPowerBackend: PowerBackend {
    private var sleepAssertionID: IOPMAssertionID = 0
    private var activeMode: SleepKeepMode = .off

    deinit {
        if sleepAssertionID != 0 {
            IOPMAssertionRelease(sleepAssertionID)
        }
    }

    func setSleepPrevention(_ mode: SleepKeepMode) async throws {
        if mode == .off {
            releaseAssertion()
            activeMode = .off
            return
        }

        if sleepAssertionID == 0 {
            var newAssertionID = IOPMAssertionID(0)
            let result = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "DeckBar keeps the system running" as CFString,
                &newAssertionID
            )
            guard result == kIOReturnSuccess else {
                throw DeckBarError.operationFailed("IOPMAssertionCreateWithName failed with IOReturn \(result)")
            }
            sleepAssertionID = newAssertionID
        }
        activeMode = mode
    }

    func sleepDisplaysKeepingSystemAwake() async throws {
        if sleepAssertionID == 0 {
            try await setSleepPrevention(activeMode == .off ? .indefinite : activeMode)
        }

        var lastError: (any Error)?
        for method in DisplaySleepSequencePlanner.hardwareMethodOrder {
            switch method {
            case .pmsetDisplaySleepNow:
                do {
                    try runDisplaySleepCommand()
                    return
                } catch {
                    lastError = error
                }
            case .ioDisplayWranglerIdleFallback:
                if requestDisplaySleepThroughDisplayWrangler() {
                    return
                }
                lastError = DeckBarError.operationFailed("IODisplayWrangler IORequestIdle failed")
            }
        }
        throw lastError ?? DeckBarError.operationFailed("No display sleep method succeeded")
    }

    func batteryStatus() async throws -> BatteryStatus {
        let snapshot = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let providingSource = IOPSGetProvidingPowerSourceType(snapshot).takeUnretainedValue() as String
        let isOnAC = providingSource == kIOPSACPowerValue
        let sources = IOPSCopyPowerSourcesList(snapshot).takeRetainedValue() as [CFTypeRef]

        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(snapshot, source).takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }

            let current = intValue(description[kIOPSCurrentCapacityKey])
            let maximum = intValue(description[kIOPSMaxCapacityKey])
            let percentage: BatteryPercentage?
            if let current, let maximum, maximum > 0 {
                percentage = BatteryPercentage(clamping: Int((Double(current) * 100 / Double(maximum)).rounded()))
            } else if let current {
                percentage = BatteryPercentage(clamping: current)
            } else {
                percentage = nil
            }
            let smartBattery = MacIORegistry.properties(matchingServiceClass: "AppleSmartBattery").first
            let amperage = (smartBattery?["InstantAmperage"] as? NSNumber)?.int64Value
            let voltage = (smartBattery?["Voltage"] as? NSNumber)?.uint64Value
            let watts = amperage.flatMap { current in
                voltage.map { BatteryTelemetry.watts(signedMilliamps: current, millivolts: $0) }
            }
            let rawCapacity = (smartBattery?["AppleRawMaxCapacity"] as? NSNumber)?.uint64Value
            let designCapacity = (smartBattery?["DesignCapacity"] as? NSNumber)?.uint64Value
            let health = BatteryTelemetry.healthFraction(maximum: rawCapacity ?? 0, design: designCapacity ?? 0)
            return BatteryStatus(
                percentage: percentage,
                isCharging: description[kIOPSIsChargingKey] as? Bool ?? false,
                isOnACPower: isOnAC,
                powerWatts: watts,
                healthFraction: health
            )
        }

        return BatteryStatus(percentage: nil, isCharging: false, isOnACPower: isOnAC)
    }

    func releaseAllAssertions() async throws {
        releaseAssertion()
        activeMode = .off
    }

    private func releaseAssertion() {
        guard sleepAssertionID != 0 else { return }
        IOPMAssertionRelease(sleepAssertionID)
        sleepAssertionID = 0
    }

    private func requestDisplaySleepThroughDisplayWrangler() -> Bool {
        let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IOService:/IOResources/IODisplayWrangler")
        guard entry != IO_OBJECT_NULL else { return false }
        let result = IORegistryEntrySetCFProperty(entry, "IORequestIdle" as CFString, kCFBooleanTrue)
        IOObjectRelease(entry)
        return result == kIOReturnSuccess
    }

    private func runDisplaySleepCommand() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["displaysleepnow"]
        process.standardInput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw DeckBarError.operationFailed("pmset displaysleepnow exited with status \(process.terminationStatus)")
        }
    }

    private func intValue(_ value: Any?) -> Int? {
        if let value = value as? Int { return value }
        if let value = value as? NSNumber { return value.intValue }
        return nil
    }
}
#endif
