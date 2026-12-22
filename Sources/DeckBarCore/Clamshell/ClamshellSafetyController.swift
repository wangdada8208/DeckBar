import Foundation

public enum ClamshellSafetyController {
    public static func decision(for input: ClamshellSafetyInput, config: ClamshellSafetyConfig = ClamshellSafetyConfig()) -> ClamshellSafetyDecision {
        if input.isAppTerminating, config.autoRestoreOnExit {
            if input.currentlyArmed {
                return ClamshellSafetyDecision(
                    action: .disarm(.appTerminating),
                    armingAllowed: false,
                    explanation: CoreL10n.clamshellAppTerminatingDisarm
                )
            }
            return ClamshellSafetyDecision(action: .none, armingAllowed: false, explanation: CoreL10n.clamshellAppTerminatingBlock)
        }

        if input.watchdogDidExpire {
            if input.currentlyArmed {
                return ClamshellSafetyDecision(
                    action: .disarm(.watchdogExpired),
                    armingAllowed: false,
                    explanation: CoreL10n.clamshellLeaseExpiredDisarm
                )
            }
            return ClamshellSafetyDecision(action: .none, armingAllowed: false, explanation: CoreL10n.clamshellLeaseExpiredBlock)
        }

        if let temperature = input.temperatureCelsius, temperature >= config.temperatureThresholdCelsius {
            if input.currentlyArmed {
                return ClamshellSafetyDecision(
                    action: .disarm(.highTemperature(temperature)),
                    armingAllowed: false,
                    explanation: CoreL10n.clamshellTemperatureDisarm(formatTemperature(temperature))
                )
            }
            return ClamshellSafetyDecision(
                action: .none,
                armingAllowed: false,
                explanation: CoreL10n.clamshellTemperatureBlock
            )
        }

        if !input.isOnACPower, let battery = input.batteryPercent, battery <= config.batteryThresholdPercent {
            // Low-battery guard is keyed on AC attach (not the `isCharging`
            // flag): a battery that is discharging below the threshold must
            // restore closed-lid sleep even if firmware reports a stale
            // charging state. AC power alone does not exempt the device
            // from the temperature guard above.
            if input.currentlyArmed {
                return ClamshellSafetyDecision(
                    action: .disarm(.lowBattery(battery)),
                    armingAllowed: false,
                    explanation: CoreL10n.clamshellBatteryDisarm(battery)
                )
            }
            return ClamshellSafetyDecision(
                action: .none,
                armingAllowed: false,
                explanation: CoreL10n.clamshellBatteryBlock
            )
        }

        if !input.requestedEnabled {
            if input.currentlyArmed {
                return ClamshellSafetyDecision(
                    action: .disarm(.manual),
                    armingAllowed: true,
                    explanation: CoreL10n.clamshellUserDisabled
                )
            }
            return ClamshellSafetyDecision(action: .none, armingAllowed: true, explanation: CoreL10n.clamshellCurrentlyOff)
        }

        if input.currentlyArmed {
            return ClamshellSafetyDecision(action: .none, armingAllowed: true, explanation: CoreL10n.clamshellArmedNormal)
        }

        return ClamshellSafetyDecision(action: .arm, armingAllowed: true, explanation: CoreL10n.clamshellReadyToArm)
    }

    private static func formatTemperature(_ value: Double) -> String {
        if value.rounded() == value {
            return String(Int(value.rounded()))
        }
        return String(format: "%.1f", value)
    }
}
