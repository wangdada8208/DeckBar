import Foundation
import XCTest

@testable import DeckBarCore

final class ProtectionIndicatorTests: XCTestCase {
    private func makeTrackedPlistData(entries: [[String: Any]]) throws -> Data {
        try TrackedApplicationsTable.encodeBinaryPlist(entries)
    }

    private func makeDisplayInUseStateData(
        clients: [[String: Any]] = [],
        usage: [[String: Any]] = []
    ) throws -> Data {
        let dict: [String: Any] = [
            "version": 1,
            "session": "test-session",
            "clients": clients,
            "usage": usage
        ]
        return try PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
    }

    func testOSVersionSupportBoundaries() {
        XCTAssertFalse(ProtectionIndicatorConstants.isSupportedOSVersion(major: 15, minor: 5))
        XCTAssertFalse(ProtectionIndicatorConstants.isSupportedOSVersion(major: 26, minor: 9))
        XCTAssertFalse(ProtectionIndicatorConstants.isSupportedOSVersion(major: 27, minor: 2))
        XCTAssertTrue(ProtectionIndicatorConstants.isSupportedOSVersion(major: 27, minor: 3))
        XCTAssertTrue(ProtectionIndicatorConstants.isSupportedOSVersion(major: 27, minor: 4))
        XCTAssertTrue(ProtectionIndicatorConstants.isSupportedOSVersion(major: 28, minor: 0))
    }

    func testStatusBadgeAndAuthorizationFlags() {
        XCTAssertFalse(ProtectionIndicatorStatus.unsupported(reason: "old").isAuthorized)
        XCTAssertFalse(
            ProtectionIndicatorStatus.needsAuthorization(controlCenterGranted: true, universalAccessGranted: false)
                .isAuthorized)
        XCTAssertTrue(ProtectionIndicatorStatus.ready.isAuthorized)
        XCTAssertTrue(ProtectionIndicatorStatus.active.isAuthorized)
        XCTAssertTrue(ProtectionIndicatorStatus.restored.isAuthorized)
        XCTAssertTrue(ProtectionIndicatorStatus.error(message: "err").isAuthorized)
        XCTAssertEqual(ProtectionIndicatorStatus.active.badgeText, "已隐藏")
        XCTAssertEqual(ProtectionIndicatorStatus.restored.badgeText, "已恢复")
    }

    func testTrackedTableModifiesOnlyTargetAndPreservesOtherAppsAndUnknownFields() throws {
        let otherKey = TrackedApplicationsTable.makeTargetKey(bundleID: "com.example.OtherApp")
        let otherVal: [String: Any] = [
            "isAllowed": true,
            "customMetadata": "keep-me",
            "location": otherKey
        ]
        let agentKey = TrackedApplicationsTable.makeTargetKey(bundleID: ProtectionIndicatorConstants.agentBundleID)
        let agentVal: [String: Any] = [
            "isAllowed": true,
            "unknownFutureField": "preserve-verbatim",
            "location": agentKey
        ]
        let thirdKey = TrackedApplicationsTable.makeTargetKey(bundleID: "com.example.ThirdApp")
        let thirdVal: [String: Any] = [
            "isAllowed": false,
            "location": thirdKey
        ]

        let raw = try makeTrackedPlistData(entries: [otherKey, otherVal, agentKey, agentVal, thirdKey, thirdVal])
        let table = try TrackedApplicationsTable(data: raw)
        XCTAssertEqual(table.entryCount, 3)
        XCTAssertEqual(table.targetIndex, 2)
        XCTAssertEqual(table.allowed, true)

        let snapshot = try table.captureTargetSnapshot()
        let hidden = try table.settingAllowed(false)
        XCTAssertEqual(hidden.allowed, false)
        let summaryAfterHide = try hidden.allEntriesSummary()
        XCTAssertEqual(summaryAfterHide.count, 3)
        XCTAssertEqual(summaryAfterHide[0].bundleID, "com.example.OtherApp")
        XCTAssertEqual(summaryAfterHide[0].isAllowed, true)
        XCTAssertEqual(summaryAfterHide[1].bundleID, ProtectionIndicatorConstants.agentBundleID)
        XCTAssertEqual(summaryAfterHide[1].isAllowed, false)
        XCTAssertEqual(summaryAfterHide[2].bundleID, "com.example.ThirdApp")
        XCTAssertEqual(summaryAfterHide[2].isAllowed, false)

        // Simulate another app toggling while hidden, then restore our snapshot.
        let modifiedOtherRaw = try makeTrackedPlistData(entries: [
            otherKey,
            ["isAllowed": false, "customMetadata": "keep-me", "location": otherKey],
            agentKey,
            ["isAllowed": false, "location": agentKey],
            thirdKey,
            ["isAllowed": true, "location": thirdKey]
        ])
        let concurrentTable = try TrackedApplicationsTable(data: modifiedOtherRaw)
        let restored = try concurrentTable.restoring(from: snapshot)
        XCTAssertEqual(restored.allowed, true)

        let decodedRestored =
            try PropertyListSerialization.propertyList(
                from: restored.data, options: [], format: nil
            ) as? [[String: Any]]
        XCTAssertEqual(decodedRestored?[1]["isAllowed"] as? Bool, false)
        XCTAssertEqual(decodedRestored?[1]["customMetadata"] as? String, "keep-me")
        XCTAssertEqual(decodedRestored?[3]["unknownFutureField"] as? String, "preserve-verbatim")
        XCTAssertEqual(decodedRestored?[5]["isAllowed"] as? Bool, true)
    }

