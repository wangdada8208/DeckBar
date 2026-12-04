import Foundation

public enum BluetoothPeripheralCategory: String, Equatable, Sendable, Codable, CaseIterable {
    case mouse
    case keyboard
    case trackpad
    case headphones
    case gamepad
    case other

    var sortPriority: Int {
        switch self {
        case .mouse: 0
        case .keyboard: 1
        case .trackpad: 2
        case .headphones: 3
        case .gamepad: 4
        case .other: 5
        }
    }
}

public struct BluetoothSubBattery: Equatable, Sendable, Codable {
    public let label: String
    public let percent: Int

    public init(label: String, percent: Int) {
        self.label = label
        self.percent = min(100, max(0, percent))
    }
}

public enum BluetoothBatterySemanticLevel: String, Equatable, Sendable {
    case charging
    case low
    case normal
    case unknown
}

public struct BluetoothPeripheralBattery: Identifiable, Equatable, Sendable, Codable {
    public static let lowBatteryThreshold = 20

    public let id: String
    public let name: String
    public let category: BluetoothPeripheralCategory
    public let batteryPercent: Int?
    public let subBatteries: [BluetoothSubBattery]
    public let isCharging: Bool
    public let isConnected: Bool

    public init(
        id: String,
        name: String,
        category: BluetoothPeripheralCategory,
        batteryPercent: Int?,
        subBatteries: [BluetoothSubBattery] = [],
        isCharging: Bool = false,
        isConnected: Bool = true
    ) {
        self.id = id
        self.name = name
        self.category = category
        self.batteryPercent = batteryPercent.map { min(100, max(0, $0)) }
        self.subBatteries = subBatteries
        self.isCharging = isCharging
        self.isConnected = isConnected
    }

    public var isLowBattery: Bool {
        guard !isCharging else { return false }
        if let batteryPercent, batteryPercent <= Self.lowBatteryThreshold {
            return true
        }
        return subBatteries.contains { $0.percent <= Self.lowBatteryThreshold }
    }

    public var semanticLevel: BluetoothBatterySemanticLevel {
        if isCharging {
            return .charging
        }
        if isLowBattery {
            return .low
        }
        if batteryPercent != nil || !subBatteries.isEmpty {
            return .normal
        }
        return .unknown
    }
}

public struct BluetoothConnectedDeviceRecord: Equatable, Sendable {
    public let id: String
    public let name: String
    public let address: String?
    public let minorClass: String?
    public let isConnected: Bool

    public init(
        id: String,
        name: String,
        address: String? = nil,
        minorClass: String? = nil,
        isConnected: Bool = true
    ) {
        self.id = id
        self.name = name
        self.address = address
        self.minorClass = minorClass
        self.isConnected = isConnected
    }
}

