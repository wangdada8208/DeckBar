import Foundation

public enum DeckBarError: Error, LocalizedError, Equatable, Sendable, CustomStringConvertible {
    case backendUnavailable(String)
    case operationFailed(String)
    case unsupported(String)
    case displayNotFound(DisplayID)
    case invalidPowerMode

    public var errorDescription: String? {
        switch self {
        case .backendUnavailable(let message):
            let detail = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty
                ? "相关系统服务暂不可用，请稍后重试。"
                : "相关系统服务暂不可用（\(detail)），请稍后重试。"
        case .operationFailed(let message):
            let detail = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty
                ? "操作执行失败，请稍后重试。"
                : "操作执行失败（\(detail)），请稍后重试。"
        case .unsupported(let message):
            let detail = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty
                ? "当前设备暂不支持此功能。"
                : "当前设备暂不支持此功能（\(detail)）。"
        case .displayNotFound(let id):
            return "未找到目标显示器（ID \(id.rawValue)），可能已断开连接。"
        case .invalidPowerMode:
            return "当前防休眠模式已失效，请重新选择定时或电源策略。"
        }
    }

    public var recoverySuggestion: String? {
        switch self {
        case .backendUnavailable:
            return "请检查相关系统权限或重新连接设备后重试。"
        case .operationFailed:
            return "请稍后重试，或重新识别设备后再次操作。"
        case .unsupported:
            return "请确认外接设备支持 DDC/CI 或在系统设置中检查兼容项。"
        case .displayNotFound:
            return "请点击“重新识别”刷新显示器列表。"
        case .invalidPowerMode:
            return "请重新选择有效的防休眠时长或关闭防休眠。"
        }
    }

    public var description: String {
        errorDescription ?? "操作未能完成，请稍后重试。"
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

public extension DisplayBackend {
    func suppressBuiltInPanel(whileRequested isStillRequested: @Sendable () -> Bool) async throws {
        guard isStillRequested() else { throw CancellationError() }
        try await setBuiltInPanelSuppressed(true)
    }

    func restoreSafetyState() async {}
}

public protocol TelemetryBackend: Sendable {
    func captureSnapshot(using profile: TelemetryRateProfile) async throws -> SystemSnapshot
    func captureSnapshot(using profile: TelemetryRateProfile, demand: TelemetryDemand) async throws -> SystemSnapshot
    func invalidateRateBaselines(for demand: TelemetryDemand) async
}

public extension TelemetryBackend {
    func captureSnapshot(using profile: TelemetryRateProfile, demand: TelemetryDemand) async throws -> SystemSnapshot {
        try await captureSnapshot(using: profile)
    }

    func invalidateRateBaselines(for demand: TelemetryDemand) async {}
}

public protocol PowerBackend: Sendable {
    func setSleepPrevention(_ mode: SleepKeepMode) async throws
    func sleepDisplaysKeepingSystemAwake() async throws
    func batteryStatus() async throws -> BatteryStatus
    func releaseAllAssertions() async throws
}
