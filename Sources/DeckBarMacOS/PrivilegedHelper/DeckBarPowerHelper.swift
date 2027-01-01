#if os(macOS)
import Darwin
import Foundation
import DeckBarCore

public enum DeckBarPowerHelperError: Error, Equatable, Sendable {
    case invalidLeaseSeconds
    case pmsetFailed(terminationStatus: Int32)
    case unreadableDisableSleepState
    case leasePersistenceFailed
    case leaseCleanupFailed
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
        case .leaseCleanupFailed:
            return "系统休眠设置已恢复，但清理合盖租约记录失败，正在自动重试。"
        case .recoveryPending:
            return "上次合盖休眠保护尚未完成恢复，正在重试还原系统休眠设置，请稍后重试。"
        }
    }
}

public final class DeckBarPowerHelper: NSObject, ClamshellHelperProtocol {
    public typealias PmsetRunner = @Sendable (PmsetCommand) throws -> Void
    public typealias PmsetOutputRunner = @Sendable (PmsetCommand) throws -> String

    enum LeaseRecordPhase: String, Codable, Equatable, Sendable {
        case armed
        case released
    }

    struct LeaseRecord: Codable, Equatable, Sendable {
        let previousDisableSleep: Bool
        let armedAt: TimeInterval
        let phase: LeaseRecordPhase

        init(
            previousDisableSleep: Bool,
            armedAt: TimeInterval,
            phase: LeaseRecordPhase = .armed
        ) {
            self.previousDisableSleep = previousDisableSleep
            self.armedAt = armedAt
            self.phase = phase
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            previousDisableSleep = try container.decode(Bool.self, forKey: .previousDisableSleep)
            armedAt = try container.decode(TimeInterval.self, forKey: .armedAt)
            phase = try container.decodeIfPresent(LeaseRecordPhase.self, forKey: .phase) ?? .armed
        }

        var requiresDisableSleepRestore: Bool {
            phase == .armed && !previousDisableSleep
        }

        func released() -> LeaseRecord {
            LeaseRecord(previousDisableSleep: previousDisableSleep, armedAt: armedAt, phase: .released)
        }
    }

    private enum PendingRecoveryKind: Equatable {
        case restoreDisableSleep(LeaseRecord)
        case cleanupMarker(LeaseRecord)
        case unreadableMarker
    }

