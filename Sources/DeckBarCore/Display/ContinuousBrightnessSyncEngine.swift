import Foundation

public struct ContinuousBrightnessSyncEngine: Equatable, Sendable {
    public static let defaultDeltaThreshold: Double = 0.01

    public let deltaThreshold: Double
    public private(set) var lastSyncedBrightness: NormalizedLevel?

    public init(deltaThreshold: Double = ContinuousBrightnessSyncEngine.defaultDeltaThreshold) {
        self.deltaThreshold = max(0, deltaThreshold)
    }

    public mutating func reset() {
        lastSyncedBrightness = nil
    }

    /// Evaluates whether external displays should be synchronized to the
    /// current built-in display brightness.
    ///
    /// Returns the target `NormalizedLevel` to sync, or `nil` when auto-sync
    /// is disabled, paused due to blackout or sleep, no external display is
    /// online, or the brightness delta is below `deltaThreshold`.
    public mutating func evaluate(
        builtInBrightness: NormalizedLevel?,
        isEnabled: Bool,
        isBlackoutActive: Bool,
        isSuspended: Bool,
        hasOnlineExternalDisplay: Bool
    ) -> NormalizedLevel? {
        guard isEnabled else {
            lastSyncedBrightness = nil
            return nil
        }
        guard !isBlackoutActive, !isSuspended, hasOnlineExternalDisplay, let builtInBrightness else {
            return nil
        }
        if let lastSyncedBrightness,
           abs(builtInBrightness.value - lastSyncedBrightness.value) < deltaThreshold {
            return nil
        }
        lastSyncedBrightness = builtInBrightness
        return builtInBrightness
    }
}
