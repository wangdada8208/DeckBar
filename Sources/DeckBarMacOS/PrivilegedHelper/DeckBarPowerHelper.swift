#if os(macOS)
import Darwin
import Foundation
import DeckBarCore

public enum DeckBarPowerHelperError: Error, Equatable, Sendable {
    case invalidLeaseSeconds
    case pmsetFailed(terminationStatus: Int32)
    case unreadableDisableSleepState
    case leasePersistenceFailed
    case recoveryPending
}

extension DeckBarPowerHelperError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidLeaseSeconds:
            return "心跳租约秒数必须在 \(ClamshellLeasePolicy.minimumLeaseSeconds)…\(ClamshellLeasePolicy.maximumLeaseSeconds) 秒之间。"
        case .pmsetFailed(let terminationStatus):
            return "pmset 执行失败，退出码 \(terminationStatus)。"
        case .unreadableDisableSleepState:
            return "无法读取当前系统休眠设置，已拒绝启用合盖不休眠以避免覆盖外部电源配置。"
        case .leasePersistenceFailed:
            return "无法持久化合盖运行租约记录，已拒绝修改系统休眠设置。"
        case .recoveryPending:
            return "上次合盖休眠保护尚未完成恢复，正在重试还原系统休眠设置，请稍后重试。"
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

    private enum PendingRecoveryKind: Equatable {
        case restoreDisableSleep
        case unreadableMarker
    }

    private enum LeaseState: Equatable {
        case idle
        case armed(previousDisableSleep: Bool, expiresAt: Date)
        case pendingRecovery(kind: PendingRecoveryKind, lastError: String)
    }

    private enum LeaseRecordLoadResult {
        case absent
        case loaded(LeaseRecord)
        case readFailed(Error)
    }

    static let defaultLeaseMarkerURL = URL(fileURLWithPath: "/var/db/com.deckbar.power-helper-lease.json")
    static let defaultRecoveryRetryIntervalSeconds: TimeInterval = 1
    static let recoveryFastRetryLimit = 5
    static let maximumRecoveryBackoffSeconds: TimeInterval = 30

    private let pmsetRunner: PmsetRunner
    private let pmsetOutputRunner: PmsetOutputRunner
    private let leaseMarkerURL: URL?
    private let recoveryRetryIntervalSeconds: TimeInterval
    private let watchdogQueue = DispatchQueue(label: "DeckBar.PowerHelper.Watchdog")
    private var watchdogTimer: DispatchSourceTimer?
    private var timerGeneration: UInt64 = 0
    private var leaseState: LeaseState = .idle
    private var recoveryRetryCount = 0

    public override init() {
        self.pmsetRunner = DeckBarPowerHelper.runPmsetCommand
        self.pmsetOutputRunner = DeckBarPowerHelper.runPmsetCommandCapturingOutput
        self.leaseMarkerURL = Self.defaultLeaseMarkerURL
        self.recoveryRetryIntervalSeconds = Self.defaultRecoveryRetryIntervalSeconds
        super.init()
        watchdogQueue.sync {
            recoverOrphanedDisableSleepState()
        }
    }

    init(
        pmsetRunner: @escaping PmsetRunner,
        pmsetOutputRunner: @escaping PmsetOutputRunner,
        leaseMarkerURL: URL? = nil,
        recoveryRetryIntervalSeconds: TimeInterval = DeckBarPowerHelper.defaultRecoveryRetryIntervalSeconds
    ) {
        self.pmsetRunner = pmsetRunner
        self.pmsetOutputRunner = pmsetOutputRunner
        self.leaseMarkerURL = leaseMarkerURL
        self.recoveryRetryIntervalSeconds = recoveryRetryIntervalSeconds
        super.init()
        watchdogQueue.sync {
            recoverOrphanedDisableSleepState()
        }
    }

    deinit {
        // W2: never `queue.sync` from deinit — if the last strong
        // reference happens to drop on `watchdogQueue` itself, sync would
        // self-deadlock. Cancel asynchronously instead.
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
                    switch leaseState {
                    case .pendingRecovery:
                        throw DeckBarPowerHelperError.recoveryPending
                    case .armed(let previousDisableSleep, _):
                        try pmsetRunner(PmsetCommandPolicy.command(enabled: true))
                        let deadline = Date().addingTimeInterval(TimeInterval(leaseSeconds))
                        leaseState = .armed(previousDisableSleep: previousDisableSleep, expiresAt: deadline)
                        recoveryRetryCount = 0
                        scheduleTimer(at: deadline)
                    case .idle:
                        let previousDisableSleep = try readCurrentDisableSleepState()
                        try persistLeaseRecord(LeaseRecord(
                            previousDisableSleep: previousDisableSleep,
                            armedAt: Date().timeIntervalSince1970
                        ))
                        do {
                            try pmsetRunner(PmsetCommandPolicy.command(enabled: true))
                        } catch {
                            if previousDisableSleep {
                                try? removeLeaseRecord()
                            } else {
                                do {
                                    try removeLeaseRecord()
                                } catch let removeError {
                                    enterPendingRecovery(kind: .restoreDisableSleep, error: removeError)
                                }
                            }
                            throw error
                        }
                        let deadline = Date().addingTimeInterval(TimeInterval(leaseSeconds))
                        leaseState = .armed(previousDisableSleep: previousDisableSleep, expiresAt: deadline)
                        recoveryRetryCount = 0
                        scheduleTimer(at: deadline)
                    }
                } else {
                    switch leaseState {
                    case .idle:
                        return
                    case .armed(let previousDisableSleep, _):
                        do {
                            try releaseOwnedLease(previousDisableSleep: previousDisableSleep)
                        } catch {
                            enterPendingRecovery(kind: .restoreDisableSleep, error: error)
                            throw error
                        }
                    case .pendingRecovery:
                        try performPendingRecovery()
                    }
                }
            }
            reply(true, nil)
        } catch {
            reply(false, error.localizedDescription)
        }
    }

    public func heartbeat(leaseSeconds: Int, reply: @escaping (Bool) -> Void) {
        let renewed = watchdogQueue.sync {
            guard ClamshellLeasePolicy.isValidLeaseSeconds(leaseSeconds),
                  case .armed(let previousDisableSleep, _) = leaseState
            else { return false }
            let deadline = Date().addingTimeInterval(TimeInterval(leaseSeconds))
            leaseState = .armed(previousDisableSleep: previousDisableSleep, expiresAt: deadline)
            scheduleTimer(at: deadline)
            return true
        }
        reply(renewed)
    }

    // NOTE (P0-1): there is intentionally no disarm-on-connection-
    // invalidation path. Connections are client-reused and per-request;
    // only explicit `setDisableSleep(false)` or watchdog lease expiry
    // may clear an armed lease.

    public func queryStatus(reply: @escaping (NSDictionary) -> Void) {
        let status = watchdogQueue.sync { () -> NSDictionary in
            switch leaseState {
            case .idle:
                return [
                    "disableSleepEnabled": false,
                    "leaseExpiresAt": 0,
                    "watchdogArmed": watchdogTimer != nil,
                    "recoveryPending": false
                ]
            case .armed(_, let expiresAt):
                return [
                    "disableSleepEnabled": true,
                    "leaseExpiresAt": expiresAt.timeIntervalSince1970,
                    "watchdogArmed": watchdogTimer != nil,
                    "recoveryPending": false
                ]
            case .pendingRecovery(_, let lastError):
                return [
                    "disableSleepEnabled": false,
                    "leaseExpiresAt": 0,
                    "watchdogArmed": watchdogTimer != nil,
                    "recoveryPending": true,
                    "recoveryError": lastError
                ]
            }
        }
        reply(status)
    }

    private func scheduleTimer(at deadline: Date?) {
        timerGeneration &+= 1
        let generation = timerGeneration
        watchdogTimer?.cancel()
        watchdogTimer = nil
        guard let deadline else { return }
        let timer = DispatchSource.makeTimerSource(queue: watchdogQueue)
        timer.schedule(deadline: .now() + max(0.01, deadline.timeIntervalSinceNow))
        timer.setEventHandler { [weak self] in
            guard let self, self.timerGeneration == generation else { return }
            self.handleTimerFired()
        }
        watchdogTimer = timer
        timer.resume()
    }

    private func handleTimerFired() {
        switch leaseState {
        case .idle:
            scheduleTimer(at: nil)
        case .armed(let previousDisableSleep, let expiresAt):
            guard Date() >= expiresAt else {
                scheduleTimer(at: expiresAt)
                return
            }
            do {
                try releaseOwnedLease(previousDisableSleep: previousDisableSleep)
            } catch {
                enterPendingRecovery(kind: .restoreDisableSleep, error: error)
            }
        case .pendingRecovery:
            _ = attemptPendingRecovery()
        }
    }

    private func transitionToIdle() {
        leaseState = .idle
        recoveryRetryCount = 0
        scheduleTimer(at: nil)
    }

    private func releaseOwnedLease(previousDisableSleep: Bool) throws {
        if previousDisableSleep {
            try? removeLeaseRecord()
            transitionToIdle()
            return
        }
        try pmsetRunner(PmsetCommandPolicy.command(enabled: false))
        try removeLeaseRecord()
        transitionToIdle()
    }

    private func enterPendingRecovery(kind: PendingRecoveryKind, error: Error) {
        recoveryRetryCount += 1
        leaseState = .pendingRecovery(kind: kind, lastError: Self.recoveryErrorMessage(for: error))
        let delay = recoveryRetryCount <= Self.recoveryFastRetryLimit
            ? recoveryRetryIntervalSeconds
            : min(recoveryRetryIntervalSeconds * 10, Self.maximumRecoveryBackoffSeconds)
        scheduleTimer(at: Date().addingTimeInterval(delay))
    }

    private func recoverOrphanedDisableSleepState() {
        switch loadLeaseRecord() {
        case .absent:
            return
        case .loaded(let record):
            if record.previousDisableSleep {
                try? removeLeaseRecord()
                return
            }
            leaseState = .pendingRecovery(
                kind: .restoreDisableSleep,
                lastError: DeckBarPowerHelperError.recoveryPending.localizedDescription
            )
            _ = attemptPendingRecovery()
        case .readFailed(let error):
            enterPendingRecovery(kind: .unreadableMarker, error: error)
        }
    }

    private func performPendingRecovery() throws {
        guard case .pendingRecovery(var kind, _) = leaseState else { return }
        do {
            if kind == .unreadableMarker {
                switch loadLeaseRecord() {
                case .absent:
                    transitionToIdle()
                    return
                case .loaded(let record):
                    if record.previousDisableSleep {
                        try? removeLeaseRecord()
                        transitionToIdle()
                        return
                    }
                    kind = .restoreDisableSleep
                case .readFailed(let readError):
                    throw readError
                }
            }
            let currentDisableSleep = try readCurrentDisableSleepState()
            if currentDisableSleep {
                try pmsetRunner(PmsetCommandPolicy.command(enabled: false))
            }
            try removeLeaseRecord()
            transitionToIdle()
        } catch {
            enterPendingRecovery(kind: kind, error: error)
            throw error
        }
    }

    @discardableResult
    private func attemptPendingRecovery() -> Bool {
        do {
            try performPendingRecovery()
            return true
        } catch {
            return false
        }
    }

    private func readCurrentDisableSleepState() throws -> Bool {
        let output: String
        do {
            output = try pmsetOutputRunner(PmsetCommandPolicy.readCommand())
        } catch {
            throw DeckBarPowerHelperError.unreadableDisableSleepState
        }
        guard let value = PmsetCommandPolicy.disableSleepValue(fromPmsetOutput: output) else {
            throw DeckBarPowerHelperError.unreadableDisableSleepState
        }
        return value
    }

    private func loadLeaseRecord() -> LeaseRecordLoadResult {
        guard let leaseMarkerURL else { return .absent }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: leaseMarkerURL.path, isDirectory: &isDirectory),
              !isDirectory.boolValue
        else { return .absent }
        do {
            let data = try Data(contentsOf: leaseMarkerURL)
            let record = try JSONDecoder().decode(LeaseRecord.self, from: data)
            return .loaded(record)
        } catch {
            return .readFailed(error)
        }
    }

    private func persistLeaseRecord(_ record: LeaseRecord) throws {
        guard let leaseMarkerURL else { return }
        do {
            try FileManager.default.createDirectory(
                at: leaseMarkerURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(record)
            try data.write(to: leaseMarkerURL, options: .atomic)
        } catch {
            throw DeckBarPowerHelperError.leasePersistenceFailed
        }
    }

    private func removeLeaseRecord() throws {
        guard let leaseMarkerURL else { return }
        do {
            try FileManager.default.removeItem(at: leaseMarkerURL)
        } catch {
            let nsError = error as NSError
            if (nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileNoSuchFileError)
                || (nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOENT)) {
                return
            }
            throw DeckBarPowerHelperError.leasePersistenceFailed
        }
    }

    private static func recoveryErrorMessage(for error: Error) -> String {
        switch error as? DeckBarPowerHelperError {
        case .unreadableDisableSleepState:
            return "上次合盖休眠保护尚未完成恢复：无法读取当前系统休眠设置，正在自动重试。"
        case .pmsetFailed(let code):
            return "上次合盖休眠保护尚未完成恢复（pmset 退出码 \(code)），正在自动重试。"
        case .leasePersistenceFailed:
            return "上次合盖休眠保护尚未完成恢复：租约记录读写失败，正在自动重试。"
        default:
            return "上次合盖休眠保护尚未完成恢复，正在自动重试还原系统休眠设置。"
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