public enum BluetoothPeripheralClassifier {
    public static func classify(
        name: String,
        minorClass: String? = nil,
        hidUsagePage: Int? = nil,
        hidUsage: Int? = nil
    ) -> BluetoothPeripheralCategory {
        if hidUsagePage == 0x01 {
            switch hidUsage {
            case 0x02:
                return .mouse
            case 0x04, 0x05:
                return .gamepad
            case 0x06, 0x07:
                return .keyboard
            default:
                break
            }
        }

        if let minor = minorClass?.lowercased() {
            if minor.contains("trackpad") || minor.contains("touchpad") {
                return .trackpad
            }
            if minor.contains("mouse") {
                return .mouse
            }
            if minor.contains("keyboard") {
                return .keyboard
            }
            if minor.contains("headphone") || minor.contains("headset") || minor.contains("audio") || minor.contains("earbud") || minor.contains("loudspeaker") {
                return .headphones
            }
            if minor.contains("gamepad") || minor.contains("joystick") || minor.contains("controller") {
                return .gamepad
            }
        }

        let lowered = name.lowercased()
        if lowered.contains("trackpad") || lowered.contains("触控板") {
            return .trackpad
        }
        if lowered.contains("mouse")
            || lowered.contains("鼠标")
            || lowered.contains("mx master")
            || lowered.contains("mx anywhere")
            || lowered.contains("mx vertical")
            || lowered.contains("lift")
            || lowered.contains("deathadder")
            || lowered.contains("viper")
            || lowered.contains("superlight")
            || lowered.contains("g pro x")
            || lowered.contains("g304")
            || lowered.contains("g502") {
            return .mouse
        }
        if lowered.contains("keyboard")
            || lowered.contains("keychron")
            || lowered.contains("hhkb")
            || lowered.contains("nuphy")
            || lowered.contains("mx keys")
            || lowered.contains("mx mechanical")
            || lowered.contains("realforce")
            || lowered.contains("键盘") {
            return .keyboard
        }
        if lowered.contains("airpods")
            || lowered.contains("beats")
            || lowered.contains("headphone")
            || lowered.contains("headset")
            || lowered.contains("earbud")
            || lowered.contains("earphone")
            || lowered.contains("bose")
            || lowered.contains("sennheiser")
            || lowered.contains("wh-1000xm")
            || lowered.contains("wf-1000xm")
            || lowered.contains("homepod")
            || lowered.contains("耳机") {
            return .headphones
        }
        if lowered.contains("gamepad")
            || lowered.contains("controller")
            || lowered.contains("dualsense")
            || lowered.contains("dualshock")
            || lowered.contains("xbox")
            || lowered.contains("switch pro")
            || lowered.contains("joy-con")
            || lowered.contains("8bitdo")
            || lowered.contains("手柄") {
            return .gamepad
        }
        return .other
    }

    public static func symbolName(for category: BluetoothPeripheralCategory) -> String {
        switch category {
        case .mouse: "computermouse"
        case .keyboard: "keyboard"
        case .trackpad: "rectangle.and.hand.point.up.left"
        case .headphones: "headphones"
        case .gamepad: "gamecontroller"
        case .other: "dot.radiowaves.left.and.right"
        }
    }

    public static func batterySymbolName(percent: Int?, isCharging: Bool) -> String {
        if isCharging {
            return "bolt.fill"
        }
        guard let percent else {
            return "battery.25"
        }
        if percent >= 75 { return "battery.100" }
        if percent >= 50 { return "battery.75" }
        if percent >= 25 { return "battery.50" }
        if percent >= 10 { return "battery.25" }
        return "battery.0"
    }

    public static func sort(_ devices: [BluetoothPeripheralBattery]) -> [BluetoothPeripheralBattery] {
        devices.sorted { lhs, rhs in
            if lhs.isLowBattery != rhs.isLowBattery {
                return lhs.isLowBattery && !rhs.isLowBattery
            }

            let lhsHasBattery = lhs.batteryPercent != nil || !lhs.subBatteries.isEmpty
            let rhsHasBattery = rhs.batteryPercent != nil || !rhs.subBatteries.isEmpty
            if lhsHasBattery != rhsHasBattery {
                return lhsHasBattery && !rhsHasBattery
            }

            if lhs.isLowBattery && rhs.isLowBattery {
                let lhsEffective = lhs.batteryPercent ?? lhs.subBatteries.map(\.percent).min() ?? 100
                let rhsEffective = rhs.batteryPercent ?? rhs.subBatteries.map(\.percent).min() ?? 100
                if lhsEffective != rhsEffective {
                    return lhsEffective < rhsEffective
                }
            }

            if lhs.category.sortPriority != rhs.category.sortPriority {
                return lhs.category.sortPriority < rhs.category.sortPriority
            }

            let nameOrder = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            return lhs.id < rhs.id
        }
    }
}

public protocol BluetoothBatteryBackend: Sendable {
    func collectConnectedBatteries(allowAudioFallback: Bool) async -> [BluetoothPeripheralBattery]
}
