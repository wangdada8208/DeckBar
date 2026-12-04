import Foundation

public struct MouseScrollSettings: Equatable, Sendable, Codable {
    public static let minimumStrength: Double = 0.6
    public static let maximumStrength: Double = 1.8
    public static let defaultStrength: Double = 1.0

    public var reverseExternalMouseScroll: Bool
    public var smoothMouseScrollEnabled: Bool
    public var smoothScrollStrength: Double

    public init(
        reverseExternalMouseScroll: Bool = false,
        smoothMouseScrollEnabled: Bool = false,
        smoothScrollStrength: Double = MouseScrollSettings.defaultStrength
    ) {
        self.reverseExternalMouseScroll = reverseExternalMouseScroll
        self.smoothMouseScrollEnabled = smoothMouseScrollEnabled
        self.smoothScrollStrength = Self.clampStrength(smoothScrollStrength)
    }

    public var requiresEventTap: Bool {
        reverseExternalMouseScroll || smoothMouseScrollEnabled
    }

    public static func clampStrength(_ value: Double) -> Double {
        guard value.isFinite else { return defaultStrength }
        return min(maximumStrength, max(minimumStrength, value))
    }
}

public enum ScrollWheelEventTag {
    public static let syntheticMagic: Int64 = 0x444B_5343_524F_4C4C
}

public struct ScrollWheelEventInput: Equatable, Sendable {
    public let deltaX: Double
    public let deltaY: Double
    public let isContinuous: Bool
    public let scrollPhase: Int64
    public let momentumPhase: Int64
    public let isSynthetic: Bool

    public init(
        deltaX: Double,
        deltaY: Double,
        isContinuous: Bool,
        scrollPhase: Int64 = 0,
        momentumPhase: Int64 = 0,
        isSynthetic: Bool = false
    ) {
        self.deltaX = deltaX
        self.deltaY = deltaY
        self.isContinuous = isContinuous
        self.scrollPhase = scrollPhase
        self.momentumPhase = momentumPhase
        self.isSynthetic = isSynthetic
    }
}

public enum ScrollWheelDecision: Equatable, Sendable {
    case passThrough
    case emitImmediately(deltaX: Double, deltaY: Double)
    case enqueueSmooth(deltaX: Double, deltaY: Double)
}

public enum ScrollWheelProcessor {
    public static func isTrackpadOrContinuous(_ event: ScrollWheelEventInput) -> Bool {
        event.isContinuous || event.scrollPhase != 0 || event.momentumPhase != 0
    }

    public static func decide(
        event: ScrollWheelEventInput,
        settings: MouseScrollSettings
    ) -> ScrollWheelDecision {
        guard !event.isSynthetic else { return .passThrough }
        guard settings.requiresEventTap else { return .passThrough }
        guard !isTrackpadOrContinuous(event) else { return .passThrough }
        guard event.deltaX != 0 || event.deltaY != 0 else { return .passThrough }

        let sign: Double = settings.reverseExternalMouseScroll ? -1.0 : 1.0
        let adjustedX = event.deltaX * sign
        let adjustedY = event.deltaY * sign

        if settings.smoothMouseScrollEnabled {
            return .enqueueSmooth(deltaX: adjustedX, deltaY: adjustedY)
        }
        return .emitImmediately(deltaX: adjustedX, deltaY: adjustedY)
    }
}

public struct SmoothScrollStep: Equatable, Sendable {
    public let deltaX: Double
    public let deltaY: Double
    public let shouldContinue: Bool

    public init(deltaX: Double, deltaY: Double, shouldContinue: Bool) {
        self.deltaX = deltaX
        self.deltaY = deltaY
        self.shouldContinue = shouldContinue
    }
}

public struct SmoothScrollEngine: Equatable, Sendable {
    public static let pixelsPerDiscreteNotch: Double = 36.0
    public static let maxDeltaTimeSeconds: Double = 1.0 / 20.0
    public static let minDeltaTimeSeconds: Double = 1.0 / 240.0
    public static let stopEpsilon: Double = 0.25
    public static let maxPendingPixels: Double = 1200.0

    public private(set) var remainingX: Double = 0
    public private(set) var remainingY: Double = 0

    public init() {}

    public var isIdle: Bool {
        remainingX == 0 && remainingY == 0
    }

    public mutating func reset() {
        remainingX = 0
        remainingY = 0
    }

    public mutating func enqueue(deltaX: Double, deltaY: Double, strength: Double = MouseScrollSettings.defaultStrength) {
        _ = MouseScrollSettings.clampStrength(strength)
        Self.accumulate(remaining: &remainingX, addedPixels: deltaX * Self.pixelsPerDiscreteNotch)
        Self.accumulate(remaining: &remainingY, addedPixels: deltaY * Self.pixelsPerDiscreteNotch)
    }

    public mutating func tick(dt: Double, strength: Double = MouseScrollSettings.defaultStrength) -> SmoothScrollStep {
        let clampedDT = min(
            Self.maxDeltaTimeSeconds,
            max(Self.minDeltaTimeSeconds, dt.isFinite ? dt : Self.minDeltaTimeSeconds)
        )
        let clampedStrength = MouseScrollSettings.clampStrength(strength)
        let alpha = 1.0 - exp(-(16.0 / clampedStrength) * clampedDT)

        let stepX = Self.consumeAxis(&remainingX, alpha: alpha)
        let stepY = Self.consumeAxis(&remainingY, alpha: alpha)
        let shouldContinue = remainingX != 0 || remainingY != 0
        return SmoothScrollStep(deltaX: stepX, deltaY: stepY, shouldContinue: shouldContinue)
    }

    private static func accumulate(remaining: inout Double, addedPixels: Double) {
        guard addedPixels.isFinite, addedPixels != 0 else { return }
        if (remaining > 0 && addedPixels < 0) || (remaining < 0 && addedPixels > 0) {
            remaining = 0
        }
        remaining = min(maxPendingPixels, max(-maxPendingPixels, remaining + addedPixels))
    }

    private static func consumeAxis(_ remaining: inout Double, alpha: Double) -> Double {
        guard remaining != 0 else { return 0 }
        if abs(remaining) <= stopEpsilon {
            let finalStep = remaining
            remaining = 0
            return finalStep
        }
        let step = remaining * alpha
        remaining -= step
        if abs(remaining) <= stopEpsilon {
            let total = step + remaining
            remaining = 0
            return total
        }
        return step
    }
}
