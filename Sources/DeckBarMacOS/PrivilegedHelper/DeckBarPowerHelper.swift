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
    private let stateLock = NSLock()
    private let watchdogQueue = DispatchQueue(label: "DeckBar.PowerHelper.Watchdog")
    private var watchdogTimer: DispatchSourceTimer?
    private var watchdogArmed = false
    private var disableSleepEnabled = false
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
        if enabled {
            guard leaseSeconds > 0 else {
                reply(false, DeckBarPowerHelperError.invalidLeaseSeconds.localizedDescription)
                return
            }
            do {
                try pmsetRunner(PmsetCommandPolicy.command(enabled: true))
                let expiresAt = Date().addingTimeInterval(TimeInterval(leaseSeconds))
                stateLock.lock()
                disableSleepEnabled = true
                leaseExpiresAt = expiresAt
                stateLock.unlock()
                scheduleWatchdog(expiresAt: expiresAt)
                reply(true, nil)
            } catch {
                reply(false, error.localizedDescription)
            }
        } else {
            do {
                try pmsetRunner(PmsetCommandPolicy.command(enabled: false))
                stateLock.lock()
                disableSleepEnabled = false
                leaseExpiresAt = nil
                stateLock.unlock()
                cancelWatchdog()
                reply(true, nil)
            } catch {
                reply(false, error.localizedDescription)
            }
        }
    }

    public func heartbeat(leaseSeconds: Int, reply: @escaping (Bool) -> Void) {
        guard leaseSeconds > 0 else {
            reply(false)
            return
        }
        stateLock.lock()
        let isEnabled = disableSleepEnabled
        if isEnabled {
            leaseExpiresAt = Date().addingTimeInterval(TimeInterval(leaseSeconds))
        }
        let expiresAt = leaseExpiresAt
        stateLock.unlock()

        guard isEnabled, let expiresAt else {
            reply(false)
            return
        }
        scheduleWatchdog(expiresAt: expiresAt)
        reply(true)
    }

    public func queryStatus(reply: @escaping (NSDictionary) -> Void) {
        stateLock.lock()
        let enabled = disableSleepEnabled
        let expiresAt = leaseExpiresAt
        let timerIsActive = watchdogArmed
        stateLock.unlock()

        reply([
            "disableSleepEnabled": enabled,
            "leaseExpiresAt": expiresAt?.timeIntervalSince1970 ?? 0,
            "watchdogArmed": timerIsActive
        ] as NSDictionary)
    }

    private func scheduleWatchdog(expiresAt: Date) {
        stateLock.lock()
        watchdogArmed = true
        stateLock.unlock()
        watchdogQueue.async { [weak self] in
            guard let self else { return }
            self.watchdogTimer?.cancel()
            let interval = max(0.1, expiresAt.timeIntervalSinceNow)
            let timer = DispatchSource.makeTimerSource(queue: self.watchdogQueue)
            timer.schedule(deadline: .now() + .milliseconds(max(100, Int(interval * 1_000))))
            timer.setEventHandler { [weak self] in
                self?.watchdogDidExpire()
            }
            self.watchdogTimer = timer
            timer.resume()
        }
    }

    private func cancelWatchdog() {
        stateLock.lock()
        watchdogArmed = false
        stateLock.unlock()
        watchdogQueue.async { [weak self] in
            self?.watchdogTimer?.cancel()
            self?.watchdogTimer = nil
        }
    }

    private func watchdogDidExpire() {
        stateLock.lock()
        let enabled = disableSleepEnabled
        let expiresAt = leaseExpiresAt
        stateLock.unlock()

        guard enabled, let expiresAt, Date() >= expiresAt else { return }
        do {
            try pmsetRunner(PmsetCommandPolicy.command(enabled: false))
            stateLock.lock()
            disableSleepEnabled = false
            leaseExpiresAt = nil
            stateLock.unlock()
            cancelWatchdog()
        } catch {
            scheduleWatchdog(expiresAt: Date().addingTimeInterval(2))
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
