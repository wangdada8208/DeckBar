#if os(macOS)
import Foundation
import DeckBarCore

public enum DeckBarPowerHelperError: Error, Equatable, Sendable {
    case invalidLeaseSeconds
    case pmsetFailed(terminationStatus: Int32)
}

extension DeckBarPowerHelperError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidLeaseSeconds:
            return "心跳租约秒数必须大于 0。"
        case .pmsetFailed(let terminationStatus):
            return "pmset 执行失败，退出码 \(terminationStatus)。"
        }
    }
}

public final class DeckBarPowerHelper: NSObject, ClamshellHelperProtocol {
    public typealias PmsetRunner = @Sendable (PmsetCommand) throws -> Void

    private let pmsetRunner: PmsetRunner
    private let watchdogQueue = DispatchQueue(label: "DeckBar.PowerHelper.Watchdog")
    private var watchdogTimer: DispatchSourceTimer?
    private var leaseExpiresAt: Date?

    public override init() {
        self.pmsetRunner = DeckBarPowerHelper.runPmsetCommand
        super.init()
    }

    init(pmsetRunner: @escaping PmsetRunner) {
        self.pmsetRunner = pmsetRunner
        super.init()
    }

    deinit {
        watchdogTimer?.cancel()
    }

    public func setDisableSleep(_ enabled: Bool, leaseSeconds: Int, reply: @escaping (Bool, String?) -> Void) {
        guard !enabled || leaseSeconds > 0 else {
            reply(false, DeckBarPowerHelperError.invalidLeaseSeconds.localizedDescription)
            return
        }
        do {
            try watchdogQueue.sync {
                try pmsetRunner(PmsetCommandPolicy.command(enabled: enabled))
                leaseExpiresAt = enabled ? Date().addingTimeInterval(TimeInterval(leaseSeconds)) : nil
                scheduleWatchdog(at: leaseExpiresAt)
            }
            reply(true, nil)
        } catch {
            reply(false, error.localizedDescription)
        }
    }

    public func heartbeat(leaseSeconds: Int, reply: @escaping (Bool) -> Void) {
        let renewed = watchdogQueue.sync {
            guard leaseSeconds > 0, leaseExpiresAt != nil else { return false }
            leaseExpiresAt = Date().addingTimeInterval(TimeInterval(leaseSeconds))
            scheduleWatchdog(at: leaseExpiresAt)
            return true
        }
        reply(renewed)
    }

    public func queryStatus(reply: @escaping (NSDictionary) -> Void) {
        let status = watchdogQueue.sync {
            [
                "disableSleepEnabled": leaseExpiresAt != nil,
                "leaseExpiresAt": leaseExpiresAt?.timeIntervalSince1970 ?? 0,
                "watchdogArmed": watchdogTimer != nil
            ] as NSDictionary
        }
        reply(status)
    }

    private func scheduleWatchdog(at deadline: Date?) {
        watchdogTimer?.cancel()
        watchdogTimer = nil
        guard let deadline else { return }
        let timer = DispatchSource.makeTimerSource(queue: watchdogQueue)
        timer.schedule(deadline: .now() + max(0.1, deadline.timeIntervalSinceNow))
        timer.setEventHandler { [weak self] in self?.watchdogDidExpire() }
        watchdogTimer = timer
        timer.resume()
    }

    private func watchdogDidExpire() {
        guard let expiresAt = leaseExpiresAt else { return }
        guard Date() >= expiresAt else {
            scheduleWatchdog(at: expiresAt)
            return
        }
        do {
            try pmsetRunner(PmsetCommandPolicy.command(enabled: false))
            leaseExpiresAt = nil
            scheduleWatchdog(at: nil)
        } catch {
            scheduleWatchdog(at: Date().addingTimeInterval(2))
        }
    }

    private static func runPmsetCommand(command: PmsetCommand) throws {
        let validatedCommand = try PmsetCommandPolicy.validatedCommand(
            executablePath: command.executablePath,
            arguments: command.arguments
        )
        let process = Process()
        process.executableURL = URL(fileURLWithPath: validatedCommand.executablePath)
        process.arguments = validatedCommand.arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw DeckBarPowerHelperError.pmsetFailed(terminationStatus: process.terminationStatus)
        }
    }
}

extension DeckBarPowerHelper: @unchecked Sendable {}
#endif
