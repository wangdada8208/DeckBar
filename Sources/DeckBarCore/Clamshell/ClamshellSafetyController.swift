import Foundation

public enum ClamshellSafetyController {
    public static func decision(for input: ClamshellSafetyInput, config: ClamshellSafetyConfig = ClamshellSafetyConfig()) -> ClamshellSafetyDecision {
        if input.isAppTerminating, config.autoRestoreOnExit {
            if input.currentlyArmed {
                return ClamshellSafetyDecision(
                    action: .disarm(.appTerminating),
                    armingAllowed: false,
                    explanation: "应用正在退出，自动恢复盒盖休眠。"
                )
            }
            return ClamshellSafetyDecision(action: .none, armingAllowed: false, explanation: "应用正在退出，不允许启用盒盖不休眠。")
        }

        if input.watchdogDidExpire {
            if input.currentlyArmed {
                return ClamshellSafetyDecision(
                    action: .disarm(.watchdogExpired),
                    armingAllowed: false,
                    explanation: "主应用心跳租约已过期，自动恢复盒盖休眠。"
                )
            }
            return ClamshellSafetyDecision(action: .none, armingAllowed: false, explanation: "主应用心跳租约已过期，不允许启用。")
        }

        if let temperature = input.temperatureCelsius, temperature >= config.temperatureThresholdCelsius {
            if input.currentlyArmed {
                return ClamshellSafetyDecision(
                    action: .disarm(.highTemperature(temperature)),
                    armingAllowed: false,
                    explanation: "温度达到 \(formatTemperature(temperature))°C，无论是否接电源都必须恢复盒盖休眠。"
                )
            }
            return ClamshellSafetyDecision(
                action: .none,
                armingAllowed: false,
                explanation: "温度达到阈值，禁止启用盒盖不休眠。"
            )
        }

        if !input.isOnACPower, let battery = input.batteryPercent, battery <= config.batteryThresholdPercent {
            if input.currentlyArmed {
                return ClamshellSafetyDecision(
                    action: .disarm(.lowBattery(battery)),
                    armingAllowed: false,
                    explanation: "未接电源且电量为 \(battery)%，自动恢复盒盖休眠。"
                )
            }
            return ClamshellSafetyDecision(
                action: .none,
                armingAllowed: false,
                explanation: "未接电源且电量低于阈值，禁止启用盒盖不休眠。"
            )
        }

        if !input.requestedEnabled {
            if input.currentlyArmed {
                return ClamshellSafetyDecision(
                    action: .disarm(.manual),
                    armingAllowed: true,
                    explanation: "用户已关闭盒盖不休眠。"
                )
            }
            return ClamshellSafetyDecision(action: .none, armingAllowed: true, explanation: "盒盖不休眠当前关闭。")
        }

        if input.currentlyArmed {
            return ClamshellSafetyDecision(action: .none, armingAllowed: true, explanation: "盒盖不休眠已启用，且安全条件正常。")
        }

        return ClamshellSafetyDecision(action: .arm, armingAllowed: true, explanation: "安全条件满足，可以启用盒盖不休眠。")
    }

    private static func formatTemperature(_ value: Double) -> String {
        if value.rounded() == value {
            return String(Int(value.rounded()))
        }
        return String(format: "%.1f", value)
    }

    public static func watchdogDidExpire(lastHeartbeatAt: Date?, now: Date, leaseSeconds: Int) -> Bool {
        guard leaseSeconds > 0, let lastHeartbeatAt else { return false }
        return now.timeIntervalSince(lastHeartbeatAt) >= TimeInterval(leaseSeconds)
    }
}