    func testTrackedTableInsertsAndRemovesWhenTargetOriginallyAbsent() throws {
        let otherKey = TrackedApplicationsTable.makeTargetKey(bundleID: "com.example.OnlyApp")
        let raw = try makeTrackedPlistData(entries: [otherKey, ["isAllowed": true, "location": otherKey]])
        let table = try TrackedApplicationsTable(data: raw)
        XCTAssertNil(table.targetIndex)
        XCTAssertNil(table.allowed)

        let snapshot = try table.captureTargetSnapshot()
        let hidden = try table.settingAllowed(false)
        XCTAssertEqual(hidden.entryCount, 2)
        XCTAssertEqual(hidden.allowed, false)
        XCTAssertEqual(hidden.targetIndex, 0)

        let restored = try hidden.restoring(from: snapshot)
        XCTAssertEqual(restored.entryCount, 1)
        XCTAssertNil(restored.targetIndex)
        XCTAssertNil(restored.allowed)
        let summary = try restored.allEntriesSummary()
        XCTAssertEqual(summary.first?.bundleID, "com.example.OnlyApp")
    }

    func testTrackedTableRejectsMalformedAndDuplicateInputs() throws {
        XCTAssertThrowsError(try TrackedApplicationsTable(data: Data()))
        XCTAssertThrowsError(try TrackedApplicationsTable(data: Data("not a plist".utf8)))

        let agentKey = TrackedApplicationsTable.makeTargetKey(bundleID: ProtectionIndicatorConstants.agentBundleID)
        let oddRaw = try makeTrackedPlistData(entries: [agentKey])
        XCTAssertThrowsError(try TrackedApplicationsTable(data: oddRaw))

        let intAllowedRaw = try makeTrackedPlistData(entries: [agentKey, ["isAllowed": 1]])
        XCTAssertThrowsError(try TrackedApplicationsTable(data: intAllowedRaw))

        let dupRaw = try makeTrackedPlistData(entries: [
            agentKey, ["isAllowed": true],
            agentKey, ["isAllowed": false]
        ])
        XCTAssertThrowsError(try TrackedApplicationsTable(data: dupRaw)) { error in
            XCTAssertEqual(error as? ProtectionIndicatorError, .duplicateTrackedTarget)
        }

        let validRaw = try makeTrackedPlistData(entries: [agentKey, ["isAllowed": true]])
        let table = try TrackedApplicationsTable(data: validRaw)
        XCTAssertThrowsError(try table.restoring(from: Data("corrupt".utf8))) { error in
            XCTAssertEqual(error as? ProtectionIndicatorError, .invalidSnapshot)
        }
    }