    private enum LeaseState: Equatable {
        case idle
        case armed(record: LeaseRecord, expiresAt: Date)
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
                    case .armed(let record, _):
                        try pmsetRunner(PmsetCommandPolicy.command(enabled: true))
                        let deadline = Date().addingTimeInterval(TimeInterval(leaseSeconds))
                        leaseState = .armed(record: record, expiresAt: deadline)
                        recoveryRetryCount = 0
                        scheduleTimer(at: deadline)
                    case .idle:
                        let previousDisableSleep = try readCurrentDisableSleepState()
                        let record = LeaseRecord(
                            previousDisableSleep: previousDisableSleep,
                            armedAt: Date().timeIntervalSince1970,
                            phase: .armed
                        )
                        try persistLeaseRecord(record)
                        do {
                            try pmsetRunner(PmsetCommandPolicy.command(enabled: true))
                        } catch let armError {
                            if !record.requiresDisableSleepRestore {
                                try? cleanupReleasedMarker(for: record)
                            } else {
                                try? restoreAndCleanupLease(record: record)
                            }
                            throw armError
                        }
                        let deadline = Date().addingTimeInterval(TimeInterval(leaseSeconds))
                        leaseState = .armed(record: record, expiresAt: deadline)
                        recoveryRetryCount = 0
                        scheduleTimer(at: deadline)
                    }
                } else {
                    switch leaseState {
                    case .idle:
                        return
                    case .armed(let record, _):
                        try releaseOwnedLease(record: record)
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
                  case .armed(let record, _) = leaseState
            else { return false }
            let deadline = Date().addingTimeInterval(TimeInterval(leaseSeconds))
            leaseState = .armed(record: record, expiresAt: deadline)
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
        case .armed(let record, let expiresAt):
            guard Date() >= expiresAt else {
                scheduleTimer(at: expiresAt)
                return
            }
            try? releaseOwnedLease(record: record)
        case .pendingRecovery:
            _ = attemptPendingRecovery()
        }
    }

    private func transitionToIdle() {
        leaseState = .idle
        recoveryRetryCount = 0
        scheduleTimer(at: nil)
    }

    private func releaseOwnedLease(record: LeaseRecord) throws {
        if !record.requiresDisableSleepRestore {
            try cleanupReleasedMarker(for: record)
            return
        }
        do {
            try pmsetRunner(PmsetCommandPolicy.command(enabled: false))
        } catch {
            enterPendingRecovery(kind: .restoreDisableSleep(record), error: error)
            throw error
        }
        try cleanupReleasedMarker(for: record)
    }

    private func restoreAndCleanupLease(record: LeaseRecord) throws {
        do {
            let currentDisableSleep = try readCurrentDisableSleepState()
            if currentDisableSleep {
                try pmsetRunner(PmsetCommandPolicy.command(enabled: false))
            }
        } catch {
            enterPendingRecovery(kind: .restoreDisableSleep(record), error: error)
            throw error
        }
        try cleanupReleasedMarker(for: record)
    }

    private func cleanupReleasedMarker(for record: LeaseRecord) throws {
        do {
            try removeLeaseRecord()
            transitionToIdle()
        } catch {
            let releasedRecord = record.released()
            persistReleasedLeaseRecordBestEffort(releasedRecord)
            enterPendingRecovery(kind: .cleanupMarker(releasedRecord), error: error)
            throw error
        }
    }

    private func enterPendingRecovery(kind: PendingRecoveryKind, error: Error) {
        recoveryRetryCount += 1
        leaseState = .pendingRecovery(kind: kind, lastError: Self.recoveryErrorMessage(for: error, kind: kind))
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
            if !record.requiresDisableSleepRestore {
                try? cleanupReleasedMarker(for: record)
                return
            }
            leaseState = .pendingRecovery(
                kind: .restoreDisableSleep(record),
                lastError: DeckBarPowerHelperError.recoveryPending.localizedDescription
            )
            _ = attemptPendingRecovery()
        case .readFailed(let error):
            enterPendingRecovery(kind: .unreadableMarker, error: error)
        }
    }

    private func performPendingRecovery() throws {
        guard case .pendingRecovery(let kind, _) = leaseState else { return }
        switch kind {
        case .unreadableMarker:
            switch loadLeaseRecord() {
            case .absent:
                transitionToIdle()
                return
            case .readFailed(let readError):
                enterPendingRecovery(kind: .unreadableMarker, error: readError)
                throw readError
            case .loaded(let record):
                if !record.requiresDisableSleepRestore {
                    try cleanupReleasedMarker(for: record)
                    return
                }
                try restoreAndCleanupLease(record: record)
            }
        case .restoreDisableSleep(let record):
            try restoreAndCleanupLease(record: record)
        case .cleanupMarker(let record):
            try cleanupReleasedMarker(for: record)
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
        do {
            let data = try Data(contentsOf: leaseMarkerURL)
            let record = try JSONDecoder().decode(LeaseRecord.self, from: data)
            return .loaded(record)
        } catch {
            if Self.isMissingFileError(error) {
                return .absent
            }
            return .readFailed(error)
        }
    }

    private static func isMissingFileError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSPOSIXErrorDomain {
            return nsError.code == Int(ENOENT)
        }
        if nsError.domain == NSCocoaErrorDomain,
           nsError.code == NSFileReadNoSuchFileError || nsError.code == NSFileNoSuchFileError {
            if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError,
               underlying.domain == NSPOSIXErrorDomain {
                return underlying.code == Int(ENOENT)
            }
            return true
        }
        return false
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

    private func persistReleasedLeaseRecordBestEffort(_ record: LeaseRecord) {
        guard let leaseMarkerURL else { return }
        guard let data = try? JSONEncoder().encode(record) else { return }
        do {
            try data.write(to: leaseMarkerURL, options: .atomic)
        } catch {
            Self.overwriteFileInPlace(data, at: leaseMarkerURL)
        }
    }

    private static func overwriteFileInPlace(_ data: Data, at url: URL) {
        let fd = Darwin.open(url.path, O_WRONLY | O_NOFOLLOW)
        guard fd >= 0 else { return }
        defer { Darwin.close(fd) }
        let wroteAll = data.withUnsafeBytes { rawBuffer -> Bool in
            guard let baseAddress = rawBuffer.baseAddress else { return true }
            var totalWritten = 0
            while totalWritten < rawBuffer.count {
                let written = Darwin.pwrite(
                    fd,
                    baseAddress.advanced(by: totalWritten),
                    rawBuffer.count - totalWritten,
                    off_t(totalWritten)
                )
                if written < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if written == 0 {
                    return false
                }
                totalWritten += written
            }
            return true
        }
        guard wroteAll else { return }
        guard Darwin.ftruncate(fd, off_t(data.count)) == 0 else { return }
        _ = Darwin.fsync(fd)
    }

    private func removeLeaseRecord() throws {
        guard let leaseMarkerURL else { return }
        do {
            try FileManager.default.removeItem(at: leaseMarkerURL)
        } catch {
            if Self.isMissingFileError(error) {
                return
            }
            throw DeckBarPowerHelperError.leaseCleanupFailed
        }
    }

    private static func recoveryErrorMessage(for error: Error, kind: PendingRecoveryKind) -> String {
        switch kind {
        case .cleanupMarker:
            return "系统休眠设置已恢复，但清理合盖租约记录失败，正在自动重试。"
        case .unreadableMarker:
            return "上次合盖休眠保护尚未完成恢复：无法读取租约记录，正在自动重试。"
        case .restoreDisableSleep:
            switch error as? DeckBarPowerHelperError {
            case .unreadableDisableSleepState:
                return "上次合盖休眠保护尚未完成恢复：无法读取当前系统休眠设置，正在自动重试。"
            case .pmsetFailed(let code):
                return "上次合盖休眠保护尚未完成恢复（pmset 退出码 \(code)），正在自动重试。"
            case .leasePersistenceFailed:
                return "上次合盖休眠保护尚未完成恢复：租约记录读写失败，正在自动重试。"
            case .leaseCleanupFailed:
                return "系统休眠设置已恢复，但清理合盖租约记录失败，正在自动重试。"
            default:
                return "上次合盖休眠保护尚未完成恢复，正在自动重试还原系统休眠设置。"
            }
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
