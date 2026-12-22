import Foundation

public enum DeckBarError: Error, Equatable, Sendable, CustomStringConvertible {
    case backendUnavailable(String)
    case operationFailed(String)
    case unsupported(String)
    case displayNotFound(DisplayID)
    case invalidPowerMode

    public var description: String {
        switch self {
        case .backendUnavailable(let message): "Backend unavailable: \(message)"
        case .operationFailed(let message): "Operation failed: \(message)"
        case .unsupported(let message): "Unsupported: \(message)"
        case .displayNotFound(let id): "Display not found: \(id.rawValue)"
        case .invalidPowerMode: "The requested power mode is not active"
        }
    }
}

public protocol Clock: Sendable {
    func now() -> Date
}

public struct SystemClock: Clock {
    public init() {}
    public func now() -> Date { Date() }
}

public protocol DisplayBackend: Sendable {
    func listDisplays() async throws -> [DisplayItem]
    func setBrightness(_ level: NormalizedLevel, for displayID: DisplayID) async throws
    func setVolume(_ level: NormalizedLevel, for displayID: DisplayID) async throws
    func setMuted(_ muted: Bool, for displayID: DisplayID) async throws
    func setBuiltInPanelSuppressed(_ suppressed: Bool) async throws
    func suppressBuiltInPanel(whileRequested isStillRequested: @Sendable () -> Bool) async throws
    func restoreSafetyState() async
}

extension DisplayBackend {
    public func suppressBuiltInPanel(whileRequested isStillRequested: @Sendable () -> Bool) async throws {
        guard isStillRequested() else { throw CancellationError() }
        try await setBuiltInPanelSuppressed(true)
    }

    public func restoreSafetyState() async {}
}

public protocol TelemetryBackend: Sendable {
    func captureSnapshot(using profile: TelemetryRateProfile) async throws -> SystemSnapshot
    func captureSnapshot(using profile: TelemetryRateProfile, demand: TelemetryDemand) async throws -> SystemSnapshot
    func invalidateRateBaselines(for demand: TelemetryDemand) async
}

extension TelemetryBackend {
    public func captureSnapshot(using profile: TelemetryRateProfile, demand: TelemetryDemand) async throws
        -> SystemSnapshot
    {
        try await captureSnapshot(using: profile)
    }

    public func invalidateRateBaselines(for demand: TelemetryDemand) async {}
}

public protocol PowerBackend: Sendable {
    func setSleepPrevention(_ mode: SleepKeepMode) async throws
    func sleepDisplaysKeepingSystemAwake() async throws
    func batteryStatus() async throws -> BatteryStatus
    func releaseAllAssertions() async throws
}
