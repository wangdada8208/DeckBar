import Foundation
import XCTest
@testable import DeckBarCore

final class ClamshellHelperRegistrationTests: XCTestCase {
    private func assertLocalizedChinese(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(
            text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) },
            "Expected localized Chinese message, got: \(text)",
            file: file,
            line: line
        )
        let lower = text.lowercased()
        XCTAssertFalse(lower.contains("operation not permitted"), file: file, line: line)
        XCTAssertFalse(lower.contains("the operation couldn't be completed"), file: file, line: line)
        XCTAssertFalse(lower.contains("the operation couldn’t be completed"), file: file, line: line)
        XCTAssertFalse(lower.contains("error domain="), file: file, line: line)
    }

    func testRegisterThrowingEPERMWhileEnteringNeedsApprovalReturnsNeedsApproval() {
        var currentStatus: ClamshellHelperStatus = .notInstalled
        var registerCalls = 0

        let outcome = ClamshellHelperRegistration.installOutcome(
            status: { currentStatus },
            register: {
                registerCalls += 1
                currentStatus = .needsApproval
                throw NSError(
                    domain: "SMAppServiceErrorDomain",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "The operation couldn't be completed. Operation not permitted"]
                )
            }
        )

        XCTAssertEqual(outcome.status, .needsApproval)
        XCTAssertTrue(outcome.requiresSystemApprovalGuide)
        XCTAssertNil(outcome.diagnosticMessage)
        XCTAssertEqual(registerCalls, 1)
    }

    func testRegisterWhileNeedsApprovalDoesNotUnregisterAndRequestsGuideOnEPERM() {
        var registerCalls = 0

        let outcome = ClamshellHelperRegistration.installOutcome(
            status: { .needsApproval },
            register: {
                registerCalls += 1
                throw NSError(domain: NSPOSIXErrorDomain, code: 1, userInfo: nil)
            }
        )

        XCTAssertEqual(outcome.status, .needsApproval)
        XCTAssertTrue(outcome.requiresSystemApprovalGuide)
        XCTAssertNil(outcome.diagnosticMessage)
        XCTAssertEqual(registerCalls, 1)
    }

    func testReregisterFromNeedsApprovalCanTransitionToReady() {
        var currentStatus: ClamshellHelperStatus = .needsApproval
        var registerCalls = 0

        let outcome = ClamshellHelperRegistration.installOutcome(
            status: { currentStatus },
            register: {
                registerCalls += 1
                currentStatus = .ready
            }
        )

        XCTAssertEqual(outcome.status, .ready)
        XCTAssertFalse(outcome.requiresSystemApprovalGuide)
        XCTAssertNil(outcome.diagnosticMessage)
        XCTAssertEqual(registerCalls, 1)
    }

    func testAlreadyReadyReturnsReadyWithoutCallingRegister() {
        var registerCalls = 0

        let outcome = ClamshellHelperRegistration.installOutcome(
            status: { .ready },
            register: { registerCalls += 1 }
        )

        XCTAssertEqual(outcome.status, .ready)
        XCTAssertFalse(outcome.requiresSystemApprovalGuide)
        XCTAssertEqual(registerCalls, 0)
    }

    func testUnavailableStatusShortCircuitsWithoutRegistering() {
        var registerCalls = 0

        let outcome = ClamshellHelperRegistration.installOutcome(
            status: { .unavailable("特权助手描述文件未打包进应用。") },
            register: { registerCalls += 1 }
        )

        XCTAssertEqual(outcome.status, .unavailable("特权助手描述文件未打包进应用。"))
        XCTAssertFalse(outcome.requiresSystemApprovalGuide)
        XCTAssertEqual(outcome.diagnosticMessage, "特权助手描述文件未打包进应用。")
        XCTAssertEqual(registerCalls, 0)
    }

    func testGenuineEPERMWhenStillNotInstalledReturnsLocalizedChineseGuidanceAndRequestsGuide() {
        let error = NSError(
            domain: "SMAppServiceErrorDomain",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: "The operation couldn't be completed. Operation not permitted"]
        )

        let outcome = ClamshellHelperRegistration.installOutcome(
            status: { .notInstalled },
            register: { throw error }
        )

        guard case .unavailable(let message) = outcome.status else {
            return XCTFail("Expected .unavailable, got \(outcome.status)")
        }
        XCTAssertTrue(outcome.requiresSystemApprovalGuide)
        XCTAssertEqual(outcome.diagnosticMessage, message)
        assertLocalizedChinese(message)
        XCTAssertTrue(message.contains("登录项与扩展"))
    }

    func testRegisterSucceedingButRemainingNotInstalledRequestsGuide() {
        let outcome = ClamshellHelperRegistration.installOutcome(
            status: { .notInstalled },
            register: {}
        )

        XCTAssertEqual(outcome.status, .notInstalled)
        XCTAssertTrue(outcome.requiresSystemApprovalGuide)
        XCTAssertNil(outcome.diagnosticMessage)
    }

    func testUnexpectedErrorWhenStillNotInstalledFormatsCleanlyWithoutGuide() {
        let error = NSError(domain: "TestDomain", code: 42, userInfo: nil)

        let outcome = ClamshellHelperRegistration.installOutcome(
            status: { .notInstalled },
            register: { throw error }
        )

        guard case .unavailable(let message) = outcome.status else {
            return XCTFail("Expected .unavailable, got \(outcome.status)")
        }
        XCTAssertFalse(outcome.requiresSystemApprovalGuide)
        assertLocalizedChinese(message)
        XCTAssertTrue(message.contains("42"))
    }

    func testFirstInstallUnexpectedErrorIsNotSwallowedEvenIfStatusBecomesNeedsApproval() {
        for posixCode in [5, 22] {
            var currentStatus: ClamshellHelperStatus = .notInstalled
            var formatterCalls = 0
            let outcome = ClamshellHelperRegistration.installOutcome(
                status: { currentStatus },
                register: {
                    currentStatus = .needsApproval
                    throw NSError(domain: NSPOSIXErrorDomain, code: posixCode, userInfo: nil)
                },
                formatError: { error in
                    formatterCalls += 1
                    return DeckBarErrorFormatter.clamshellInstallFailureMessage(for: error)
                }
            )

            guard case .unavailable(let message) = outcome.status else {
                return XCTFail("Expected .unavailable for POSIX \(posixCode), got \(outcome.status)")
            }
            XCTAssertFalse(outcome.requiresSystemApprovalGuide)
            XCTAssertEqual(formatterCalls, 1)
            assertLocalizedChinese(message)
            XCTAssertTrue(message.contains("\(posixCode)"))
            XCTAssertTrue(message.contains("登录项与扩展"))
        }
    }

    func testNeedsApprovalNonEPERMErrorSurfacesDiagnosticWithoutGuide() {
        for posixCode in [5, 22] {
            var formatterCalls = 0
            let outcome = ClamshellHelperRegistration.installOutcome(
                status: { .needsApproval },
                register: {
                    throw NSError(domain: NSPOSIXErrorDomain, code: posixCode, userInfo: nil)
                },
                formatError: { error in
                    formatterCalls += 1
                    return DeckBarErrorFormatter.clamshellInstallFailureMessage(for: error)
                }
            )

            guard case .unavailable(let message) = outcome.status else {
                return XCTFail("Expected .unavailable for POSIX \(posixCode), got \(outcome.status)")
            }
            XCTAssertFalse(outcome.requiresSystemApprovalGuide)
            XCTAssertEqual(formatterCalls, 1)
            assertLocalizedChinese(message)
            XCTAssertTrue(message.contains("\(posixCode)"))
            XCTAssertTrue(message.contains("登录项与扩展"))
        }
    }

    func testInstallConvenienceForwardsOutcomeStatus() {
        var currentStatus: ClamshellHelperStatus = .needsApproval
        let result = ClamshellHelperRegistration.install(
            status: { currentStatus },
            register: {
                currentStatus = .ready
                throw NSError(domain: NSPOSIXErrorDomain, code: 1, userInfo: nil)
            }
        )

        XCTAssertEqual(result, .ready)
    }

    func testCoordinatorInstallInvalidatesInFlightPreInstallStatusCheck() async throws {
        final class AsyncLatch: @unchecked Sendable {
            private let lock = NSLock()
            private var signaled = false
            private var waiters: [CheckedContinuation<Void, Never>] = []

            func signal() {
                lock.lock()
                if signaled {
                    lock.unlock()
                    return
                }
                signaled = true
                let pending = waiters
                waiters.removeAll()
                lock.unlock()
                for waiter in pending {
                    waiter.resume()
                }
            }

            func wait() async {
                await withCheckedContinuation { continuation in
                    lock.lock()
                    if signaled {
                        lock.unlock()
                        continuation.resume()
                    } else {
                        waiters.append(continuation)
                        lock.unlock()
                    }
                }
            }
        }

        final class GatedClamshellBackend: ClamshellBackend, @unchecked Sendable {
            private let lock = NSLock()
            private var currentStatus: ClamshellHelperStatus = .notInstalled
            private var statusCallCount = 0
            let firstStatusEntered = AsyncLatch()
            let releaseFirstStatus = DispatchSemaphore(value: 0)
            let installCompleted = AsyncLatch()

            var totalStatusCalls: Int {
                lock.lock()
                defer { lock.unlock() }
                return statusCallCount
            }

            func helperStatus() -> ClamshellHelperStatus {
                lock.lock()
                statusCallCount += 1
                let callIndex = statusCallCount
                let captured = currentStatus
                lock.unlock()

                if callIndex == 1 {
                    firstStatusEntered.signal()
                    _ = releaseFirstStatus.wait(timeout: .now() + 5)
                }
                return captured
            }

            func installHelper() -> ClamshellHelperStatus {
                lock.lock()
                currentStatus = .needsApproval
                lock.unlock()
                installCompleted.signal()
                return .needsApproval
            }

            func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?) {
                (false, nil)
            }

            func disarmSafely() async -> Bool { true }
        }

        let backend = GatedClamshellBackend()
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
            clamshellBackend: backend
        )

        let preInstallEval = Task {
            await coordinator.evaluateClamshellSafety()
        }
        await backend.firstStatusEntered.wait()

        let installTask = Task {
            await coordinator.installClamshellHelper()
        }
        await backend.installCompleted.wait()

        try await Task.sleep(for: .milliseconds(30))
        backend.releaseFirstStatus.signal()

        let installResult = await installTask.value
        _ = await preInstallEval.value
        let finalState = await coordinator.state

        XCTAssertEqual(installResult, .needsApproval)
        XCTAssertEqual(finalState.clamshellHelperStatus, .needsApproval)
        XCTAssertGreaterThanOrEqual(backend.totalStatusCalls, 2)
    }

    func testCoordinatorSurfacesAndClearsHelperPendingRecoveryError() async {
        final class RecoveryStatusBackend: ClamshellBackend, @unchecked Sendable {
            private let lock = NSLock()
            private var status = ClamshellHelperRuntimeStatus(
                isSleepDisabled: false,
                recoveryPending: true,
                recoveryErrorMessage: "上次合盖休眠保护尚未完成恢复，正在自动重试还原系统休眠设置。"
            )

            func setStatus(_ newStatus: ClamshellHelperRuntimeStatus) {
                lock.lock()
                status = newStatus
                lock.unlock()
            }

            func helperStatus() -> ClamshellHelperStatus { .ready }

            func helperRuntimeStatus() async -> ClamshellHelperRuntimeStatus? {
                lock.withLock { status }
            }

            func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?) {
                (false, "上次合盖休眠保护尚未完成恢复，正在重试还原系统休眠设置，请稍后重试。")
            }

            func disarmSafely() async -> Bool { false }
        }

        let backend = RecoveryStatusBackend()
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
            clamshellBackend: backend
        )

        _ = await coordinator.evaluateClamshellSafety()
        let pendingState = await coordinator.state
        XCTAssertEqual(pendingState.clamshellError, "上次合盖休眠保护尚未完成恢复，正在自动重试还原系统休眠设置。")

        backend.setStatus(ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: false))
        _ = await coordinator.evaluateClamshellSafety()
        let clearedState = await coordinator.state
        XCTAssertNil(clearedState.clamshellError)
    }

    func testCoordinatorPreservesPendingRecoveryErrorWhenRuntimeStatusSampleIsMissing() async {
        final class OptionalRecoveryStatusBackend: ClamshellBackend, @unchecked Sendable {
            private let lock = NSLock()
            private var status: ClamshellHelperRuntimeStatus? = ClamshellHelperRuntimeStatus(
                isSleepDisabled: false,
                recoveryPending: true,
                recoveryErrorMessage: "恢复仍在重试"
            )

            func setStatus(_ newStatus: ClamshellHelperRuntimeStatus?) {
                lock.lock()
                status = newStatus
                lock.unlock()
            }

            func helperStatus() -> ClamshellHelperStatus { .ready }

            func helperRuntimeStatus() async -> ClamshellHelperRuntimeStatus? {
                lock.withLock { status }
            }

            func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?) {
                (false, "恢复仍在重试")
            }

            func disarmSafely() async -> Bool { false }
        }

        let backend = OptionalRecoveryStatusBackend()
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
            clamshellBackend: backend
        )

        _ = await coordinator.evaluateClamshellSafety()
        let pendingState = await coordinator.state
        XCTAssertEqual(pendingState.clamshellError, "恢复仍在重试")

        backend.setStatus(nil)
        _ = await coordinator.evaluateClamshellSafety()
        let missingSampleState = await coordinator.state
        XCTAssertEqual(missingSampleState.clamshellError, "恢复仍在重试")

        await coordinator.clearClamshellError()
        _ = await coordinator.evaluateClamshellSafety()
        let restoredAfterClearState = await coordinator.state
        XCTAssertEqual(restoredAfterClearState.clamshellError, "恢复仍在重试")

        backend.setStatus(ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: false))
        _ = await coordinator.evaluateClamshellSafety()
        let clearedState = await coordinator.state
        XCTAssertNil(clearedState.clamshellError)
    }
}

