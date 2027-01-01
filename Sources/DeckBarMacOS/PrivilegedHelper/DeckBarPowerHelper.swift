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

    struct LeaseRecord: Codable, Equatable, Sendable {
        let previousDisableSleep: Bool
        let armedAt: TimeInterval
    }

    static let defaultLeaseMarkerURL = URL(fileURLWithPath: "/var/db/com.deckbar.power-helper-lease.json")

    /// Bounded retries for a failed watchdog disarm before giving up and
    /// surfacing the real pmset state through `queryStatus`.
    static let watchdogRetryLimit = 5
    static let watchdogRetryIntervalSeconds: TimeInterval = 2

    private let pmsetRunner: PmsetRunner
    private let pmsetOutputRunner: PmsetOutputRunner
    private let leaseMarkerURL: URL?
    private let watchdogQueue = DispatchQueue(label: "DeckBar.PowerHelper.Watchdog")
    private var watchdogTimer: DispatchSourceTimer?
    private var leaseExpiresAt: Date?
    private var preArmDisableSleep = false
    private var watchdogRetryCount = 0

    public override init() {
        self.pmsetRunner = DeckBarPowerHelper.runPmsetCommand
        self.pmsetOutputRunner = DeckBarPowerHelper.runPmsetCommandCapturingOutput
        self.leaseMarkerURL = Self.defaultLeaseMarkerURL
        super.init()
        clearOrphanedDisableSleepState()
    }

    init(pmsetRunner: @escaping PmsetRunner, leaseMarkerURL: URL? = nil) {
        self.pmsetRunner = pmsetRunner
        self.pmsetOutputRunner = { _ in "" }
        self.leaseMarkerURL = leaseMarkerURL
        super.init()
    }

    init(
        pmsetRunner: @escaping PmsetRunner,
        pmsetOutputRunner: @escaping PmsetOutputRunner,
        leaseMarkerURL: URL? = nil
    ) {
        self.pmsetRunner = pmsetRunner
        self.pmsetOutputRunner = pmsetOutputRunner
        self.leaseMarkerURL = leaseMarkerURL
        super.init()
        clearOrphanedDisableSleepState()
    }

    deinit {
        // W2: never `queue.sync` from deinit — if the last strong
        // reference happens to drop on `watchdogQueue` itself, sync would
        // self-deadlock. Cancel asynchronously instead: GCD keeps the
        // queue alive until the queued block runs, and the captured
        // timer is retained by the block until then.
        let timer = watchdogTimer
        watchdogQueue.async {
            timer?.cancel()
        }
    }

    public func setDisableSleep(_ enabled: Bool, leaseSeconds: Int, reply: @escaping (Bool, String?) -> Void) {
        guard !enabled || ClamshellLeasePolicy.isValidLeaseSeconds(leaseSeconds) else {
            reply(false, DeckBarPowerHelperError.invalidLeaseSeconds.localizedDescription)
            return
        }
        do {
            try watchdogQueue.sync {
                if enabled {
                    let wasArmed = leaseExpiresAt != nil
                    let previousDisableSleep: Bool
                    if wasArmed {
                        previousDisableSleep = preArmDisableSleep
                    } else {
                        let output = try? pmsetOutputRunner(PmsetCommandPolicy.readCommand())
                        previousDisableSleep = output.flatMap(PmsetCommandPolicy.disableSleepValue(fromPmsetOutput:)) ?? false
                        persistLeaseRecord(LeaseRecord(
                            previousDisableSleep: previousDisableSleep,
                            armedAt: Date().timeIntervalSince1970
                        ))
                    }
                    do {
                        try pmsetRunner(PmsetCommandPolicy.command(enabled: true))
                    } catch {
                        if !wasArmed {
                            removeLeaseRecord()
                        }
                        throw error
                    }
                    preArmDisableSleep = previousDisableSleep
                    watchdogRetryCount = 0
                    leaseExpiresAt = Date().addingTimeInterval(TimeInterval(leaseSeconds))
                    scheduleWatchdog(at: leaseExpiresAt)
                } else {
                    try pmsetRunner(PmsetCommandPolicy.command(enabled: false))
                    watchdogRetryCount = 0
                    leaseExpiresAt = nil
                    preArmDisableSleep = false
                    scheduleWatchdog(at: nil)
                    removeLeaseRecord()
                }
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

    // NOTE (P0-1): there is intentionally no disarm-on-connection-
    // invalidation path. Connections are client-reused and per-request;
    // only explicit `setDisableSleep(false)` or watchdog lease expiry
    // may clear an armed lease.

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
            if !preArmDisableSleep {
                try pmsetRunner(PmsetCommandPolicy.command(enabled: false))
            }
            leaseExpiresAt = nil
            preArmDisableSleep = false
            watchdogRetryCount = 0
            scheduleWatchdog(at: nil)
            removeLeaseRecord()
        } catch {
            // Bounded retry: after the limit, drop the in-memory lease so
            // `queryStatus` stops claiming we are armed and the app can
            // reconcile against the real (possibly orphaned) pmset state
            // on its next pass instead of trusting a stale "armed".
            watchdogRetryCount += 1
            if watchdogRetryCount >= Self.watchdogRetryLimit {
                leaseExpiresAt = nil
                preArmDisableSleep = false
                watchdogRetryCount = 0
                scheduleWatchdog(at: nil)
            } else {
                scheduleWatchdog(at: Date().addingTimeInterval(Self.watchdogRetryIntervalSeconds))
            }
        }
    }

    private func clearOrphanedDisableSleepState() {
        guard let record = loadLeaseRecord() else { return }
        guard !record.previousDisableSleep else {
            removeLeaseRecord()
            return
        }
        do {
            let output = try pmsetOutputRunner(PmsetCommandPolicy.readCommand())
            if PmsetCommandPolicy.disableSleepValue(fromPmsetOutput: output) == true {
                try pmsetRunner(PmsetCommandPolicy.command(enabled: false))
            }
            removeLeaseRecord()
        } catch {
        }
    }

    private func loadLeaseRecord() -> LeaseRecord? {
        guard let leaseMarkerURL,
              let data = try? Data(contentsOf: leaseMarkerURL)
        else { return nil }
        return try? JSONDecoder().decode(LeaseRecord.self, from: data)
    }

    private func persistLeaseRecord(_ record: LeaseRecord) {
        guard let leaseMarkerURL else { return }
        do {
            try FileManager.default.createDirectory(
                at: leaseMarkerURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(record)
            try data.write(to: leaseMarkerURL, options: .atomic)
        } catch {
        }
    }

    private func removeLeaseRecord() {
        guard let leaseMarkerURL else { return }
        try? FileManager.default.removeItem(at: leaseMarkerURL)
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
        let data = try outputPipe.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw DeckBarPowerHelperError.pmsetFailed(terminationStatus: process.terminationStatus)
        }
        return String(data: data, encoding: .utf8) ?? ""
    }
}

extension DeckBarPowerHelper: @unchecked Sendable {}
#endif
