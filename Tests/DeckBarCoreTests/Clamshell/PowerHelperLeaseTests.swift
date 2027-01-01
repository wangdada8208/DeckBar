#if os(macOS)
import DeckBarCore
import Foundation
import XCTest
@testable import DeckBarMacOS

/// P0-1 regression chain at the helper level: arm -> heartbeat renewals
/// -> explicit disarm. No implicit path (connection lifecycle, status
/// queries) may clear an armed lease; only explicit disarm or watchdog
/// expiry may. The pmset runner is a recorder, so no real system state
/// is touched.
final class PowerHelperLeaseTests: XCTestCase {
    private final class CommandRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var commands: [PmsetCommand] = []

        func record(_ command: PmsetCommand) {
            lock.lock()
            commands.append(command)
            lock.unlock()
        }

        var disableSleepValues: [String] {
            lock.lock()
            defer { lock.unlock() }
            return commands.map { $0.arguments.last ?? "" }
        }
    }

    private final class SimulatedSystem: @unchecked Sendable {
        private let lock = NSLock()
        private var disableSleep: Bool
        private var writes: [String] = []
        private var nextReadErrors: [Error] = []
        private var overrideOutput: String?
        private var nextWriteErrors: [(error: Error, applyBeforeThrowing: Bool, readErrorOnThrow: Error?)] = []

        init(initialDisableSleep: Bool = false) {
            self.disableSleep = initialDisableSleep
        }

        func read() throws -> String {
            lock.lock()
            if !nextReadErrors.isEmpty {
                let error = nextReadErrors.removeFirst()
                lock.unlock()
                throw error
            }
            if let overrideOutput {
                lock.unlock()
                return overrideOutput
            }
            let current = disableSleep ? "1" : "0"
            lock.unlock()
            return "System-wide power settings:\n SleepDisabled\t\t\(current)\n"
        }

        func run(_ command: PmsetCommand) throws {
            let value = command.arguments.last ?? ""
            lock.lock()
            if !nextWriteErrors.isEmpty {
                let entry = nextWriteErrors.removeFirst()
                if entry.applyBeforeThrowing {
                    writes.append(value)
                    if value == "1" {
                        disableSleep = true
                    } else if value == "0" {
                        disableSleep = false
                    }
                }
                if let readError = entry.readErrorOnThrow {
                    nextReadErrors.append(readError)
                }
                lock.unlock()
                throw entry.error
            }
            writes.append(value)
            if value == "1" {
                disableSleep = true
            } else if value == "0" {
                disableSleep = false
            }
            lock.unlock()
        }

        func setDisableSleep(_ value: Bool) {
            lock.lock()
            disableSleep = value
            lock.unlock()
        }

        func setOverrideOutput(_ output: String?) {
            lock.lock()
            overrideOutput = output
            lock.unlock()
        }

        func enqueueReadError(_ error: Error) {
            lock.lock()
            nextReadErrors.append(error)
            lock.unlock()
        }

        func enqueueWriteError(_ error: Error, applyBeforeThrowing: Bool = false, readErrorOnThrow: Error? = nil) {
            lock.lock()
            nextWriteErrors.append((error: error, applyBeforeThrowing: applyBeforeThrowing, readErrorOnThrow: readErrorOnThrow))
            lock.unlock()
        }

        var currentDisableSleep: Bool {
            lock.lock()
            defer { lock.unlock() }
            return disableSleep
        }

        var recordedWrites: [String] {
            lock.lock()
            defer { lock.unlock() }
            return writes
        }
    }

    private func makeHelper(recorder: CommandRecorder) -> DeckBarPowerHelper {
        DeckBarPowerHelper(
            pmsetRunner: { command in recorder.record(command) },
            pmsetOutputRunner: { _ in "System-wide power settings:\n SleepDisabled\t\t0\n" }
        )
    }

    private func queryStatusDict(_ helper: DeckBarPowerHelper) -> [String: Any] {
        var result: NSDictionary?
        helper.queryStatus { result = $0 }
        return result as? [String: Any] ?? [:]
    }

    private func queryEnabled(_ helper: DeckBarPowerHelper) -> Bool {
        (queryStatusDict(helper)["disableSleepEnabled"] as? NSNumber)?.boolValue ?? false
    }

    private func queryRecoveryPending(_ helper: DeckBarPowerHelper) -> Bool {
        (queryStatusDict(helper)["recoveryPending"] as? NSNumber)?.boolValue ?? false
    }

    private func queryWatchdogArmed(_ helper: DeckBarPowerHelper) -> Bool {
        (queryStatusDict(helper)["watchdogArmed"] as? NSNumber)?.boolValue ?? false
    }

    private func queryRecoveryError(_ helper: DeckBarPowerHelper) -> String? {
        queryStatusDict(helper)["recoveryError"] as? String
    }

    private func assertLocalizedChinese(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(
            text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) },
            "Expected localized Chinese message, got: \(text)",
            file: file,
            line: line
        )
        let lower = text.lowercased()
        XCTAssertFalse(lower.contains("the operation couldn't be completed"), file: file, line: line)
        XCTAssertFalse(lower.contains("the operation couldn’t be completed"), file: file, line: line)
        XCTAssertFalse(lower.contains("error domain="), file: file, line: line)
    }

    private func waitUntil(
        timeout: TimeInterval = 3.0,
        pollInterval: TimeInterval = 0.02,
        _ condition: () -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            Thread.sleep(forTimeInterval: pollInterval)
        }
        return condition()
    }

    func testArmHeartbeatDisarmChainNeverSelfDisarms() {
        let recorder = CommandRecorder()
        let helper = makeHelper(recorder: recorder)

        // Heartbeat before any arm must refuse (no lease to renew).
        var heartbeatBeforeArm: Bool?
        helper.heartbeat(leaseSeconds: 30) { heartbeatBeforeArm = $0 }
        XCTAssertEqual(heartbeatBeforeArm, false)

        var armReply: (Bool, String?)?
        helper.setDisableSleep(true, leaseSeconds: 30) { armReply = ($0, $1) }
        XCTAssertEqual(armReply?.0, true)
        XCTAssertTrue(queryEnabled(helper))

        // Repeated heartbeats (the 10s cadence) renew; status queries
        // interleaved must not disturb the lease.
        for _ in 0..<3 {
            var renewed: Bool?
            helper.heartbeat(leaseSeconds: 30) { renewed = $0 }
            XCTAssertEqual(renewed, true)
            XCTAssertTrue(queryEnabled(helper))
        }
        // Exactly one enable command, and no disable sneaked in.
        XCTAssertEqual(recorder.disableSleepValues, ["1"])

        var disarmReply: (Bool, String?)?
        helper.setDisableSleep(false, leaseSeconds: 30) { disarmReply = ($0, $1) }
        XCTAssertEqual(disarmReply?.0, true)
        XCTAssertFalse(queryEnabled(helper))
        XCTAssertEqual(recorder.disableSleepValues, ["1", "0"])

        // Heartbeat after explicit disarm refuses again.
        var heartbeatAfterDisarm: Bool?
        helper.heartbeat(leaseSeconds: 30) { heartbeatAfterDisarm = $0 }
        XCTAssertEqual(heartbeatAfterDisarm, false)
    }

    func testOutOfBoundsLeaseIsRejectedWithoutArming() {
        let recorder = CommandRecorder()
        let helper = makeHelper(recorder: recorder)

        var reply: (Bool, String?)?
        helper.setDisableSleep(true, leaseSeconds: 999) { reply = ($0, $1) }
        XCTAssertEqual(reply?.0, false)
        XCTAssertFalse(queryEnabled(helper))
        XCTAssertTrue(recorder.disableSleepValues.isEmpty)
    }

    private func makeTempLeaseMarkerURL() -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("deckbar-power-helper-tests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: directory)
        }
        return directory.appendingPathComponent("power-helper-lease.json")
    }

    func testStartupWithoutDeckBarLeaseNeverClearsExternalDisableSleep() {
        let recorderWithoutMarkerPath = CommandRecorder()
        _ = DeckBarPowerHelper(
            pmsetRunner: { command in recorderWithoutMarkerPath.record(command) },
            pmsetOutputRunner: { _ in "System-wide power settings:\n SleepDisabled\t\t1\n" }
        )
        XCTAssertTrue(recorderWithoutMarkerPath.disableSleepValues.isEmpty)

        let markerURL = makeTempLeaseMarkerURL()
        let recorderWithMissingMarker = CommandRecorder()
        _ = DeckBarPowerHelper(
            pmsetRunner: { command in recorderWithMissingMarker.record(command) },
            pmsetOutputRunner: { _ in "System-wide power settings:\n SleepDisabled\t\t1\n" },
            leaseMarkerURL: markerURL
        )
        XCTAssertTrue(recorderWithMissingMarker.disableSleepValues.isEmpty)
    }

    func testStartupRecoversOrphanedDisableSleepFromDeckBarCrashLease() {
        let markerURL = makeTempLeaseMarkerURL()
        let firstRecorder = CommandRecorder()
        var firstInstance: DeckBarPowerHelper? = DeckBarPowerHelper(
            pmsetRunner: { command in firstRecorder.record(command) },
            pmsetOutputRunner: { _ in "System-wide power settings:\n SleepDisabled\t\t0\n" },
            leaseMarkerURL: markerURL
        )

        var armReply: (Bool, String?)?
        firstInstance?.setDisableSleep(true, leaseSeconds: 30) { armReply = ($0, $1) }
        XCTAssertEqual(armReply?.0, true)
        XCTAssertEqual(firstRecorder.disableSleepValues, ["1"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: markerURL.path))
        firstInstance = nil

        let recoveryRecorder = CommandRecorder()
        _ = DeckBarPowerHelper(
            pmsetRunner: { command in recoveryRecorder.record(command) },
            pmsetOutputRunner: { _ in "System-wide power settings:\n SleepDisabled\t\t1\n" },
            leaseMarkerURL: markerURL
        )
        XCTAssertEqual(recoveryRecorder.disableSleepValues, ["0"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: markerURL.path))

        let subsequentRecorder = CommandRecorder()
        _ = DeckBarPowerHelper(
            pmsetRunner: { command in subsequentRecorder.record(command) },
            pmsetOutputRunner: { _ in "System-wide power settings:\n SleepDisabled\t\t1\n" },
            leaseMarkerURL: markerURL
        )
        XCTAssertTrue(subsequentRecorder.disableSleepValues.isEmpty)
    }

    func testStartupCrashRecoveryPreservesPreExistingExternalDisableSleep() {
        let markerURL = makeTempLeaseMarkerURL()
        let firstRecorder = CommandRecorder()
        var firstInstance: DeckBarPowerHelper? = DeckBarPowerHelper(
            pmsetRunner: { command in firstRecorder.record(command) },
            pmsetOutputRunner: { _ in "System-wide power settings:\n SleepDisabled\t\t1\n" },
            leaseMarkerURL: markerURL
        )
        XCTAssertTrue(firstRecorder.disableSleepValues.isEmpty)

        var armReply: (Bool, String?)?
        firstInstance?.setDisableSleep(true, leaseSeconds: 30) { armReply = ($0, $1) }
        XCTAssertEqual(armReply?.0, true)
        firstInstance = nil

        let recoveryRecorder = CommandRecorder()
        _ = DeckBarPowerHelper(
            pmsetRunner: { command in recoveryRecorder.record(command) },
            pmsetOutputRunner: { _ in "System-wide power settings:\n SleepDisabled\t\t1\n" },
            leaseMarkerURL: markerURL
        )
        XCTAssertTrue(recoveryRecorder.disableSleepValues.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: markerURL.path))
    }

    func testRearmingPreservesOriginalPreArmStateForCrashRecovery() {
        final class OutputBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value = "System-wide power settings:\n SleepDisabled\t\t0\n"

            func get() -> String {
                lock.lock()
                defer { lock.unlock() }
                return value
            }

            func set(_ newValue: String) {
                lock.lock()
                value = newValue
                lock.unlock()
            }
        }

        let markerURL = makeTempLeaseMarkerURL()
        let pmsetOutput = OutputBox()
        let firstRecorder = CommandRecorder()
        var firstInstance: DeckBarPowerHelper? = DeckBarPowerHelper(
            pmsetRunner: { command in
                firstRecorder.record(command)
                if command.arguments.last == "1" {
                    pmsetOutput.set("System-wide power settings:\n SleepDisabled\t\t1\n")
                }
            },
            pmsetOutputRunner: { _ in pmsetOutput.get() },
            leaseMarkerURL: markerURL
        )

        var firstArm: (Bool, String?)?
        firstInstance?.setDisableSleep(true, leaseSeconds: 30) { firstArm = ($0, $1) }
        XCTAssertEqual(firstArm?.0, true)

        var secondArm: (Bool, String?)?
        firstInstance?.setDisableSleep(true, leaseSeconds: 30) { secondArm = ($0, $1) }
        XCTAssertEqual(secondArm?.0, true)
        firstInstance = nil

        let recoveryRecorder = CommandRecorder()
        _ = DeckBarPowerHelper(
            pmsetRunner: { command in recoveryRecorder.record(command) },
            pmsetOutputRunner: { _ in "System-wide power settings:\n SleepDisabled\t\t1\n" },
            leaseMarkerURL: markerURL
        )
        XCTAssertEqual(recoveryRecorder.disableSleepValues, ["0"])
    }

    func testExplicitDisarmRemovesLeaseMarkerSoLaterExternalDisableSleepIsUntouched() {
        let markerURL = makeTempLeaseMarkerURL()
        let firstRecorder = CommandRecorder()
        let firstInstance = DeckBarPowerHelper(
            pmsetRunner: { command in firstRecorder.record(command) },
            pmsetOutputRunner: { _ in "System-wide power settings:\n SleepDisabled\t\t0\n" },
            leaseMarkerURL: markerURL
        )

        firstInstance.setDisableSleep(true, leaseSeconds: 30) { _, _ in }
        XCTAssertTrue(FileManager.default.fileExists(atPath: markerURL.path))
        firstInstance.setDisableSleep(false, leaseSeconds: 30) { _, _ in }
        XCTAssertFalse(FileManager.default.fileExists(atPath: markerURL.path))

        let restartRecorder = CommandRecorder()
        _ = DeckBarPowerHelper(
            pmsetRunner: { command in restartRecorder.record(command) },
            pmsetOutputRunner: { _ in "System-wide power settings:\n SleepDisabled\t\t1\n" },
            leaseMarkerURL: markerURL
        )
        XCTAssertTrue(restartRecorder.disableSleepValues.isEmpty)
    }

    func testArmRefusesWhenLeaseRecordCannotBePersisted() throws {
        let rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("deckbar-power-helper-file-parent-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: rootDir) }
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        let parentFile = rootDir.appendingPathComponent("not-a-dir")
        let markerURL = parentFile.appendingPathComponent("power-helper-lease.json")

        let system = SimulatedSystem(initialDisableSleep: false)
        let helper = DeckBarPowerHelper(
            pmsetRunner: { try system.run($0) },
            pmsetOutputRunner: { _ in try system.read() },
            leaseMarkerURL: markerURL,
            recoveryRetryIntervalSeconds: 0.05
        )
        XCTAssertFalse(queryRecoveryPending(helper))

        try Data("x".utf8).write(to: parentFile)
        var armReply: (Bool, String?)?
        helper.setDisableSleep(true, leaseSeconds: 30) { armReply = ($0, $1) }
        XCTAssertEqual(armReply?.0, false)
        assertLocalizedChinese(try XCTUnwrap(armReply?.1))
        XCTAssertEqual(system.recordedWrites, [])
        XCTAssertFalse(system.currentDisableSleep)
        XCTAssertFalse(queryEnabled(helper))
        XCTAssertFalse(FileManager.default.fileExists(atPath: markerURL.path))

        let restartedSystem = SimulatedSystem(initialDisableSleep: false)
        _ = DeckBarPowerHelper(
            pmsetRunner: { try restartedSystem.run($0) },
            pmsetOutputRunner: { _ in try restartedSystem.read() },
            leaseMarkerURL: markerURL,
            recoveryRetryIntervalSeconds: 0.05
        )
        XCTAssertEqual(restartedSystem.recordedWrites, [])
    }

    func testStartupRecoveryPreservesMarkerAndRetriesWhenPmsetOutputIsUnknown() throws {
        let markerURL = makeTempLeaseMarkerURL()
        let firstSystem = SimulatedSystem(initialDisableSleep: false)
        var firstInstance: DeckBarPowerHelper? = DeckBarPowerHelper(
            pmsetRunner: { try firstSystem.run($0) },
            pmsetOutputRunner: { _ in try firstSystem.read() },
            leaseMarkerURL: markerURL,
            recoveryRetryIntervalSeconds: 0.05
        )
        var armReply: (Bool, String?)?
        firstInstance?.setDisableSleep(true, leaseSeconds: 30) { armReply = ($0, $1) }
        XCTAssertEqual(armReply?.0, true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: markerURL.path))
        firstInstance = nil

        let recoverySystem = SimulatedSystem(initialDisableSleep: true)
        recoverySystem.setOverrideOutput("System-wide power settings:\n standby\t\t1\n")
        let recoveredHelper = DeckBarPowerHelper(
            pmsetRunner: { try recoverySystem.run($0) },
            pmsetOutputRunner: { _ in try recoverySystem.read() },
            leaseMarkerURL: markerURL,
            recoveryRetryIntervalSeconds: 0.05
        )
        XCTAssertTrue(queryRecoveryPending(recoveredHelper))
        assertLocalizedChinese(try XCTUnwrap(queryRecoveryError(recoveredHelper)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: markerURL.path))
        XCTAssertTrue(recoverySystem.currentDisableSleep)
        XCTAssertEqual(recoverySystem.recordedWrites, [])

        var blockedArm: (Bool, String?)?
        recoveredHelper.setDisableSleep(true, leaseSeconds: 30) { blockedArm = ($0, $1) }
        XCTAssertEqual(blockedArm?.0, false)
        assertLocalizedChinese(try XCTUnwrap(blockedArm?.1))
        XCTAssertEqual(recoverySystem.recordedWrites, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: markerURL.path))

        recoverySystem.setOverrideOutput(nil)
        XCTAssertTrue(waitUntil { !self.queryRecoveryPending(recoveredHelper) })
        XCTAssertEqual(recoverySystem.recordedWrites, ["0"])
        XCTAssertFalse(recoverySystem.currentDisableSleep)
        XCTAssertFalse(FileManager.default.fileExists(atPath: markerURL.path))
    }

    func testStartupRecoveryTransientErrorBlocksRearmAndPreservesOriginalOwnershipUntilRecovered() throws {
        let markerURL = makeTempLeaseMarkerURL()
        let firstSystem = SimulatedSystem(initialDisableSleep: false)
        var firstInstance: DeckBarPowerHelper? = DeckBarPowerHelper(
            pmsetRunner: { try firstSystem.run($0) },
            pmsetOutputRunner: { _ in try firstSystem.read() },
            leaseMarkerURL: markerURL,
            recoveryRetryIntervalSeconds: 0.2
        )
        var armReply: (Bool, String?)?
        firstInstance?.setDisableSleep(true, leaseSeconds: 30) { armReply = ($0, $1) }
        XCTAssertEqual(armReply?.0, true)
        XCTAssertEqual(firstSystem.recordedWrites, ["1"])
        let originalMarkerData = try Data(contentsOf: markerURL)
        firstInstance = nil

        let recoverySystem = SimulatedSystem(initialDisableSleep: true)
        recoverySystem.enqueueReadError(NSError(domain: NSPOSIXErrorDomain, code: 5, userInfo: nil))
        let recoveredHelper = DeckBarPowerHelper(
            pmsetRunner: { try recoverySystem.run($0) },
            pmsetOutputRunner: { _ in try recoverySystem.read() },
            leaseMarkerURL: markerURL,
            recoveryRetryIntervalSeconds: 0.2
        )
        XCTAssertTrue(queryRecoveryPending(recoveredHelper))
        XCTAssertFalse(queryEnabled(recoveredHelper))
        XCTAssertTrue(FileManager.default.fileExists(atPath: markerURL.path))

        var blockedArm: (Bool, String?)?
        recoveredHelper.setDisableSleep(true, leaseSeconds: 1) { blockedArm = ($0, $1) }
        XCTAssertEqual(blockedArm?.0, false)
        assertLocalizedChinese(try XCTUnwrap(blockedArm?.1))
        XCTAssertEqual(recoverySystem.recordedWrites, [])
        XCTAssertEqual(try Data(contentsOf: markerURL), originalMarkerData)

        XCTAssertTrue(waitUntil { !self.queryRecoveryPending(recoveredHelper) })
        XCTAssertEqual(recoverySystem.recordedWrites, ["0"])
        XCTAssertFalse(recoverySystem.currentDisableSleep)
        XCTAssertFalse(FileManager.default.fileExists(atPath: markerURL.path))

        var secondArm: (Bool, String?)?
        recoveredHelper.setDisableSleep(true, leaseSeconds: 1) { secondArm = ($0, $1) }
        XCTAssertEqual(secondArm?.0, true)
        XCTAssertTrue(waitUntil(timeout: 3.0) { !self.queryEnabled(recoveredHelper) })
        XCTAssertEqual(recoverySystem.recordedWrites, ["0", "1", "0"])
        XCTAssertFalse(recoverySystem.currentDisableSleep)
        XCTAssertFalse(FileManager.default.fileExists(atPath: markerURL.path))
    }

    func testStartupRecoveryRollbackWriteFailureRetriesAndReportsUntilPmsetSucceeds() throws {
        let markerURL = makeTempLeaseMarkerURL()
        let firstSystem = SimulatedSystem(initialDisableSleep: false)
        var firstInstance: DeckBarPowerHelper? = DeckBarPowerHelper(
            pmsetRunner: { try firstSystem.run($0) },
            pmsetOutputRunner: { _ in try firstSystem.read() },
            leaseMarkerURL: markerURL,
            recoveryRetryIntervalSeconds: 0.05
        )
        firstInstance?.setDisableSleep(true, leaseSeconds: 30) { _, _ in }
        firstInstance = nil

        let recoverySystem = SimulatedSystem(initialDisableSleep: true)
        recoverySystem.enqueueWriteError(DeckBarPowerHelperError.pmsetFailed(terminationStatus: 1))
        let recoveredHelper = DeckBarPowerHelper(
            pmsetRunner: { try recoverySystem.run($0) },
            pmsetOutputRunner: { _ in try recoverySystem.read() },
            leaseMarkerURL: markerURL,
            recoveryRetryIntervalSeconds: 0.05
        )
        XCTAssertTrue(queryRecoveryPending(recoveredHelper))
        let errorText = try XCTUnwrap(queryRecoveryError(recoveredHelper))
        assertLocalizedChinese(errorText)
        XCTAssertTrue(errorText.contains("1"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: markerURL.path))

        var blockedArm: (Bool, String?)?
        recoveredHelper.setDisableSleep(true, leaseSeconds: 30) { blockedArm = ($0, $1) }
        XCTAssertEqual(blockedArm?.0, false)

        XCTAssertTrue(waitUntil { !self.queryRecoveryPending(recoveredHelper) })
        XCTAssertEqual(recoverySystem.recordedWrites, ["0"])
        XCTAssertFalse(recoverySystem.currentDisableSleep)
        XCTAssertFalse(FileManager.default.fileExists(atPath: markerURL.path))
    }

    func testWatchdogDisarmFailureEntersPendingRecoveryBlocksRearmAndRetries() throws {
        let markerURL = makeTempLeaseMarkerURL()
        let system = SimulatedSystem(initialDisableSleep: false)
        let helper = DeckBarPowerHelper(
            pmsetRunner: { try system.run($0) },
            pmsetOutputRunner: { _ in try system.read() },
            leaseMarkerURL: markerURL,
            recoveryRetryIntervalSeconds: 0.15
        )

        var armReply: (Bool, String?)?
        helper.setDisableSleep(true, leaseSeconds: 1) { armReply = ($0, $1) }
        XCTAssertEqual(armReply?.0, true)
        system.enqueueWriteError(DeckBarPowerHelperError.pmsetFailed(terminationStatus: 2))

        XCTAssertTrue(waitUntil(timeout: 3.0) { self.queryRecoveryPending(helper) })
        XCTAssertFalse(queryEnabled(helper))
        XCTAssertTrue(FileManager.default.fileExists(atPath: markerURL.path))

        var renewed: Bool?
        helper.heartbeat(leaseSeconds: 30) { renewed = $0 }
        XCTAssertEqual(renewed, false)

        var blockedArm: (Bool, String?)?
        helper.setDisableSleep(true, leaseSeconds: 30) { blockedArm = ($0, $1) }
        XCTAssertEqual(blockedArm?.0, false)
        XCTAssertEqual(system.recordedWrites, ["1"])

        XCTAssertTrue(waitUntil(timeout: 3.0) { !self.queryRecoveryPending(helper) })
        XCTAssertEqual(system.recordedWrites, ["1", "0"])
        XCTAssertFalse(system.currentDisableSleep)
        XCTAssertFalse(FileManager.default.fileExists(atPath: markerURL.path))
    }

    func testExplicitDisarmDuringPendingRecoveryRetriesImmediatelyAndReports() throws {
        let markerURL = makeTempLeaseMarkerURL()
        let firstSystem = SimulatedSystem(initialDisableSleep: false)
        var firstInstance: DeckBarPowerHelper? = DeckBarPowerHelper(
            pmsetRunner: { try firstSystem.run($0) },
            pmsetOutputRunner: { _ in try firstSystem.read() },
            leaseMarkerURL: markerURL,
            recoveryRetryIntervalSeconds: 30
        )
        firstInstance?.setDisableSleep(true, leaseSeconds: 30) { _, _ in }
        firstInstance = nil

        let recoverySystem = SimulatedSystem(initialDisableSleep: true)
        recoverySystem.enqueueReadError(NSError(domain: NSPOSIXErrorDomain, code: 5, userInfo: nil))
        recoverySystem.enqueueReadError(NSError(domain: NSPOSIXErrorDomain, code: 5, userInfo: nil))
        let helper = DeckBarPowerHelper(
            pmsetRunner: { try recoverySystem.run($0) },
            pmsetOutputRunner: { _ in try recoverySystem.read() },
            leaseMarkerURL: markerURL,
            recoveryRetryIntervalSeconds: 30
        )
        XCTAssertTrue(queryRecoveryPending(helper))

        var failedDisarm: (Bool, String?)?
        helper.setDisableSleep(false, leaseSeconds: 30) { failedDisarm = ($0, $1) }
        XCTAssertEqual(failedDisarm?.0, false)
        assertLocalizedChinese(try XCTUnwrap(failedDisarm?.1))
        XCTAssertTrue(queryRecoveryPending(helper))
        XCTAssertTrue(FileManager.default.fileExists(atPath: markerURL.path))

        var succeededDisarm: (Bool, String?)?
        helper.setDisableSleep(false, leaseSeconds: 30) { succeededDisarm = ($0, $1) }
        XCTAssertEqual(succeededDisarm?.0, true)
        XCTAssertNil(succeededDisarm?.1)
        XCTAssertFalse(queryRecoveryPending(helper))
        XCTAssertEqual(recoverySystem.recordedWrites, ["0"])
        XCTAssertFalse(recoverySystem.currentDisableSleep)
        XCTAssertFalse(FileManager.default.fileExists(atPath: markerURL.path))
    }

    func testArmRefusesWhenInitialDisableSleepStateIsUnknownOrReadThrows() throws {
        enum ProbeCase {
            case posixError
            case unparseableOutput
            case emptyOutput
        }
        for probe in [ProbeCase.posixError, .unparseableOutput, .emptyOutput] {
            let markerURL = makeTempLeaseMarkerURL()
            let system = SimulatedSystem(initialDisableSleep: false)
            switch probe {
            case .posixError:
                system.enqueueReadError(NSError(domain: NSPOSIXErrorDomain, code: 5, userInfo: nil))
            case .unparseableOutput:
                system.setOverrideOutput("System-wide power settings:\n standby\t\t1\n")
            case .emptyOutput:
                system.setOverrideOutput("")
            }
            let helper = DeckBarPowerHelper(
                pmsetRunner: { try system.run($0) },
                pmsetOutputRunner: { _ in try system.read() },
                leaseMarkerURL: markerURL,
                recoveryRetryIntervalSeconds: 0.05
            )
            var armReply: (Bool, String?)?
            helper.setDisableSleep(true, leaseSeconds: 30) { armReply = ($0, $1) }
            XCTAssertEqual(armReply?.0, false)
            assertLocalizedChinese(try XCTUnwrap(armReply?.1))
            XCTAssertEqual(system.recordedWrites, [])
            XCTAssertFalse(queryEnabled(helper))
            XCTAssertFalse(FileManager.default.fileExists(atPath: markerURL.path))
        }
    }

    func testPreExistingExternalDisableSleepPreservedAcrossExplicitDisarmWatchdogAndTermination() async {
        final class HelperBackendAdapter: ClamshellBackend, @unchecked Sendable {
            let helper: DeckBarPowerHelper
            init(helper: DeckBarPowerHelper) { self.helper = helper }
            func helperStatus() -> ClamshellHelperStatus { .ready }
            func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?) {
                await withCheckedContinuation { continuation in
                    helper.setDisableSleep(enabled, leaseSeconds: leaseSeconds) { success, message in
                        continuation.resume(returning: (success, message))
                    }
                }
            }
            func disarmSafely() async -> Bool {
                await setDisableSleep(false, leaseSeconds: 30).success
            }
            func isSleepDisabled() async -> Bool? {
                await withCheckedContinuation { continuation in
                    helper.queryStatus { status in
                        continuation.resume(returning: (status["disableSleepEnabled"] as? NSNumber)?.boolValue)
                    }
                }
            }
        }

        // Explicit disarm
        let explicitMarker = makeTempLeaseMarkerURL()
        let explicitSystem = SimulatedSystem(initialDisableSleep: true)
        let explicitHelper = DeckBarPowerHelper(
            pmsetRunner: { try explicitSystem.run($0) },
            pmsetOutputRunner: { _ in try explicitSystem.read() },
            leaseMarkerURL: explicitMarker,
            recoveryRetryIntervalSeconds: 0.05
        )
        var armReply: (Bool, String?)?
        explicitHelper.setDisableSleep(true, leaseSeconds: 30) { armReply = ($0, $1) }
        var disarmReply: (Bool, String?)?
        explicitHelper.setDisableSleep(false, leaseSeconds: 30) { disarmReply = ($0, $1) }
        XCTAssertEqual(armReply?.0, true)
        XCTAssertEqual(disarmReply?.0, true)
        XCTAssertEqual(explicitSystem.recordedWrites, ["1"])
        XCTAssertTrue(explicitSystem.currentDisableSleep)
        XCTAssertFalse(FileManager.default.fileExists(atPath: explicitMarker.path))

        // Watchdog expiry
        let watchdogMarker = makeTempLeaseMarkerURL()
        let watchdogSystem = SimulatedSystem(initialDisableSleep: true)
        let watchdogHelper = DeckBarPowerHelper(
            pmsetRunner: { try watchdogSystem.run($0) },
            pmsetOutputRunner: { _ in try watchdogSystem.read() },
            leaseMarkerURL: watchdogMarker,
            recoveryRetryIntervalSeconds: 0.05
        )
        watchdogHelper.setDisableSleep(true, leaseSeconds: 1) { _, _ in }
        XCTAssertTrue(waitUntil(timeout: 3.0) { !self.queryEnabled(watchdogHelper) })
        XCTAssertFalse(watchdogSystem.recordedWrites.contains("0"))
        XCTAssertTrue(watchdogSystem.currentDisableSleep)
        XCTAssertFalse(FileManager.default.fileExists(atPath: watchdogMarker.path))

        // Coordinator prepareForTermination
        let exitMarker = makeTempLeaseMarkerURL()
        let exitSystem = SimulatedSystem(initialDisableSleep: true)
        let exitHelper = DeckBarPowerHelper(
            pmsetRunner: { try exitSystem.run($0) },
            pmsetOutputRunner: { _ in try exitSystem.read() },
            leaseMarkerURL: exitMarker,
            recoveryRetryIntervalSeconds: 0.05
        )
        let coordinator = DeckBarCoordinator(
            displayBackend: MockDisplayBackend(displays: []),
            telemetryBackend: MockTelemetryBackend(snapshot: SystemSnapshot(
                timestamp: Date(),
                cpuTotal: 0.2,
                cpuPerformanceCores: nil,
                cpuEfficiencyCores: nil,
                memoryUsedBytes: 1,
                memoryTotalBytes: 2,
                memoryPressure: .normal,
                diskFreeBytes: 1,
                diskReadBytesPerSec: 0,
                diskWriteBytesPerSec: 0,
                cpuTempCelsius: 45,
                fanRpm: [],
                systemPowerWatts: nil,
                netDownBytesPerSec: 0,
                netUpBytesPerSec: 0
            )),
            powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
            clamshellBackend: HelperBackendAdapter(helper: exitHelper)
        )
        await coordinator.setClamshellEnabled(true)
        let armedState = await coordinator.state
        XCTAssertTrue(armedState.clamshellArmed)
        await coordinator.prepareForTermination()
        let terminatedState = await coordinator.state
        XCTAssertFalse(terminatedState.clamshellArmed)
        XCTAssertFalse(exitSystem.recordedWrites.contains("0"))
        XCTAssertTrue(exitSystem.currentDisableSleep)
        XCTAssertFalse(FileManager.default.fileExists(atPath: exitMarker.path))
    }

    func testUnownedExplicitDisarmNeverClearsExternalDisableSleep() {
        let markerURL = makeTempLeaseMarkerURL()
        let system = SimulatedSystem(initialDisableSleep: true)
        let helper = DeckBarPowerHelper(
            pmsetRunner: { try system.run($0) },
            pmsetOutputRunner: { _ in try system.read() },
            leaseMarkerURL: markerURL,
            recoveryRetryIntervalSeconds: 0.05
        )

        var idleDisarm: (Bool, String?)?
        helper.setDisableSleep(false, leaseSeconds: 30) { idleDisarm = ($0, $1) }
        XCTAssertEqual(idleDisarm?.0, true)
        XCTAssertNil(idleDisarm?.1)
        XCTAssertEqual(system.recordedWrites, [])
        XCTAssertTrue(system.currentDisableSleep)

        system.setDisableSleep(false)
        helper.setDisableSleep(true, leaseSeconds: 30) { _, _ in }
        helper.setDisableSleep(false, leaseSeconds: 30) { _, _ in }
        XCTAssertEqual(system.recordedWrites, ["1", "0"])

        system.setDisableSleep(true)
        var secondIdleDisarm: (Bool, String?)?
        helper.setDisableSleep(false, leaseSeconds: 30) { secondIdleDisarm = ($0, $1) }
        XCTAssertEqual(secondIdleDisarm?.0, true)
        XCTAssertEqual(system.recordedWrites, ["1", "0"])
        XCTAssertTrue(system.currentDisableSleep)
    }

    func testArmPartialApplyRollsBackImmediatelyWhenReadbackAndRollbackSucceed() throws {
        let markerURL = makeTempLeaseMarkerURL()
        let system = SimulatedSystem(initialDisableSleep: false)
        let helper = DeckBarPowerHelper(
            pmsetRunner: { try system.run($0) },
            pmsetOutputRunner: { _ in try system.read() },
            leaseMarkerURL: markerURL,
            recoveryRetryIntervalSeconds: 30
        )

        system.enqueueWriteError(DeckBarPowerHelperError.pmsetFailed(terminationStatus: 1), applyBeforeThrowing: true)
        var armReply: (Bool, String?)?
        helper.setDisableSleep(true, leaseSeconds: 30) { armReply = ($0, $1) }
        XCTAssertEqual(armReply?.0, false)
        assertLocalizedChinese(try XCTUnwrap(armReply?.1))
        XCTAssertEqual(system.recordedWrites, ["1", "0"])
        XCTAssertFalse(system.currentDisableSleep)
        XCTAssertFalse(FileManager.default.fileExists(atPath: markerURL.path))
        XCTAssertFalse(queryRecoveryPending(helper))

        var disarmReply: (Bool, String?)?
        helper.setDisableSleep(false, leaseSeconds: 30) { disarmReply = ($0, $1) }
        XCTAssertEqual(disarmReply?.0, true)
        XCTAssertFalse(system.currentDisableSleep)

        let restartSystem = SimulatedSystem(initialDisableSleep: false)
        _ = DeckBarPowerHelper(
            pmsetRunner: { try restartSystem.run($0) },
            pmsetOutputRunner: { _ in try restartSystem.read() },
            leaseMarkerURL: markerURL,
            recoveryRetryIntervalSeconds: 30
        )
        XCTAssertEqual(restartSystem.recordedWrites, [])
    }

    func testArmPartialApplyWithReadbackFailurePreservesMarkerAndRecoversOnExplicitDisarmAndRestart() throws {
        let disarmMarkerURL = makeTempLeaseMarkerURL()
        let disarmSystem = SimulatedSystem(initialDisableSleep: false)
        let disarmHelper = DeckBarPowerHelper(
            pmsetRunner: { try disarmSystem.run($0) },
            pmsetOutputRunner: { _ in try disarmSystem.read() },
            leaseMarkerURL: disarmMarkerURL,
            recoveryRetryIntervalSeconds: 30
        )
        disarmSystem.enqueueWriteError(
            DeckBarPowerHelperError.pmsetFailed(terminationStatus: 1),
            applyBeforeThrowing: true,
            readErrorOnThrow: NSError(domain: NSPOSIXErrorDomain, code: Int(EIO), userInfo: nil)
        )
        var failedArm: (Bool, String?)?
        disarmHelper.setDisableSleep(true, leaseSeconds: 30) { failedArm = ($0, $1) }
        XCTAssertEqual(failedArm?.0, false)
        assertLocalizedChinese(try XCTUnwrap(failedArm?.1))
        XCTAssertEqual(disarmSystem.recordedWrites, ["1"])
        XCTAssertTrue(disarmSystem.currentDisableSleep)
        XCTAssertTrue(FileManager.default.fileExists(atPath: disarmMarkerURL.path))
        XCTAssertTrue(queryRecoveryPending(disarmHelper))
        XCTAssertTrue(queryWatchdogArmed(disarmHelper))

        var blockedArm: (Bool, String?)?
        disarmHelper.setDisableSleep(true, leaseSeconds: 30) { blockedArm = ($0, $1) }
        XCTAssertEqual(blockedArm?.0, false)
        XCTAssertEqual(blockedArm?.1, DeckBarPowerHelperError.recoveryPending.localizedDescription)
        var heartbeatResult: Bool?
        disarmHelper.heartbeat(leaseSeconds: 30) { heartbeatResult = $0 }
        XCTAssertEqual(heartbeatResult, false)

        var disarmReply: (Bool, String?)?
        disarmHelper.setDisableSleep(false, leaseSeconds: 30) { disarmReply = ($0, $1) }
        XCTAssertEqual(disarmReply?.0, true)
        XCTAssertNil(disarmReply?.1)
        XCTAssertEqual(disarmSystem.recordedWrites, ["1", "0"])
        XCTAssertFalse(disarmSystem.currentDisableSleep)
        XCTAssertFalse(FileManager.default.fileExists(atPath: disarmMarkerURL.path))
        XCTAssertFalse(queryRecoveryPending(disarmHelper))

        let restartMarkerURL = makeTempLeaseMarkerURL()
        let restartSystem = SimulatedSystem(initialDisableSleep: false)
        var firstInstance: DeckBarPowerHelper? = DeckBarPowerHelper(
            pmsetRunner: { try restartSystem.run($0) },
            pmsetOutputRunner: { _ in try restartSystem.read() },
            leaseMarkerURL: restartMarkerURL,
            recoveryRetryIntervalSeconds: 30
        )
        restartSystem.enqueueWriteError(
            DeckBarPowerHelperError.pmsetFailed(terminationStatus: 1),
            applyBeforeThrowing: true,
            readErrorOnThrow: NSError(domain: NSPOSIXErrorDomain, code: Int(EIO), userInfo: nil)
        )
        firstInstance?.setDisableSleep(true, leaseSeconds: 30) { _, _ in }
        XCTAssertTrue(FileManager.default.fileExists(atPath: restartMarkerURL.path))
        XCTAssertTrue(queryRecoveryPending(try XCTUnwrap(firstInstance)))
        XCTAssertTrue(restartSystem.currentDisableSleep)
        firstInstance = nil

        let recoveredHelper = DeckBarPowerHelper(
            pmsetRunner: { try restartSystem.run($0) },
            pmsetOutputRunner: { _ in try restartSystem.read() },
            leaseMarkerURL: restartMarkerURL,
            recoveryRetryIntervalSeconds: 30
        )
        XCTAssertEqual(restartSystem.recordedWrites, ["1", "0"])
        XCTAssertFalse(restartSystem.currentDisableSleep)
        XCTAssertFalse(FileManager.default.fileExists(atPath: restartMarkerURL.path))
        XCTAssertFalse(queryRecoveryPending(recoveredHelper))

        let cleanMarkerURL = makeTempLeaseMarkerURL()
        let cleanSystem = SimulatedSystem(initialDisableSleep: false)
        let cleanHelper = DeckBarPowerHelper(
            pmsetRunner: { try cleanSystem.run($0) },
            pmsetOutputRunner: { _ in try cleanSystem.read() },
            leaseMarkerURL: cleanMarkerURL,
            recoveryRetryIntervalSeconds: 30
        )
        cleanSystem.enqueueWriteError(DeckBarPowerHelperError.pmsetFailed(terminationStatus: 1), applyBeforeThrowing: false)
        var cleanReply: (Bool, String?)?
        cleanHelper.setDisableSleep(true, leaseSeconds: 30) { cleanReply = ($0, $1) }
        XCTAssertEqual(cleanReply?.0, false)
        XCTAssertEqual(cleanSystem.recordedWrites, [])
        XCTAssertFalse(cleanSystem.currentDisableSleep)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cleanMarkerURL.path))
        XCTAssertFalse(queryRecoveryPending(cleanHelper))
    }

    func testTemporarilyUnreadableLeaseMarkerBlocksRearmAndRecoversWhenReadable() throws {
        try XCTSkipIf(geteuid() == 0, "POSIX permission checks require non-root user")

        let explicitMarkerURL = makeTempLeaseMarkerURL()
        let explicitDir = explicitMarkerURL.deletingLastPathComponent()
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: explicitDir.path)
        }
        let explicitSystem = SimulatedSystem(initialDisableSleep: false)
        var firstExplicit: DeckBarPowerHelper? = DeckBarPowerHelper(
            pmsetRunner: { try explicitSystem.run($0) },
            pmsetOutputRunner: { _ in try explicitSystem.read() },
            leaseMarkerURL: explicitMarkerURL,
            recoveryRetryIntervalSeconds: 30
        )
        firstExplicit?.setDisableSleep(true, leaseSeconds: 30) { _, _ in }
        XCTAssertEqual(explicitSystem.recordedWrites, ["1"])
        firstExplicit = nil

        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: explicitDir.path)
        let explicitRecovered = DeckBarPowerHelper(
            pmsetRunner: { try explicitSystem.run($0) },
            pmsetOutputRunner: { _ in try explicitSystem.read() },
            leaseMarkerURL: explicitMarkerURL,
            recoveryRetryIntervalSeconds: 30
        )
        XCTAssertTrue(queryRecoveryPending(explicitRecovered))
        XCTAssertTrue(queryWatchdogArmed(explicitRecovered))
        XCTAssertFalse(queryEnabled(explicitRecovered))
        var heartbeatResult: Bool?
        explicitRecovered.heartbeat(leaseSeconds: 30) { heartbeatResult = $0 }
        XCTAssertEqual(heartbeatResult, false)

        var blockedArm: (Bool, String?)?
        explicitRecovered.setDisableSleep(true, leaseSeconds: 30) { blockedArm = ($0, $1) }
        XCTAssertEqual(blockedArm?.0, false)
        assertLocalizedChinese(try XCTUnwrap(blockedArm?.1))
        XCTAssertEqual(explicitSystem.recordedWrites, ["1"])

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: explicitDir.path)
        var disarmReply: (Bool, String?)?
        explicitRecovered.setDisableSleep(false, leaseSeconds: 30) { disarmReply = ($0, $1) }
        XCTAssertEqual(disarmReply?.0, true)
        XCTAssertNil(disarmReply?.1)
        XCTAssertEqual(explicitSystem.recordedWrites, ["1", "0"])
        XCTAssertFalse(explicitSystem.currentDisableSleep)
        XCTAssertFalse(FileManager.default.fileExists(atPath: explicitMarkerURL.path))
        XCTAssertFalse(queryRecoveryPending(explicitRecovered))

        let timerMarkerURL = makeTempLeaseMarkerURL()
        let timerDir = timerMarkerURL.deletingLastPathComponent()
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: timerDir.path)
        }
        let timerSystem = SimulatedSystem(initialDisableSleep: false)
        var firstTimer: DeckBarPowerHelper? = DeckBarPowerHelper(
            pmsetRunner: { try timerSystem.run($0) },
            pmsetOutputRunner: { _ in try timerSystem.read() },
            leaseMarkerURL: timerMarkerURL,
            recoveryRetryIntervalSeconds: 0.05
        )
        firstTimer?.setDisableSleep(true, leaseSeconds: 30) { _, _ in }
        firstTimer = nil

        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: timerDir.path)
        let timerRecovered = DeckBarPowerHelper(
            pmsetRunner: { try timerSystem.run($0) },
            pmsetOutputRunner: { _ in try timerSystem.read() },
            leaseMarkerURL: timerMarkerURL,
            recoveryRetryIntervalSeconds: 0.05
        )
        XCTAssertTrue(queryRecoveryPending(timerRecovered))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: timerDir.path)
        XCTAssertTrue(waitUntil { !self.queryRecoveryPending(timerRecovered) })
        XCTAssertEqual(timerSystem.recordedWrites, ["1", "0"])
        XCTAssertFalse(timerSystem.currentDisableSleep)
        XCTAssertFalse(FileManager.default.fileExists(atPath: timerMarkerURL.path))

        let dirMarkerURL = makeTempLeaseMarkerURL()
        try FileManager.default.createDirectory(at: dirMarkerURL, withIntermediateDirectories: true)
        let dirSystem = SimulatedSystem(initialDisableSleep: false)
        let dirHelper = DeckBarPowerHelper(
            pmsetRunner: { try dirSystem.run($0) },
            pmsetOutputRunner: { _ in try dirSystem.read() },
            leaseMarkerURL: dirMarkerURL,
            recoveryRetryIntervalSeconds: 30
        )
        XCTAssertTrue(queryRecoveryPending(dirHelper))
        var dirBlockedArm: (Bool, String?)?
        dirHelper.setDisableSleep(true, leaseSeconds: 30) { dirBlockedArm = ($0, $1) }
        XCTAssertEqual(dirBlockedArm?.0, false)
        assertLocalizedChinese(try XCTUnwrap(dirBlockedArm?.1))
        XCTAssertEqual(dirSystem.recordedWrites, [])
    }

    func testMarkerDeleteFailureRetriesCleanupOnlyAcrossExplicitDisarmTimerAndRestart() throws {
        try XCTSkipIf(geteuid() == 0, "POSIX permission checks require non-root user")

        func prepareDeleteFailure(retryInterval: TimeInterval) throws -> (DeckBarPowerHelper, SimulatedSystem, URL, URL) {
            let markerURL = makeTempLeaseMarkerURL()
            let dir = markerURL.deletingLastPathComponent()
            addTeardownBlock {
                try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            }
            let system = SimulatedSystem(initialDisableSleep: false)
            let helper = DeckBarPowerHelper(
                pmsetRunner: { try system.run($0) },
                pmsetOutputRunner: { _ in try system.read() },
                leaseMarkerURL: markerURL,
                recoveryRetryIntervalSeconds: retryInterval
            )
            helper.setDisableSleep(true, leaseSeconds: 30) { _, _ in }
            XCTAssertEqual(system.recordedWrites, ["1"])

            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
            var disarmReply: (Bool, String?)?
            helper.setDisableSleep(false, leaseSeconds: 30) { disarmReply = ($0, $1) }
            XCTAssertEqual(disarmReply?.0, false)
            assertLocalizedChinese(try XCTUnwrap(disarmReply?.1))
            XCTAssertEqual(system.recordedWrites, ["1", "0"])
            XCTAssertFalse(system.currentDisableSleep)
            XCTAssertTrue(FileManager.default.fileExists(atPath: markerURL.path))
            XCTAssertTrue(queryRecoveryPending(helper))
            XCTAssertTrue(queryWatchdogArmed(helper))

            var blockedArm: (Bool, String?)?
            helper.setDisableSleep(true, leaseSeconds: 30) { blockedArm = ($0, $1) }
            XCTAssertEqual(blockedArm?.0, false)
            XCTAssertEqual(system.recordedWrites, ["1", "0"])
            return (helper, system, markerURL, dir)
        }

        let (explicitHelper, explicitSystem, explicitMarker, explicitDir) = try prepareDeleteFailure(retryInterval: 30)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: explicitDir.path)
        explicitSystem.setDisableSleep(true)
        var explicitRetry: (Bool, String?)?
        explicitHelper.setDisableSleep(false, leaseSeconds: 30) { explicitRetry = ($0, $1) }
        XCTAssertEqual(explicitRetry?.0, true)
        XCTAssertNil(explicitRetry?.1)
        XCTAssertEqual(explicitSystem.recordedWrites, ["1", "0"])
        XCTAssertTrue(explicitSystem.currentDisableSleep)
        XCTAssertFalse(FileManager.default.fileExists(atPath: explicitMarker.path))
        XCTAssertFalse(queryRecoveryPending(explicitHelper))

        let (timerHelper, timerSystem, timerMarker, timerDir) = try prepareDeleteFailure(retryInterval: 0.05)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: timerDir.path)
        timerSystem.setDisableSleep(true)
        XCTAssertTrue(waitUntil { !self.queryRecoveryPending(timerHelper) })
        XCTAssertEqual(timerSystem.recordedWrites, ["1", "0"])
        XCTAssertTrue(timerSystem.currentDisableSleep)
        XCTAssertFalse(FileManager.default.fileExists(atPath: timerMarker.path))

        var restartResult: (DeckBarPowerHelper?, SimulatedSystem, URL, URL) = try prepareDeleteFailure(retryInterval: 30)
        restartResult.0 = nil
        let (_, restartSystem, restartMarker, restartDir) = restartResult
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: restartDir.path)
        restartSystem.setDisableSleep(true)
        let restartedAfterChmod = DeckBarPowerHelper(
            pmsetRunner: { try restartSystem.run($0) },
            pmsetOutputRunner: { _ in try restartSystem.read() },
            leaseMarkerURL: restartMarker,
            recoveryRetryIntervalSeconds: 30
        )
        XCTAssertFalse(queryRecoveryPending(restartedAfterChmod))
        XCTAssertEqual(restartSystem.recordedWrites, ["1", "0"])
        XCTAssertTrue(restartSystem.currentDisableSleep)
        XCTAssertFalse(FileManager.default.fileExists(atPath: restartMarker.path))

        var stillLockedResult: (DeckBarPowerHelper?, SimulatedSystem, URL, URL) = try prepareDeleteFailure(retryInterval: 0.05)
        stillLockedResult.0 = nil
        let (_, stillLockedSystem, stillLockedMarker, stillLockedDir) = stillLockedResult
        stillLockedSystem.setDisableSleep(true)
        let restartedWhileLocked = DeckBarPowerHelper(
            pmsetRunner: { try stillLockedSystem.run($0) },
            pmsetOutputRunner: { _ in try stillLockedSystem.read() },
            leaseMarkerURL: stillLockedMarker,
            recoveryRetryIntervalSeconds: 0.05
        )
        XCTAssertTrue(queryRecoveryPending(restartedWhileLocked))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stillLockedDir.path)
        XCTAssertTrue(waitUntil { !self.queryRecoveryPending(restartedWhileLocked) })
        XCTAssertEqual(stillLockedSystem.recordedWrites, ["1", "0"])
        XCTAssertTrue(stillLockedSystem.currentDisableSleep)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stillLockedMarker.path))
    }
}
#endif
