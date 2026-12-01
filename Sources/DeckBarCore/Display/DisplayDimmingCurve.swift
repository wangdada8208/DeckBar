public struct DisplayDimmingPlan: Equatable, Hashable, Sendable, Codable {
    public let hardwareLevel: NormalizedLevel?
    public let overlayAlpha: NormalizedLevel

    public init(hardwareLevel: NormalizedLevel?, overlayAlpha: NormalizedLevel) {
        self.hardwareLevel = hardwareLevel
        self.overlayAlpha = overlayAlpha
    }

    public var usesOverlay: Bool {
        overlayAlpha.value > 0
    }
}

public enum DisplayDimmingCurve {
    public static let ddcHardwareFloor: Double = 0.15

    public static func plan(for level: NormalizedLevel, mode: DisplayControlMode) -> DisplayDimmingPlan {
        switch mode {
        case .softwareDimming:
            return DisplayDimmingPlan(
                hardwareLevel: nil,
                overlayAlpha: NormalizedLevel(1 - level.value)
            )
        case .ddcHardware:
            if level.value <= ddcHardwareFloor {
                return DisplayDimmingPlan(
                    hardwareLevel: .zero,
                    overlayAlpha: NormalizedLevel((ddcHardwareFloor - level.value) / ddcHardwareFloor)
                )
            }
            return DisplayDimmingPlan(
                hardwareLevel: NormalizedLevel((level.value - ddcHardwareFloor) / (1 - ddcHardwareFloor)),
                overlayAlpha: .zero
            )
        case .appleNative:
            return DisplayDimmingPlan(
                hardwareLevel: level,
                overlayAlpha: level.value == 0 ? .one : .zero
            )
        }
    }

    public static func logicalLevel(forHardwareLevel hardwareLevel: NormalizedLevel, mode: DisplayControlMode) -> NormalizedLevel {
        switch mode {
        case .ddcHardware:
            return NormalizedLevel(ddcHardwareFloor + hardwareLevel.value * (1 - ddcHardwareFloor))
        case .appleNative, .softwareDimming:
            return hardwareLevel
        }
    }
}
