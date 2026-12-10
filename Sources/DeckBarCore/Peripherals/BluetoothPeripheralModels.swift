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
        // B-03: out-of-range percents are firmware sentinels (-1 = unknown,
        // 255 = full-scale marker). Clamping them produced a fake 0% or a
        // fake 100%; the model now keeps them untouched so callers can
        // detect the sentinel and treat the value as unknown.
        self.percent = percent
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
        // See BluetoothSubBattery: preserve sentinels as-is; the parser is
        // responsible for rejecting them before construction.
        self.batteryPercent = batteryPercent
        self.subBatteries = subBatteries
        self.isCharging = isCharging
        self.isConnected = isConnected
    }

    /// Headline percent after sentinel screening. The stored value keeps
    /// out-of-range readings verbatim (see init), but derived state must
    /// never treat a firmware sentinel (-1 = unknown, 255 = full-scale)
    /// as a believable charge level.
    public var validBatteryPercent: Int? {
        batteryPercent.flatMap { (0...100).contains($0) ? $0 : nil }
    }

    public var hasValidBatteryReading: Bool {
        validBatteryPercent != nil
            || subBatteries.contains { (0...100).contains($0.percent) }
    }

    public var effectiveBatteryPercent: Int? {
        validBatteryPercent
            ?? subBatteries.lazy.map(\.percent).filter { (0...100).contains($0) }.min()
    }

    public var isLowBattery: Bool {
        guard !isCharging else { return false }
        if let validBatteryPercent, validBatteryPercent <= Self.lowBatteryThreshold {
            return true
        }
        return subBatteries.contains { (0...100).contains($0.percent) && $0.percent <= Self.lowBatteryThreshold }
    }

    public var semanticLevel: BluetoothBatterySemanticLevel {
        if isCharging {
            return .charging
        }
        if isLowBattery {
            return .low
        }
        if hasValidBatteryReading {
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

        if let minor = minorClass?.lowercased(), let category = match(minor, rules: minorClassRules) {
            return category
        }
        return match(name.lowercased(), rules: nameRules) ?? .other
    }

    private static let minorClassRules: [(BluetoothPeripheralCategory, [String])] = [
        (.trackpad, ["trackpad", "touchpad"]),
        (.mouse, ["mouse"]),
        (.keyboard, ["keyboard"]),
        (.headphones, ["headphone", "headset", "audio", "earbud", "loudspeaker"]),
        (.gamepad, ["gamepad", "joystick", "controller"])
    ]

    private static let nameRules: [(BluetoothPeripheralCategory, [String])] = [
        (.trackpad, ["trackpad", "触控板"]),
        (.mouse, ["mouse", "鼠标", "mx master", "mx anywhere", "mx vertical", "lift", "deathadder",
                  "viper", "superlight", "g pro x", "g304", "g502"]),
        (.keyboard, ["keyboard", "keychron", "hhkb", "nuphy", "mx keys", "mx mechanical", "realforce", "键盘"]),
        (.headphones, ["airpods", "beats", "headphone", "headset", "earbud", "earphone", "bose",
                       "sennheiser", "wh-1000xm", "wf-1000xm", "homepod", "耳机"]),
        (.gamepad, ["gamepad", "controller", "dualsense", "dualshock", "xbox", "switch pro", "joy-con", "8bitdo", "手柄"])
    ]

    private static func match(_ text: String, rules: [(BluetoothPeripheralCategory, [String])]) -> BluetoothPeripheralCategory? {
        rules.first { _, terms in terms.contains { text.contains($0) } }?.0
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

            let lhsHasBattery = lhs.hasValidBatteryReading
            let rhsHasBattery = rhs.hasValidBatteryReading
            if lhsHasBattery != rhsHasBattery {
                return lhsHasBattery && !rhsHasBattery
            }

            if lhs.isLowBattery && rhs.isLowBattery {
                let lhsEffective = lhs.effectiveBatteryPercent ?? 100
                let rhsEffective = rhs.effectiveBatteryPercent ?? 100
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
