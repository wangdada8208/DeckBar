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

    private func makeHelper(recorder: CommandRecorder) -> DeckBarPowerHelper {
        DeckBarPowerHelper(pmsetRunner: { command in recorder.record(command) })
    }

    private func queryEnabled(_ helper: DeckBarPowerHelper) -> Bool {
        var result: NSDictionary?
        helper.queryStatus { result = $0 }
        return (result?["disableSleepEnabled"] as? NSNumber)?.boolValue ?? false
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
}
#endif