    func testLiveActivityClientExtractionAndNormalization() throws {
        XCTAssertEqual(LiveActivityClientsCodec.normalizeIdentityKey("bundle:com.foo.bar"), "com.foo.bar")
        XCTAssertEqual(
            LiveActivityClientsCodec.normalizeIdentityKey("path:/Applications/Foo.app"), "/Applications/Foo.app")
        XCTAssertNil(LiveActivityClientsCodec.normalizeIdentityKey("bundle:"))
        XCTAssertNil(LiveActivityClientsCodec.normalizeIdentityKey(""))

        let blob = try makeDisplayInUseStateData(
            clients: [
                ["client": ["identityKey": "bundle:com.example.ClientA", "displayName": "Client A"]],
                ["client": ["identityKey": "path:/Applications/Helper.app", "displayName": "Helper"]]
            ],
            usage: [
                [
                    "source": ["identityKey": "bundle:com.example.SourceB", "displayName": "Source B"],
                    "target": ["identityKey": "bundle:com.example.UnrelatedTarget"]
                ]
            ]
        )
        let uaDict: [String: Any] = [
            ProtectionIndicatorConstants.displayInUseStateKey: blob,
            ProtectionIndicatorConstants.hiddenClientsKey: ["com.example.UserHidden", "com.example.UserHidden"]
        ]

        let detected = try LiveActivityClientsCodec.extractClientIDs(fromUniversalAccessDict: uaDict)
        XCTAssertEqual(
            detected,
            [
                "com.example.ClientA",
                "/Applications/Helper.app",
                "com.example.SourceB"
            ])
        XCTAssertFalse(detected.contains("com.example.UnrelatedTarget"))

        let hidden = try LiveActivityClientsCodec.extractHiddenClients(fromUniversalAccessDict: uaDict)
        XCTAssertEqual(hidden, ["com.example.UserHidden"])
        XCTAssertEqual(
            try LiveActivityClientsCodec.extractOrderedHiddenClients(fromUniversalAccessDict: uaDict),
            ["com.example.UserHidden"]
        )

        // Missing keys mean empty sets, not errors.
        XCTAssertEqual(try LiveActivityClientsCodec.extractHiddenClients(fromUniversalAccessDict: [:]), [])
        XCTAssertEqual(try LiveActivityClientsCodec.extractClientIDs(fromUniversalAccessDict: [:]), [])

        // Wrong formats fail cleanly.
        XCTAssertThrowsError(
            try LiveActivityClientsCodec.extractHiddenClients(fromUniversalAccessDict: [
                ProtectionIndicatorConstants.hiddenClientsKey: "not-an-array"
            ]))
        XCTAssertThrowsError(
            try LiveActivityClientsCodec.extractClientIDs(fromUniversalAccessDict: [
                ProtectionIndicatorConstants.displayInUseStateKey: Data("broken".utf8)
            ]))
    }

    func testLiveActivityHideRestoreAndReconcilePreserveUserOptOuts() {
        let hidePlan = LiveActivityClientsCodec.planHide(
            detectedClients: ["com.a", "com.b", "com.user"],
            currentlyHidden: ["com.user"],
            previouslyManaged: ["com.prev"]
        )
        XCTAssertEqual(hidePlan.clientsToChange, ["com.a", "com.b"])
        XCTAssertTrue(hidePlan.hide)
        XCTAssertEqual(hidePlan.updatedManagedClients, ["com.a", "com.b", "com.prev"])

        let restorePlan = LiveActivityClientsCodec.planRestore(
            currentlyHidden: ["com.a", "com.user", "com.manual"],
            previouslyManaged: Set(hidePlan.updatedManagedClients)
        )
        XCTAssertEqual(restorePlan.clientsToChange, ["com.a"])
        XCTAssertFalse(restorePlan.hide)
        XCTAssertEqual(restorePlan.updatedManagedClients, [])

        let reconciled = LiveActivityClientsCodec.reconcileManagedClients(
            intendedManaged: ["com.a", "com.b", "com.c"],
            persistedHidden: ["com.a", "com.c", "com.user"]
        )
        XCTAssertEqual(reconciled, ["com.a", "com.c"])

        let added = LiveActivityClientsCodec.applyClientChanges(
            to: ["com.user", "com.a", "com.user"],
            ids: ["com.a", "com.b"],
            hidden: true
        )
        XCTAssertEqual(added, ["com.user", "com.a", "com.b"])

        let removed = LiveActivityClientsCodec.applyClientChanges(
            to: added,
            ids: ["com.a"],
            hidden: false
        )
        XCTAssertEqual(removed, ["com.user", "com.b"])
    }

