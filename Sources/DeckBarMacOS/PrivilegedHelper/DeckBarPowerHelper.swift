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
            return "心跳租约秒数必须在 \(ClamshellLeasePolicy.minimumLeaseSeconds)…\(ClamshellLeasePolicy.maximumLeaseSeconds) 秒之间。"
        case .pmsetFailed(let terminationStatus):
            return "pmset 执行失败，退出码 \(terminationStatus)。"
        }
    }
}

public final class DeckBarPowerHelper: NSObject, ClamshellHelperProtocol {
    public typealias PmsetRunner = @Sendable (PmsetCommand) throws -> Void
    public typealias PmsetOutputRunner = @Sendable (PmsetCommand) throws -> String

    /// Bounded retries for a failed watchdog disarm before giving up and
    /// surfacing the real pmset state through `queryStatus`.
    static let watchdogRetryLimit = 5
    static let watchdogRetryIntervalSeconds: TimeInterval = 2

    private let pmsetRunner: PmsetRunner
    private let pmsetOutputRunner: PmsetOutputRunner
    private let watchdogQueue = DispatchQueue(label: "DeckBar.PowerHelper.Watchdog")
    private var watchdogTimer: DispatchSourceTimer?
    private var leaseExpiresAt: Date?
    private var watchdogRetryCount = 0

    public override init() {
        self.pmsetRunner = DeckBarPowerHelper.runPmsetCommand
        self.pmsetOutputRunner = DeckBarPowerHelper.runPmsetCommandCapturingOutput
        super.init()
        clearOrphanedDisableSleepState()
    }

    init(pmsetRunner: @escaping PmsetRunner) {
        self.pmsetRunner = pmsetRunner
        self.pmsetOutputRunner = { _ in "" }
        super.init()
    }

    init(pmsetRunner: @escaping PmsetRunner, pmsetOutputRunner: @escaping PmsetOutputRunner) {
        self.pmsetRunner = pmsetRunner
        self.pmsetOutputRunner = pmsetOutputRunner
        super.init()
        clearOrphanedDisableSleepState()
    }

    deinit {
        // `watchdogTimer` is only touched on `watchdogQueue`; cancel there
        // instead of racing the queue from an arbitrary deinit thread.
        // (Deinit cannot use `sync` on a queue that may be mid-teardown
        // in theory, but `watchdogQueue` is a stored property released
        // after deinit, and queue blocks hold `self` strongly, so no
        // block can still be running against a deinit-ing instance.)
        watchdogQueue.sync { [watchdogTimer] in
            watchdogTimer?.cancel()
        }
    }

    public func setDisableSleep(_ enabled: Bool, leaseSeconds: Int, reply: @escaping (Bool, String?) -> Void) {
        guard !enabled || ClamshellLeasePolicy.isValidLeaseSeconds(leaseSeconds) else {
            reply(false, DeckBarPowerHelperError.invalidLeaseSeconds.localizedDescription)
            return
        }
        do {
            try watchdogQueue.sync {
                try pmsetRunner(PmsetCommandPolicy.command(enabled: enabled))
                watchdogRetryCount = 0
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
            guard ClamshellLeasePolicy.isValidLeaseSeconds(leaseSeconds), leaseExpiresAt != nil else { return false }
            leaseExpiresAt = Date().addingTimeInterval(TimeInterval(leaseSeconds))
            scheduleWatchdog(at: leaseExpiresAt)
            return true
        }
        reply(renewed)
    }

    /// Disarms immediately. Called when the accepted XPC connection is
    /// invalidated/interrupted (app quit, crash, replaced build) so the
    /// system returns to normal closed-lid sleep without waiting for the
    /// lease watchdog.
    public func disarmForConnectionInvalidation() {
        watchdogQueue.sync {
            guard leaseExpiresAt != nil else { return }
            do {
                try pmsetRunner(PmsetCommandPolicy.command(enabled: false))
                leaseExpiresAt = nil
                watchdogRetryCount = 0
                scheduleWatchdog(at: nil)
            } catch {
                // Keep the (already due) lease so `watchdogDidExpire`
                // retries the disarm with backoff instead of losing it.
                watchdogRetryCount += 1
                scheduleWatchdog(at: Date().addingTimeInterval(Self.watchdogRetryIntervalSeconds))
            }
        }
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
            watchdogRetryCount = 0
            scheduleWatchdog(at: nil)
        } catch {
            // Bounded retry: after the limit, drop the in-memory lease so
            // `queryStatus` stops claiming we are armed and the app can
            // reconcile against the real (possibly orphaned) pmset state
            // on its next pass instead of trusting a stale "armed".
            watchdogRetryCount += 1
            if watchdogRetryCount >= Self.watchdogRetryLimit {
                leaseExpiresAt = nil
                watchdogRetryCount = 0
                scheduleWatchdog(at: nil)
            } else {
                scheduleWatchdog(at: Date().addingTimeInterval(Self.watchdogRetryIntervalSeconds))
            }
        }
    }

    /// A previous helper instance may have died (crash, unload, app update)
    /// with `disablesleep 1` still set system-wide and no watchdog watching
    /// it. At startup this instance has no lease, so any active
    /// `disablesleep` is by definition orphaned: reset it fail-safe.
    private func clearOrphanedDisableSleepState() {
        do {
            let output = try pmsetOutputRunner(PmsetCommandPolicy.readCommand())
            guard PmsetCommandPolicy.disableSleepValue(fromPmsetOutput: output) == true else { return }
            try pmsetRunner(PmsetCommandPolicy.command(enabled: false))
        } catch {
            // Best effort: a read failure must not wedge helper startup;
            // the lease watchdog still bounds every future arm.
        }
    }

    private static func runPmsetCommand(command: PmsetCommand) throws {
        _ = try executePmsetCommand(command)
    }

    private static func runPmsetCommandCapturingOutput(_ command: PmsetCommand) throws -> String {
        try executePmsetCommand(command)
    }

    private static func executePmsetCommand(_ command: PmsetCommand) throws -> String {
        let validatedCommand = try PmsetCommandPolicy.validatedCommand(
            executablePath: command.executablePath,
            arguments: command.arguments
        )
        let process = Process()
        let outputPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: validatedCommand.executablePath)
        process.arguments = validatedCommand.arguments
        process.standardOutput = outputPipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = outputPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw DeckBarPowerHelperError.pmsetFailed(terminationStatus: process.terminationStatus)
        }
        return String(data: data, encoding: .utf8) ?? ""
    }
}

extension DeckBarPowerHelper: @unchecked Sendable {}
#endif
