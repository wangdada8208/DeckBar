import Foundation

/// Pure two-step arm-and-confirm state machine for destructive inline controls.
///
/// First tap arms confirmation and advances `armGeneration`; a second tap while
/// armed disarms and returns `true` so the caller executes the destructive action.
/// Stale auto-disarm timers are ignored if their generation no longer matches.
public struct InlineConfirmationState: Equatable, Sendable {
    public static let defaultTimeout: Duration = .seconds(3.5)

    public private(set) var isArmed: Bool
    public private(set) var armGeneration: UInt64

    public init(isArmed: Bool = false, armGeneration: UInt64 = 0) {
        self.isArmed = isArmed
        self.armGeneration = armGeneration
    }

    /// Processes a tap on the destructive control.
    /// - Parameter isEnabled: Whether the destructive action is currently permitted.
    /// - Returns: `true` if the tap confirmed an armed state and should execute the action.
    @discardableResult
    public mutating func tap(isEnabled: Bool = true) -> Bool {
        guard isEnabled else {
            disarm()
            return false
        }
        if isArmed {
            disarm()
            return true
        }
        isArmed = true
        armGeneration &+= 1
        return false
    }

    public mutating func disarm() {
        isArmed = false
    }

    public mutating func disarmIfExpired(for generation: UInt64) {
        guard isArmed, armGeneration == generation else { return }
        isArmed = false
    }
}
