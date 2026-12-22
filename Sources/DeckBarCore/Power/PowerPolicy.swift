import Foundation

public enum PowerPolicy {
    public static func isModeActive(_ mode: SleepKeepMode, now: Date) -> Bool {
        switch mode {
        case .off:
            false
        case .indefinite, .untilBatteryBelow:
            true
        case .timed(let until):
            until > now
        }
    }

    public static func transitionAction(
        from current: SleepKeepMode,
        to requested: SleepKeepMode,
        now: Date
    ) -> PowerAction? {
        if requested == .off {
            return current == .off ? nil : .releaseSleepPrevention(reason: .userRequest)
        }
        guard isModeActive(requested, now: now) else { return nil }
        return current == requested ? nil : .acquireSleepPrevention(requested)
    }

    public static func autoDisableReason(
        state: PowerKeepState,
        sample: PowerSafetySample
    ) -> PowerAutoDisableReason? {
        guard state.preventIdleSleep != .off else { return nil }

        if let temperature = sample.maxTemperatureCelsius,
            temperature >= state.autoDisableTempCelsius
        {
            return .overTemperature
        }

        if let battery = sample.batteryPercentage,
            sample.isCharging != true,
            battery.value <= state.autoDisableBatteryThreshold.value
        {
            return .lowBattery
        }

        if case .timed(let until) = state.preventIdleSleep, until <= sample.now {
            return .timerExpired
        }

        if case .untilBatteryBelow(let threshold) = state.preventIdleSleep,
            let battery = sample.batteryPercentage,
            sample.isCharging != true,
            battery.value <= threshold.value
        {
            return .lowBattery
        }

        return nil
    }

    public static func releaseReason(for autoDisableReason: PowerAutoDisableReason) -> PowerReleaseReason {
        switch autoDisableReason {
        case .timerExpired: .timerExpired
        case .lowBattery: .lowBattery
        case .overTemperature: .overTemperature
        }
    }
}
