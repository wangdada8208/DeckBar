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
}
#endif