    func testConfigCodableAndSnapshotStateHelpers() throws {
        var config = ProtectionIndicatorConfig()
        XCTAssertFalse(config.hasSavedControlCenterSnapshot)
        XCTAssertFalse(config.hasPendingRestore)

        config.isEnabled = true
        config.originalTrackedEntryData = Data([0x01, 0x02])
        config.originalVisibilityCurrentHost = .absent
        config.originalVisibilityAnyHost = .value(true)
        config.managedLiveActivityClientIDs = ["com.example.App"]

        XCTAssertTrue(config.hasSavedControlCenterSnapshot)
        XCTAssertTrue(config.hasPendingRestore)

        let encoded = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(ProtectionIndicatorConfig.self, from: encoded)
        XCTAssertEqual(decoded, config)

        config.clearControlCenterSnapshot()
        XCTAssertFalse(config.hasSavedControlCenterSnapshot)
        XCTAssertTrue(config.hasPendingRestore)

        config.clearLiveActivityTracking()
        XCTAssertFalse(config.hasPendingRestore)
    }

    func testStateMachineNudgeBackoffAndSleepLockGuards() {
        var fsm = ProtectionIndicatorStateMachine()

        XCTAssertEqual(
            fsm.decide(isEnabled: false, reason: .manual, currentAllowed: false, autosaveVisible: true, now: 10),
            .skip
        )

        fsm.setLocked(true)
        XCTAssertEqual(
            fsm.decide(isEnabled: true, reason: .periodic, currentAllowed: false, autosaveVisible: true, now: 10),
            .skip
        )
        fsm.setLocked(false)

        fsm.setSleeping(true)
        XCTAssertEqual(
            fsm.decide(isEnabled: true, reason: .wake, currentAllowed: false, autosaveVisible: true, now: 10),
            .skip
        )
        fsm.setSleeping(false)

        // Background trigger skipped when autosaveVisible is not true.
        XCTAssertEqual(
            fsm.decide(isEnabled: true, reason: .periodic, currentAllowed: false, autosaveVisible: false, now: 10),
            .skip
        )
        XCTAssertEqual(
            fsm.decide(isEnabled: true, reason: .periodic, currentAllowed: false, autosaveVisible: nil, now: 10),
            .skip
        )

        // Nudge cycle required when currentAllowed is already false or missing.
        XCTAssertEqual(
            fsm.decide(isEnabled: true, reason: .toggle, currentAllowed: false, autosaveVisible: nil, now: 10),
            .run(requiresNudgeCycle: true)
        )
        XCTAssertEqual(
            fsm.decide(isEnabled: true, reason: .toggle, currentAllowed: nil, autosaveVisible: nil, now: 10),
            .run(requiresNudgeCycle: true)
        )
        XCTAssertEqual(
            fsm.decide(isEnabled: true, reason: .toggle, currentAllowed: true, autosaveVisible: nil, now: 10),
            .run(requiresNudgeCycle: false)
        )

        // Re-entrancy skipped while applying.
        fsm.beginApply()
        XCTAssertEqual(
            fsm.decide(isEnabled: true, reason: .manual, currentAllowed: false, autosaveVisible: true, now: 10),
            .skip
        )

        // Exponential backoff: 5s, 15s, 45s, capped at 120s.
        fsm.finishApplyFailure(now: 100)
        XCTAssertEqual(fsm.consecutiveFailures, 1)
        XCTAssertEqual(fsm.nextAllowedAttemptUptime, 105)
        XCTAssertEqual(
            fsm.decide(isEnabled: true, reason: .periodic, currentAllowed: false, autosaveVisible: true, now: 102),
            .deferUntil(uptime: 105)
        )
        // Forced reason bypasses backoff.
        XCTAssertEqual(
            fsm.decide(isEnabled: true, reason: .manual, currentAllowed: false, autosaveVisible: false, now: 102),
            .run(requiresNudgeCycle: true)
        )

        fsm.finishApplyFailure(now: 105)
        XCTAssertEqual(fsm.nextAllowedAttemptUptime, 120)
        fsm.finishApplyFailure(now: 120)
        XCTAssertEqual(fsm.nextAllowedAttemptUptime, 165)
        fsm.finishApplyFailure(now: 165)
        XCTAssertEqual(fsm.nextAllowedAttemptUptime, 285)  // capped at 120s

        fsm.finishApplySuccess(now: 300)
        XCTAssertEqual(fsm.consecutiveFailures, 0)
        XCTAssertEqual(fsm.lastSuccessfulApplyUptime, 300)
        XCTAssertEqual(fsm.nextAllowedAttemptUptime, 301.5)
    }
}