final class ClamshellAuthGuidePolicyTests: XCTestCase {
    func testInstallLocationBlockerDetectsApplicationsVolumeAndOtherPaths() {
        XCTAssertNil(ClamshellGuideDiagnostics.installLocationBlocker(bundlePath: "/Applications/DeckBar.app"))
        XCTAssertNil(ClamshellGuideDiagnostics.installLocationBlocker(bundlePath: "/Applications/Utilities/DeckBar.app"))

        let dmgBlocker = ClamshellGuideDiagnostics.installLocationBlocker(bundlePath: "/Volumes/DeckBar/DeckBar.app")
        XCTAssertNotNil(dmgBlocker)
        XCTAssertTrue(dmgBlocker?.contains("磁盘映像") == true)

        let downloadsBlocker = ClamshellGuideDiagnostics.installLocationBlocker(bundlePath: "/Users/alice/Downloads/DeckBar.app")
        XCTAssertNotNil(downloadsBlocker)
        XCTAssertTrue(downloadsBlocker?.contains("/Applications") == true)
    }

    func testWindowLayoutPlacesPanelBesideSettingsWithClampedFallback() {
        let visible = ClamshellGuideRect(x: 0, y: 0, width: 1440, height: 900)
        let panel = ClamshellGuideSize(width: 328, height: 340)

        let centeredSettings = ClamshellGuideRect(x: 200, y: 180, width: 720, height: 600)
        let rightFrame = ClamshellGuideWindowLayout.frame(
            panelSize: panel,
            visibleFrame: visible,
            settingsWindowFrame: centeredSettings
        )
        XCTAssertEqual(rightFrame.minX, centeredSettings.maxX + 14, accuracy: 0.1)
        XCTAssertEqual(rightFrame.maxY, centeredSettings.maxY, accuracy: 0.1)
        XCTAssertEqual(rightFrame.width, 328, accuracy: 0.1)

        let rightEdgeSettings = ClamshellGuideRect(x: 700, y: 180, width: 720, height: 600)
        let leftFrame = ClamshellGuideWindowLayout.frame(
            panelSize: panel,
            visibleFrame: visible,
            settingsWindowFrame: rightEdgeSettings
        )
        XCTAssertEqual(leftFrame.maxX, rightEdgeSettings.minX - 14, accuracy: 0.1)
        XCTAssertEqual(leftFrame.maxY, rightEdgeSettings.maxY, accuracy: 0.1)

        let fullWidthSettings = ClamshellGuideRect(x: 40, y: 120, width: 1360, height: 700)
        let fallbackFromWide = ClamshellGuideWindowLayout.frame(
            panelSize: panel,
            visibleFrame: visible,
            settingsWindowFrame: fullWidthSettings
        )
        XCTAssertEqual(fallbackFromWide.maxX, visible.maxX - 16, accuracy: 0.1)
        XCTAssertGreaterThanOrEqual(fallbackFromWide.minY, visible.minY + 16)
        XCTAssertLessThanOrEqual(fallbackFromWide.maxY, visible.maxY - 16)

        let fallbackWithoutSettings = ClamshellGuideWindowLayout.frame(
            panelSize: panel,
            visibleFrame: visible,
            settingsWindowFrame: nil
        )
        XCTAssertEqual(fallbackWithoutSettings.maxX, visible.maxX - 16, accuracy: 0.1)
        XCTAssertEqual(fallbackWithoutSettings.maxY, visible.maxY - 40, accuracy: 0.1)
    }
}
