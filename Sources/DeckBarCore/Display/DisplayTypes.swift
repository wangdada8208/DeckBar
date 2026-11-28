public struct DisplayID: RawRepresentable, Hashable, Sendable, Codable {
    public var rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: UInt32) {
        self.rawValue = rawValue
    }
}

public struct NormalizedLevel: Hashable, Sendable, Codable, Comparable, CustomStringConvertible {
    public private(set) var value: Double

    public init(_ value: Double) {
        guard value.isFinite else {
            self.value = 0
            return
        }
        self.value = min(1, max(0, value))
    }

    public static let zero = NormalizedLevel(0)
    public static let one = NormalizedLevel(1)

    public var percent: Int {
        Int((value * 100).rounded())
    }

    public func stepped(by steps: Int, stepSize: Double = 0.05) -> NormalizedLevel {
        NormalizedLevel(value + Double(steps) * stepSize)
    }

    public static func < (lhs: NormalizedLevel, rhs: NormalizedLevel) -> Bool {
        lhs.value < rhs.value
    }

    public var description: String {
        "\(percent)%"
    }
}

public enum DisplayControlMode: String, Hashable, Sendable, Codable {
    case appleNative
    case ddcHardware
    case softwareDimming
}

public enum BuiltInPanelSuppression: String, Hashable, Sendable, Codable {
    case none
    case softwareBlackout
    case minimumBrightness
}

public struct DisplayItem: Identifiable, Hashable, Sendable, Codable {
    public let id: DisplayID
    public let name: String
    public let isBuiltIn: Bool
    public let isOnline: Bool
    public let controlMode: DisplayControlMode
    public var brightness: NormalizedLevel
    public var volume: NormalizedLevel?
    public var isMuted: Bool

    public init(
        id: DisplayID,
        name: String,
        isBuiltIn: Bool,
        isOnline: Bool = true,
        controlMode: DisplayControlMode,
        brightness: NormalizedLevel,
        volume: NormalizedLevel? = nil,
        isMuted: Bool = false
    ) {
        self.id = id
        self.name = name
        self.isBuiltIn = isBuiltIn
        self.isOnline = isOnline
        self.controlMode = controlMode
        self.brightness = brightness
        self.volume = volume
        self.isMuted = isMuted
    }

    public var supportsHardwareDDC: Bool {
        controlMode == .ddcHardware
    }

    public var supportsVolume: Bool {
        volume != nil
    }
}
