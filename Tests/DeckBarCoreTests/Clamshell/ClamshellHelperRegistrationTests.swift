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

    func testInitialNeedsApprovalShortCircuitsAndRequestsGuideWithoutRegistering() {
        var registerCalls = 0

        let outcome = ClamshellHelperRegistration.installOutcome(
            status: { .needsApproval },
            register: {
                registerCalls += 1
                throw NSError(domain: "SMAppServiceErrorDomain", code: 11, userInfo: nil)
            }
        )

        XCTAssertEqual(outcome.status, .needsApproval)
        XCTAssertTrue(outcome.requiresSystemApprovalGuide)
        XCTAssertNil(outcome.diagnosticMessage)
        XCTAssertEqual(registerCalls, 0)
    }

    func testServiceManagementCodes11And12EnteringNeedsApprovalRequestGuideWithoutError() {
        for domain in ["SMAppServiceErrorDomain", "kSMErrorDomainFramework", "kSMErrorDomainLaunchd"] {
            for code in [11, 12] {
                var currentStatus: ClamshellHelperStatus = .notInstalled
                var registerCalls = 0
                let outcome = ClamshellHelperRegistration.installOutcome(
                    status: { currentStatus },
                    register: {
                        registerCalls += 1
                        currentStatus = .needsApproval
                        throw NSError(domain: domain, code: code, userInfo: nil)
                    }
                )

                XCTAssertEqual(outcome.status, .needsApproval, "\(domain)/\(code)")
                XCTAssertTrue(outcome.requiresSystemApprovalGuide, "\(domain)/\(code)")
                XCTAssertNil(outcome.diagnosticMessage, "\(domain)/\(code)")
                XCTAssertEqual(registerCalls, 1, "\(domain)/\(code)")
            }
        }
    }

    func testNotInstalledDeniedByUserCode11ReturnsLocalizedChineseAndRequestsGuide() {
        for domain in ["SMAppServiceErrorDomain", "kSMErrorDomainFramework", "kSMErrorDomainLaunchd"] {
            let outcome = ClamshellHelperRegistration.installOutcome(
                status: { .notInstalled },
                register: { throw NSError(domain: domain, code: 11, userInfo: nil) }
            )

            guard case .unavailable(let message) = outcome.status else {
                return XCTFail("Expected .unavailable for \(domain)/11, got \(outcome.status)")
            }
            XCTAssertTrue(outcome.requiresSystemApprovalGuide, "\(domain)/11")
            XCTAssertEqual(outcome.diagnosticMessage, message, "\(domain)/11")
            assertLocalizedChinese(message)
            XCTAssertTrue(message.contains("登录项与扩展"))
        }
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
        let errors: [(NSError, String)] = [
            (NSError(domain: "SMAppServiceErrorDomain", code: 3, userInfo: nil), "3"),
            (NSError(domain: "SMAppServiceErrorDomain", code: 10, userInfo: nil), "10"),
            (NSError(domain: NSPOSIXErrorDomain, code: 22, userInfo: nil), "22"),
            (NSError(domain: "TestDomain", code: 42, userInfo: nil), "42")
        ]

        for (error, codeText) in errors {
            let outcome = ClamshellHelperRegistration.installOutcome(
                status: { .notInstalled },
                register: { throw error }
            )

            guard case .unavailable(let message) = outcome.status else {
                return XCTFail("Expected .unavailable for \(error.domain)/\(error.code), got \(outcome.status)")
            }
            XCTAssertFalse(outcome.requiresSystemApprovalGuide, "\(error.domain)/\(error.code)")
            assertLocalizedChinese(message)
            XCTAssertTrue(message.contains(codeText), "\(error.domain)/\(error.code): \(message)")
        }
    }

    func testFirstInstallUnexpectedErrorBecomingNeedsApprovalStillRequestsGuideWithDiagnostic() {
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

            XCTAssertEqual(outcome.status, .needsApproval, "POSIX \(posixCode)")
            XCTAssertTrue(outcome.requiresSystemApprovalGuide, "POSIX \(posixCode)")
            XCTAssertEqual(formatterCalls, 1)
            guard let message = outcome.diagnosticMessage else {
                return XCTFail("Expected diagnosticMessage for POSIX \(posixCode)")
            }
            assertLocalizedChinese(message)
            XCTAssertTrue(message.contains("\(posixCode)"))
            XCTAssertTrue(message.contains("登录项与扩展"))
        }
    }

    func testInstallConvenienceForwardsOutcomeStatus() {
        var currentStatus: ClamshellHelperStatus = .notInstalled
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

    func testCheckClamshellHelperHealthReportsUnresponsiveWhenApprovedButRuntimeNil() async {
        final class UnresponsiveApprovedBackend: ClamshellBackend, @unchecked Sendable {
            func helperStatus() -> ClamshellHelperStatus { .ready }
            func helperRuntimeStatus() async -> ClamshellHelperRuntimeStatus? { nil }
            func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?) { (false, nil) }
            func disarmSafely() async -> Bool { false }
        }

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
            clamshellBackend: UnresponsiveApprovedBackend()
        )

        let check = await coordinator.checkClamshellHelperHealth()
        XCTAssertEqual(check.registrationStatus, .ready)
        XCTAssertEqual(check.runtimeHealth, .unresponsive)
        XCTAssertFalse(check.isReady)
        XCTAssertTrue(check.isApprovedAwaitingRuntime)
        let message = tryUnwrapMessage(check.diagnosticMessage)
        assertLocalizedChinese(message)
        XCTAssertEqual(message, DeckBarErrorFormatter.clamshellApprovedUnresponsiveMessage)
    }

    func testCheckClamshellHelperHealthReportsRecoveringPreservesErrorAcrossNilThenTransitionsHealthy() async {
        final class FlakyRecoveryBackend: ClamshellBackend, @unchecked Sendable {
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
            func helperRuntimeStatus() async -> ClamshellHelperRuntimeStatus? { lock.withLock { status } }
            func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?) { (false, "恢复仍在重试") }
            func disarmSafely() async -> Bool { false }
        }

        let backend = FlakyRecoveryBackend()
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

        let recovering = await coordinator.checkClamshellHelperHealth()
        XCTAssertEqual(recovering.registrationStatus, .ready)
        XCTAssertEqual(recovering.runtimeHealth, .recovering(message: "恢复仍在重试"))
        XCTAssertEqual(recovering.diagnosticMessage, "恢复仍在重试")
        XCTAssertFalse(recovering.isReady)
        XCTAssertTrue(recovering.isApprovedAwaitingRuntime)
        let recoveringState = await coordinator.state
        XCTAssertEqual(recoveringState.clamshellError, "恢复仍在重试")

        backend.setStatus(nil)
        let unresponsiveDuringRecovery = await coordinator.checkClamshellHelperHealth()
        XCTAssertEqual(unresponsiveDuringRecovery.registrationStatus, .ready)
        XCTAssertEqual(unresponsiveDuringRecovery.runtimeHealth, .unresponsive)
        XCTAssertEqual(unresponsiveDuringRecovery.diagnosticMessage, "恢复仍在重试")
        XCTAssertFalse(unresponsiveDuringRecovery.isReady)
        let missingSampleState = await coordinator.state
        XCTAssertEqual(missingSampleState.clamshellError, "恢复仍在重试")

        backend.setStatus(ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: false))
        let healthy = await coordinator.checkClamshellHelperHealth()
        XCTAssertEqual(healthy.registrationStatus, .ready)
        XCTAssertEqual(healthy.runtimeHealth, .healthy)
        XCTAssertNil(healthy.diagnosticMessage)
        XCTAssertTrue(healthy.isReady)
        XCTAssertFalse(healthy.isApprovedAwaitingRuntime)
        let healthyState = await coordinator.state
        XCTAssertNil(healthyState.clamshellError)
    }

    func testCheckResultEvaluateCoversAllStates() {
        XCTAssertEqual(
            ClamshellAuthGuideCheckResult.evaluate(registrationStatus: .notInstalled, runtimeStatus: nil, clamshellError: nil),
            ClamshellAuthGuideCheckResult(registrationStatus: .notInstalled, runtimeHealth: .notApplicable, diagnosticMessage: nil)
        )
        XCTAssertEqual(
            ClamshellAuthGuideCheckResult.evaluate(registrationStatus: .needsApproval, runtimeStatus: nil, clamshellError: nil),
            ClamshellAuthGuideCheckResult(registrationStatus: .needsApproval, runtimeHealth: .notApplicable, diagnosticMessage: nil)
        )
        XCTAssertEqual(
            ClamshellAuthGuideCheckResult.evaluate(registrationStatus: .unavailable("缺失"), runtimeStatus: nil, clamshellError: nil),
            ClamshellAuthGuideCheckResult(registrationStatus: .unavailable("缺失"), runtimeHealth: .notApplicable, diagnosticMessage: "缺失")
        )
        XCTAssertEqual(
            ClamshellAuthGuideCheckResult.evaluate(registrationStatus: .ready, runtimeStatus: nil, clamshellError: nil),
            ClamshellAuthGuideCheckResult(
                registrationStatus: .ready,
                runtimeHealth: .unresponsive,
                diagnosticMessage: DeckBarErrorFormatter.clamshellApprovedUnresponsiveMessage
            )
        )
        XCTAssertEqual(
            ClamshellAuthGuideCheckResult.evaluate(
                registrationStatus: .ready,
                runtimeStatus: ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: true, recoveryErrorMessage: "恢复中"),
                clamshellError: nil
            ),
            ClamshellAuthGuideCheckResult(
                registrationStatus: .ready,
                runtimeHealth: .recovering(message: "恢复中"),
                diagnosticMessage: "恢复中"
            )
        )
        XCTAssertEqual(
            ClamshellAuthGuideCheckResult.evaluate(
                registrationStatus: .ready,
                runtimeStatus: ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: false),
                clamshellError: nil
            ),
            ClamshellAuthGuideCheckResult(
                registrationStatus: .ready,
                runtimeHealth: .healthy,
                diagnosticMessage: nil
            )
        )
    }

    func testCheckClamshellHelperHealthHandlesDisarmFailureIntoRecoveryThenRecoverySuccess() async {
        final class DisarmRecoveryBackend: ClamshellBackend, @unchecked Sendable {
            private let lock = NSLock()
            private var runtime: ClamshellHelperRuntimeStatus? = ClamshellHelperRuntimeStatus(
                isSleepDisabled: true,
                recoveryPending: false
            )
            private var nextDisarmResult: (success: Bool, errorMessage: String?) = (false, "pmset 执行失败，退出码 1。")
            private var postDisarmRuntime: ClamshellHelperRuntimeStatus? = ClamshellHelperRuntimeStatus(
                isSleepDisabled: false,
                recoveryPending: true,
                recoveryErrorMessage: "上次合盖休眠保护尚未完成恢复（pmset 退出码 1），正在自动重试。"
            )

            func setRuntime(_ newValue: ClamshellHelperRuntimeStatus?) {
                lock.withLock { runtime = newValue }
            }

            func helperStatus() -> ClamshellHelperStatus { .ready }

            func helperRuntimeStatus() async -> ClamshellHelperRuntimeStatus? {
                lock.withLock { runtime }
            }

            func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?) {
                lock.withLock {
                    if !enabled {
                        runtime = postDisarmRuntime
                        return nextDisarmResult
                    }
                    return (true, nil)
                }
            }

            func disarmSafely() async -> Bool { false }
        }

        let backend = DisarmRecoveryBackend()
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

        let expectedRecoveryMessage = "上次合盖休眠保护尚未完成恢复（pmset 退出码 1），正在自动重试。"
        let check1 = await coordinator.checkClamshellHelperHealth()
        XCTAssertEqual(check1.registrationStatus, .ready)
        XCTAssertEqual(check1.runtimeHealth, .recovering(message: expectedRecoveryMessage))
        XCTAssertFalse(check1.isReady)
        XCTAssertEqual(check1.diagnosticMessage, expectedRecoveryMessage)
        let state1 = await coordinator.state
        XCTAssertEqual(state1.clamshellError, expectedRecoveryMessage)
        XCTAssertFalse(state1.clamshellArmed)

        let check2 = await coordinator.checkClamshellHelperHealth()
        XCTAssertEqual(check2.runtimeHealth, .recovering(message: expectedRecoveryMessage))
        XCTAssertFalse(check2.isReady)

        backend.setRuntime(nil)
        let check3 = await coordinator.checkClamshellHelperHealth()
        XCTAssertEqual(check3.runtimeHealth, .unresponsive)
        XCTAssertEqual(check3.diagnosticMessage, expectedRecoveryMessage)
        XCTAssertFalse(check3.isReady)

        backend.setRuntime(ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: false))
        let check4 = await coordinator.checkClamshellHelperHealth()
        XCTAssertEqual(check4.runtimeHealth, .healthy)
        XCTAssertTrue(check4.isReady)
        XCTAssertNil(check4.diagnosticMessage)
        let state4 = await coordinator.state
        XCTAssertNil(state4.clamshellError)
    }

    func testCheckClamshellHelperHealthHandlesDisarmFailureIntoUnresponsiveThenHealthy() async {
        final class DisarmUnresponsiveBackend: ClamshellBackend, @unchecked Sendable {
            private let lock = NSLock()
            private var runtime: ClamshellHelperRuntimeStatus? = ClamshellHelperRuntimeStatus(
                isSleepDisabled: true,
                recoveryPending: false
            )

            func setRuntime(_ newValue: ClamshellHelperRuntimeStatus?) {
                lock.withLock { runtime = newValue }
            }

            func helperStatus() -> ClamshellHelperStatus { .ready }
            func helperRuntimeStatus() async -> ClamshellHelperRuntimeStatus? { lock.withLock { runtime } }

            func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?) {
                lock.withLock {
                    if !enabled {
                        runtime = nil
                        return (false, "特权助手无响应（5 秒超时）。")
                    }
                    return (true, nil)
                }
            }

            func disarmSafely() async -> Bool { false }
        }

        let backend = DisarmUnresponsiveBackend()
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

        let expectedMessage = "特权助手无响应（5 秒超时）。"
        let check1 = await coordinator.checkClamshellHelperHealth()
        XCTAssertEqual(check1.runtimeHealth, .unresponsive)
        XCTAssertFalse(check1.isReady)
        XCTAssertEqual(check1.diagnosticMessage, expectedMessage)
        let state1 = await coordinator.state
        XCTAssertEqual(state1.clamshellError, expectedMessage)

        let check2 = await coordinator.checkClamshellHelperHealth()
        XCTAssertEqual(check2.runtimeHealth, .unresponsive)
        XCTAssertFalse(check2.isReady)
        XCTAssertEqual(check2.diagnosticMessage, expectedMessage)

        backend.setRuntime(ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: false))
        let check3 = await coordinator.checkClamshellHelperHealth()
        XCTAssertEqual(check3.runtimeHealth, .healthy)
        XCTAssertTrue(check3.isReady)
        XCTAssertNil(check3.diagnosticMessage)
        let state3 = await coordinator.state
        XCTAssertNil(state3.clamshellError)
    }

    func testCheckClamshellHelperHealthHandlesDisarmFailureWithoutRecoveryFlagAndDoesNotBlockOnHistoricalArmError() async {
        final class FlexibleActionBackend: ClamshellBackend, @unchecked Sendable {
            private let lock = NSLock()
            var runtime: ClamshellHelperRuntimeStatus?
            var armResult: (success: Bool, errorMessage: String?) = (false, "系统助手未响应合盖休眠请求，请重试检测或检查登录项授权。")
            var disarmResult: (success: Bool, errorMessage: String?) = (false, "未能关闭合盖休眠保护，请重试检测或检查系统助手状态。")
            var postDisarmRuntime: ClamshellHelperRuntimeStatus?

            init(runtime: ClamshellHelperRuntimeStatus?) {
                self.runtime = runtime
                self.postDisarmRuntime = runtime
            }

            func configure(
                runtime: ClamshellHelperRuntimeStatus?,
                postDisarmRuntime: ClamshellHelperRuntimeStatus? = nil,
                disarmResult: (success: Bool, errorMessage: String?)? = nil,
                armResult: (success: Bool, errorMessage: String?)? = nil
            ) {
                lock.withLock {
                    self.runtime = runtime
                    if let postDisarmRuntime { self.postDisarmRuntime = postDisarmRuntime }
                    if let disarmResult { self.disarmResult = disarmResult }
                    if let armResult { self.armResult = armResult }
                }
            }

            func helperStatus() -> ClamshellHelperStatus { .ready }
            func helperRuntimeStatus() async -> ClamshellHelperRuntimeStatus? { lock.withLock { runtime } }

            func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?) {
                lock.withLock {
                    if enabled {
                        return armResult
                    }
                    runtime = postDisarmRuntime
                    if disarmResult.success {
                        runtime = ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: false)
                    }
                    return disarmResult
                }
            }

            func disarmSafely() async -> Bool { false }
        }

        func makeCoordinator(_ backend: FlexibleActionBackend) -> DeckBarCoordinator {
            DeckBarCoordinator(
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
        }

        let disarmError = "未能关闭合盖休眠保护，请重试检测或检查系统助手状态。"
        let backendA = FlexibleActionBackend(runtime: ClamshellHelperRuntimeStatus(isSleepDisabled: true, recoveryPending: false))
        let coordinatorA = makeCoordinator(backendA)
        let checkA1 = await coordinatorA.checkClamshellHelperHealth()
        XCTAssertEqual(checkA1.runtimeHealth, .recovering(message: disarmError))
        XCTAssertFalse(checkA1.isReady)
        XCTAssertEqual(checkA1.diagnosticMessage, disarmError)
        backendA.configure(
            runtime: ClamshellHelperRuntimeStatus(isSleepDisabled: true, recoveryPending: false),
            disarmResult: (true, nil)
        )
        let checkA2 = await coordinatorA.checkClamshellHelperHealth()
        XCTAssertEqual(checkA2.runtimeHealth, .healthy)
        XCTAssertTrue(checkA2.isReady)
        let stateA2 = await coordinatorA.state
        XCTAssertNil(stateA2.clamshellError)

        let backendB = FlexibleActionBackend(runtime: ClamshellHelperRuntimeStatus(isSleepDisabled: true, recoveryPending: false))
        backendB.configure(
            runtime: ClamshellHelperRuntimeStatus(isSleepDisabled: true, recoveryPending: false),
            postDisarmRuntime: ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: false)
        )
        let coordinatorB = makeCoordinator(backendB)
        let checkB1 = await coordinatorB.checkClamshellHelperHealth()
        XCTAssertEqual(checkB1.runtimeHealth, .recovering(message: disarmError))
        XCTAssertFalse(checkB1.isReady)
        let checkB2 = await coordinatorB.checkClamshellHelperHealth()
        XCTAssertEqual(checkB2.runtimeHealth, .healthy)
        XCTAssertTrue(checkB2.isReady)
        let stateB2 = await coordinatorB.state
        XCTAssertNil(stateB2.clamshellError)

        let backendC = FlexibleActionBackend(runtime: ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: false))
        let coordinatorC = makeCoordinator(backendC)
        await coordinatorC.setClamshellEnabled(true)
        let failedArmCheck = await coordinatorC.latestClamshellHelperCheck
        XCTAssertEqual(failedArmCheck?.isReady, false)
        let failedArmState = await coordinatorC.state
        XCTAssertNotNil(failedArmState.clamshellError)

        let recoveredCheck = await coordinatorC.checkClamshellHelperHealth()
        XCTAssertEqual(recoveredCheck.runtimeHealth, .healthy)
        XCTAssertTrue(recoveredCheck.isReady)
        XCTAssertNil(recoveredCheck.diagnosticMessage)
    }

    func testRepairApprovedHelperUnregistersWaitsAndReregistersWhenReady() async {
        final class State: @unchecked Sendable {
            private let lock = NSLock()
            var status: ClamshellHelperStatus = .ready
            var events: [String] = []

            func currentStatus() -> ClamshellHelperStatus {
                lock.withLock { status }
            }

            func record(_ event: String, nextStatus: ClamshellHelperStatus? = nil) {
                lock.withLock {
                    events.append(event)
                    if let nextStatus { status = nextStatus }
                }
            }

            var recordedEvents: [String] { lock.withLock { events } }
        }

        let state = State()
        let outcome = await ClamshellHelperRegistration.repairApprovedHelper(
            status: { state.currentStatus() },
            unregister: { state.record("unregister", nextStatus: .notInstalled) },
            waitAfterUnregister: { state.record("wait") },
            register: { state.record("register", nextStatus: .ready) }
        )

        XCTAssertEqual(outcome, ClamshellHelperInstallOutcome(status: .ready))
        XCTAssertEqual(state.recordedEvents, ["unregister", "wait", "register"])
    }

    func testRepairApprovedHelperHandlesNeedsApprovalAfterReregister() async {
        final class State: @unchecked Sendable {
            private let lock = NSLock()
            var status: ClamshellHelperStatus = .ready

            func currentStatus() -> ClamshellHelperStatus { lock.withLock { status } }
            func setStatus(_ next: ClamshellHelperStatus) { lock.withLock { status = next } }
        }

        for code in [1, 11] {
            let state = State()
            let outcome = await ClamshellHelperRegistration.repairApprovedHelper(
                status: { state.currentStatus() },
                unregister: { state.setStatus(.notInstalled) },
                register: {
                    state.setStatus(.needsApproval)
                    throw NSError(domain: "SMAppServiceErrorDomain", code: code, userInfo: nil)
                }
            )

            XCTAssertEqual(outcome.status, .needsApproval, "code=\(code)")
            XCTAssertTrue(outcome.requiresSystemApprovalGuide, "code=\(code)")
            XCTAssertNil(outcome.diagnosticMessage, "code=\(code)")
        }
    }

    func testRepairApprovedHelperNeverUnregistersNonReadyStatuses() async {
        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            var unregisterCalls = 0
            var registerCalls = 0

            func recordUnregister() { lock.withLock { unregisterCalls += 1 } }
            func recordRegister() { lock.withLock { registerCalls += 1 } }
            var counts: (Int, Int) { lock.withLock { (unregisterCalls, registerCalls) } }
        }

        let cases: [(ClamshellHelperStatus, ClamshellHelperInstallOutcome)] = [
            (.needsApproval, ClamshellHelperInstallOutcome(status: .needsApproval, requiresSystemApprovalGuide: true)),
            (.notInstalled, ClamshellHelperInstallOutcome(status: .notInstalled)),
            (.unavailable("缺失"), ClamshellHelperInstallOutcome(status: .unavailable("缺失"), diagnosticMessage: "缺失"))
        ]

        for (initialStatus, expected) in cases {
            let counter = Counter()
            let outcome = await ClamshellHelperRegistration.repairApprovedHelper(
                status: { initialStatus },
                unregister: { counter.recordUnregister() },
                register: { counter.recordRegister() }
            )
            XCTAssertEqual(outcome, expected)
            XCTAssertEqual(counter.counts.0, 0)
            XCTAssertEqual(counter.counts.1, 0)
        }
    }

    func testRepairApprovedHelperSurfacesUnregisterErrorWhenStuckReadyAndRecoversIfStatusDropped() async {
        final class State: @unchecked Sendable {
            private let lock = NSLock()
            var status: ClamshellHelperStatus = .ready
            var registerCalls = 0

            func currentStatus() -> ClamshellHelperStatus { lock.withLock { status } }
            func setStatus(_ next: ClamshellHelperStatus) { lock.withLock { status = next } }
            func recordRegister(nextStatus: ClamshellHelperStatus) {
                lock.withLock {
                    registerCalls += 1
                    status = nextStatus
                }
            }
            var totalRegisterCalls: Int { lock.withLock { registerCalls } }
        }

        let stuckState = State()
        let stuckOutcome = await ClamshellHelperRegistration.repairApprovedHelper(
            status: { stuckState.currentStatus() },
            unregister: { throw NSError(domain: NSPOSIXErrorDomain, code: 22, userInfo: nil) },
            register: { stuckState.recordRegister(nextStatus: .ready) }
        )
        XCTAssertEqual(stuckOutcome.status, .ready)
        XCTAssertEqual(stuckState.totalRegisterCalls, 0)
        let stuckMessage = tryUnwrapMessage(stuckOutcome.diagnosticMessage)
        assertLocalizedChinese(stuckMessage)
        XCTAssertTrue(stuckMessage.contains("22"))

        let droppedState = State()
        let droppedOutcome = await ClamshellHelperRegistration.repairApprovedHelper(
            status: { droppedState.currentStatus() },
            unregister: {
                droppedState.setStatus(.notInstalled)
                throw NSError(domain: NSPOSIXErrorDomain, code: 22, userInfo: nil)
            },
            register: { droppedState.recordRegister(nextStatus: .ready) }
        )
        XCTAssertEqual(droppedOutcome, ClamshellHelperInstallOutcome(status: .ready))
        XCTAssertEqual(droppedState.totalRegisterCalls, 1)
    }

    func testCoordinatorAutoRepairsUnresponsiveApprovedHelperOnceAndArmsCleanly() async {
        final class RepairableBackend: ClamshellBackend, @unchecked Sendable {
            private let lock = NSLock()
            var status: ClamshellHelperStatus = .ready
            var runtime: ClamshellHelperRuntimeStatus? = nil
            var repairOutcome: ClamshellHelperInstallOutcome? = ClamshellHelperInstallOutcome(status: .ready)
            var healOnRepair = true
            var repairCalls = 0
            var armCalls = 0

            func configure(
                runtime: ClamshellHelperRuntimeStatus?,
                healOnRepair: Bool,
                repairOutcome: ClamshellHelperInstallOutcome? = ClamshellHelperInstallOutcome(status: .ready)
            ) {
                lock.withLock {
                    self.runtime = runtime
                    self.healOnRepair = healOnRepair
                    self.repairOutcome = repairOutcome
                }
            }

            func helperStatus() -> ClamshellHelperStatus { lock.withLock { status } }
            func helperRuntimeStatus() async -> ClamshellHelperRuntimeStatus? { lock.withLock { runtime } }

            func repairUnresponsiveHelper() async -> ClamshellHelperInstallOutcome? {
                lock.withLock {
                    repairCalls += 1
                    if let repairOutcome {
                        status = repairOutcome.status
                        if healOnRepair && repairOutcome.status == .ready {
                            runtime = ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: false)
                        }
                    }
                    return repairOutcome
                }
            }

            func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?) {
                lock.withLock {
                    if enabled {
                        armCalls += 1
                        guard runtime != nil else { return (false, "特权助手无响应（5 秒超时）。") }
                        runtime = ClamshellHelperRuntimeStatus(isSleepDisabled: true, recoveryPending: false)
                    } else {
                        runtime = ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: false)
                    }
                    return (true, nil)
                }
            }

            func disarmSafely() async -> Bool { true }
            var counts: (repair: Int, arm: Int) { lock.withLock { (repairCalls, armCalls) } }
        }

        func makeCoordinator(_ backend: RepairableBackend) -> DeckBarCoordinator {
            DeckBarCoordinator(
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
        }

        let healingBackend = RepairableBackend()
        let healingCoordinator = makeCoordinator(healingBackend)
        await healingCoordinator.setClamshellEnabled(true)
        let healedState = await healingCoordinator.state
        XCTAssertEqual(healingBackend.counts.repair, 1)
        XCTAssertEqual(healingBackend.counts.arm, 1)
        XCTAssertTrue(healedState.clamshellArmed)
        XCTAssertNil(healedState.clamshellError)

        let wedgedBackend = RepairableBackend()
        wedgedBackend.configure(runtime: nil, healOnRepair: false)
        let wedgedCoordinator = makeCoordinator(wedgedBackend)
        _ = await wedgedCoordinator.checkClamshellHelperHealth()
        _ = await wedgedCoordinator.checkClamshellHelperHealth()
        XCTAssertEqual(wedgedBackend.counts.repair, 1)
        _ = await wedgedCoordinator.checkClamshellHelperHealth(allowUnresponsiveRepair: true)
        XCTAssertEqual(wedgedBackend.counts.repair, 2)

        let recoveryBackend = RepairableBackend()
        recoveryBackend.configure(
            runtime: ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: true, recoveryErrorMessage: "恢复中"),
            healOnRepair: false
        )
        let recoveryCoordinator = makeCoordinator(recoveryBackend)
        _ = await recoveryCoordinator.checkClamshellHelperHealth()
        recoveryBackend.configure(runtime: nil, healOnRepair: false)
        _ = await recoveryCoordinator.checkClamshellHelperHealth(allowUnresponsiveRepair: true)
        XCTAssertEqual(recoveryBackend.counts.repair, 0)

        let armedBackend = RepairableBackend()
        armedBackend.configure(runtime: ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: false), healOnRepair: false)
        let armedCoordinator = makeCoordinator(armedBackend)
        await armedCoordinator.setClamshellEnabled(true)
        let armedState = await armedCoordinator.state
        XCTAssertTrue(armedState.clamshellArmed)
        armedBackend.configure(runtime: nil, healOnRepair: false)
        _ = await armedCoordinator.checkClamshellHelperHealth(allowUnresponsiveRepair: true)
        XCTAssertEqual(armedBackend.counts.repair, 0)
    }

    func testCoordinatorInstallOutcomeRepairsApprovedUnresponsiveHelper() async {
        final class InstallRepairBackend: ClamshellBackend, @unchecked Sendable {
            private let lock = NSLock()
            var status: ClamshellHelperStatus = .ready
            var runtime: ClamshellHelperRuntimeStatus? = nil
            var repairOutcome: ClamshellHelperInstallOutcome = ClamshellHelperInstallOutcome(status: .ready)
            var healOnRepair = true
            var repairCalls = 0

            func helperStatus() -> ClamshellHelperStatus { lock.withLock { status } }
            func helperRuntimeStatus() async -> ClamshellHelperRuntimeStatus? { lock.withLock { runtime } }
            func installHelper() -> ClamshellHelperStatus { installHelperOutcome().status }
            func installHelperOutcome() -> ClamshellHelperInstallOutcome {
                ClamshellHelperInstallOutcome(status: lock.withLock { status })
            }

            func repairUnresponsiveHelper() async -> ClamshellHelperInstallOutcome? {
                lock.withLock {
                    repairCalls += 1
                    status = repairOutcome.status
                    if healOnRepair && repairOutcome.status == .ready {
                        runtime = ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: false)
                    }
                    return repairOutcome
                }
            }

            func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?) { (false, nil) }
            func disarmSafely() async -> Bool { true }
            var totalRepairCalls: Int { lock.withLock { repairCalls } }
        }

        func makeCoordinator(_ backend: InstallRepairBackend) -> DeckBarCoordinator {
            DeckBarCoordinator(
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
        }

        let healedBackend = InstallRepairBackend()
        healedBackend.healOnRepair = false
        let healedCoordinator = makeCoordinator(healedBackend)
        await healedCoordinator.setClamshellEnabled(true)
        let failedState = await healedCoordinator.state
        XCTAssertNotNil(failedState.clamshellError)
        XCTAssertEqual(healedBackend.totalRepairCalls, 1)
        healedBackend.healOnRepair = true
        let healedOutcome = await healedCoordinator.installClamshellHelperOutcome()
        XCTAssertEqual(healedOutcome, ClamshellHelperInstallOutcome(status: .ready))
        XCTAssertEqual(healedBackend.totalRepairCalls, 2)
        let healedCheck = await healedCoordinator.latestClamshellHelperCheck
        XCTAssertEqual(healedCheck?.isReady, true)
        let healedState = await healedCoordinator.state
        XCTAssertNil(healedState.clamshellError)

        let approvalBackend = InstallRepairBackend()
        approvalBackend.repairOutcome = ClamshellHelperInstallOutcome(status: .needsApproval, requiresSystemApprovalGuide: true)
        approvalBackend.healOnRepair = false
        let approvalCoordinator = makeCoordinator(approvalBackend)
        let approvalOutcome = await approvalCoordinator.installClamshellHelperOutcome()
        XCTAssertEqual(approvalOutcome, ClamshellHelperInstallOutcome(status: .needsApproval, requiresSystemApprovalGuide: true))
        XCTAssertEqual(approvalBackend.totalRepairCalls, 1)
        let approvalState = await approvalCoordinator.state
        XCTAssertEqual(approvalState.clamshellHelperStatus, .needsApproval)

        let healthyBackend = InstallRepairBackend()
        healthyBackend.runtime = ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: false)
        let healthyCoordinator = makeCoordinator(healthyBackend)
        let healthyOutcome = await healthyCoordinator.installClamshellHelperOutcome()
        XCTAssertEqual(healthyOutcome, ClamshellHelperInstallOutcome(status: .ready))
        XCTAssertEqual(healthyBackend.totalRepairCalls, 0)
    }

    func testCoordinatorManualInstallRepairDoesNotUnregisterFreshlyArmedHelper() async {
        final class Latch: @unchecked Sendable {
            private let lock = NSLock()
            private var fired = false
            private var waiters: [CheckedContinuation<Void, Never>] = []

            func signal() {
                let pending: [CheckedContinuation<Void, Never>]
                lock.lock()
                if fired {
                    pending = []
                } else {
                    fired = true
                    pending = waiters
                    waiters.removeAll()
                }
                lock.unlock()
                for waiter in pending { waiter.resume() }
            }

            func wait() async {
                await withCheckedContinuation { continuation in
                    lock.lock()
                    if fired {
                        lock.unlock()
                        continuation.resume()
                    } else {
                        waiters.append(continuation)
                        lock.unlock()
                    }
                }
            }
        }

        final class ControllableBackend: ClamshellBackend, @unchecked Sendable {
            private let lock = NSLock()
            var armed = false
            var repairCalls = 0
            var runtimeCalls = 0
            var returnNilRuntime = false

            var gateFirstRuntime = false
            let firstRuntimeEntered = Latch()
            let releaseFirstRuntime = Latch()

            var gateEnable = false
            let enableEntered = Latch()
            let releaseEnable = Latch()

            var gateInstall = false
            let installEntered = Latch()
            let releaseInstall = Latch()
            let installCompleted = Latch()

            func helperStatus() -> ClamshellHelperStatus { .ready }

            func installHelperOutcome() -> ClamshellHelperInstallOutcome {
                let shouldGate = lock.withLock { gateInstall }
                if shouldGate {
                    installEntered.signal()
                    let sem = DispatchSemaphore(value: 0)
                    Task {
                        await releaseInstall.wait()
                        sem.signal()
                    }
                    _ = sem.wait(timeout: .now() + 5)
                }
                installCompleted.signal()
                return ClamshellHelperInstallOutcome(status: .ready)
            }

            func helperRuntimeStatus() async -> ClamshellHelperRuntimeStatus? {
                let (shouldGate, shouldReturnNil, isArmed) = lock.withLock {
                    runtimeCalls += 1
                    let gate = gateFirstRuntime && runtimeCalls == 1
                    return (gate, returnNilRuntime, armed)
                }
                if shouldGate {
                    firstRuntimeEntered.signal()
                    await releaseFirstRuntime.wait()
                    return nil
                }
                if shouldReturnNil { return nil }
                return ClamshellHelperRuntimeStatus(isSleepDisabled: isArmed, recoveryPending: false)
            }

            func repairUnresponsiveHelper() async -> ClamshellHelperInstallOutcome? {
                lock.withLock { repairCalls += 1 }
                return ClamshellHelperInstallOutcome(status: .ready)
            }

            func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?) {
                let shouldGate = lock.withLock { enabled && gateEnable }
                if shouldGate {
                    enableEntered.signal()
                    await releaseEnable.wait()
                }
                lock.withLock { armed = enabled }
                return (true, nil)
            }

            func heartbeatClamshellLease(leaseSeconds: Int) async -> Bool {
                lock.withLock { armed }
            }

            func disarmSafely() async -> Bool { true }

            func setReturnNilRuntime(_ value: Bool) {
                lock.withLock { returnNilRuntime = value }
            }

            var snapshot: (armed: Bool, repairCalls: Int) {
                lock.withLock { (armed, repairCalls) }
            }
        }

        func makeCoordinator(_ backend: ControllableBackend) -> DeckBarCoordinator {
            let freshSnapshot = SystemSnapshot(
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
            )
            var initialState = DeckBarState()
            initialState.telemetry = freshSnapshot
            return DeckBarCoordinator(
                displayBackend: MockDisplayBackend(displays: []),
                telemetryBackend: MockTelemetryBackend(snapshot: freshSnapshot),
                powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
                clamshellBackend: backend,
                initialState: initialState
            )
        }

        let backendA = ControllableBackend()
        backendA.gateFirstRuntime = true
        let coordinatorA = makeCoordinator(backendA)
        let installA = Task { await coordinatorA.installClamshellHelperOutcome() }
        await backendA.firstRuntimeEntered.wait()

        let enableA = Task { await coordinatorA.setClamshellEnabled(true) }
        for _ in 0..<100 {
            if await coordinatorA.state.clamshellRequested { break }
            try? await Task.sleep(for: .milliseconds(5))
        }
        let requestedA = await coordinatorA.state.clamshellRequested
        XCTAssertTrue(requestedA)
        backendA.releaseFirstRuntime.signal()
        _ = await installA.value
        await enableA.value
        let stateA = await coordinatorA.state
        XCTAssertEqual(backendA.snapshot.repairCalls, 0)
        XCTAssertTrue(backendA.snapshot.armed)
        XCTAssertTrue(stateA.clamshellArmed)
        XCTAssertTrue(stateA.clamshellRequested)

        let backendB = ControllableBackend()
        backendB.gateEnable = true
        let coordinatorB = makeCoordinator(backendB)
        let enableB = Task { await coordinatorB.setClamshellEnabled(true) }
        await backendB.enableEntered.wait()

        let installB = Task { await coordinatorB.installClamshellHelperOutcome() }
        await backendB.installCompleted.wait()
        backendB.setReturnNilRuntime(true)
        backendB.releaseEnable.signal()
        await enableB.value
        _ = await installB.value
        let stateB = await coordinatorB.state
        XCTAssertEqual(backendB.snapshot.repairCalls, 0)
        XCTAssertTrue(backendB.snapshot.armed)
        XCTAssertTrue(stateB.clamshellArmed)
        XCTAssertTrue(stateB.clamshellRequested)

        let backendC = ControllableBackend()
        backendC.gateInstall = true
        let coordinatorC = makeCoordinator(backendC)
        let installC = Task { await coordinatorC.installClamshellHelperOutcome() }
        await backendC.installEntered.wait()

        await coordinatorC.setClamshellEnabled(true)
        let armedMidC = await coordinatorC.state.clamshellArmed
        XCTAssertTrue(armedMidC)
        backendC.setReturnNilRuntime(true)
        backendC.releaseInstall.signal()
        _ = await installC.value
        let stateC = await coordinatorC.state
        XCTAssertEqual(backendC.snapshot.repairCalls, 0)
        XCTAssertTrue(backendC.snapshot.armed)
        XCTAssertTrue(stateC.clamshellArmed)
        XCTAssertTrue(stateC.clamshellRequested)
    }

    func testCoordinatorSurfacesRepairDiagnosticOnManualRetryWhilePreservingRecoveryPriority() async {
        final class DiagnosticRepairBackend: ClamshellBackend, @unchecked Sendable {
            private let lock = NSLock()
            var runtime: ClamshellHelperRuntimeStatus? = nil
            var repairCalls = 0
            let repairOutcome: ClamshellHelperInstallOutcome

            init(repairOutcome: ClamshellHelperInstallOutcome) {
                self.repairOutcome = repairOutcome
            }

            func setRuntime(_ value: ClamshellHelperRuntimeStatus?) {
                lock.withLock { runtime = value }
            }

            func helperStatus() -> ClamshellHelperStatus { .ready }
            func helperRuntimeStatus() async -> ClamshellHelperRuntimeStatus? { lock.withLock { runtime } }
            func installHelperOutcome() -> ClamshellHelperInstallOutcome { ClamshellHelperInstallOutcome(status: .ready) }

            func repairUnresponsiveHelper() async -> ClamshellHelperInstallOutcome? {
                lock.withLock {
                    repairCalls += 1
                    return repairOutcome
                }
            }

            func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?) { (false, nil) }
            func disarmSafely() async -> Bool { true }
            var totalRepairCalls: Int { lock.withLock { repairCalls } }
        }

        func makeCoordinator(_ backend: DiagnosticRepairBackend) -> DeckBarCoordinator {
            DeckBarCoordinator(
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
        }

        let posixDiagnostic = "安装特权助手失败（POSIX 错误 22：无效参数）。"
        let backend = DiagnosticRepairBackend(
            repairOutcome: ClamshellHelperInstallOutcome(status: .ready, diagnosticMessage: posixDiagnostic)
        )
        let coordinator = makeCoordinator(backend)

        let manualCheck = await coordinator.checkClamshellHelperHealth(allowUnresponsiveRepair: true)
        XCTAssertEqual(manualCheck.registrationStatus, .ready)
        XCTAssertEqual(manualCheck.runtimeHealth, .unresponsive)
        XCTAssertEqual(manualCheck.diagnosticMessage, posixDiagnostic)
        XCTAssertEqual(
            ClamshellGuideDiagnostics.approvedRuntimeDetailMessage(
                runtimeHealth: manualCheck.runtimeHealth,
                diagnosticMessage: manualCheck.diagnosticMessage
            ),
            posixDiagnostic
        )

        let installOutcome = await coordinator.installClamshellHelperOutcome()
        XCTAssertEqual(installOutcome?.diagnosticMessage, posixDiagnostic)
        let latestCheck = await coordinator.latestClamshellHelperCheck
        XCTAssertEqual(latestCheck?.diagnosticMessage, posixDiagnostic)

        let recoveryBackend = DiagnosticRepairBackend(
            repairOutcome: ClamshellHelperInstallOutcome(status: .ready, diagnosticMessage: posixDiagnostic)
        )
        recoveryBackend.setRuntime(
            ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: true, recoveryErrorMessage: "恢复中")
        )
        let recoveryCoordinator = makeCoordinator(recoveryBackend)
        let initialRecoveryCheck = await recoveryCoordinator.checkClamshellHelperHealth()
        let expectedRecoveryMessage = initialRecoveryCheck.diagnosticMessage
        XCTAssertNotNil(expectedRecoveryMessage)
        XCTAssertNotEqual(expectedRecoveryMessage, posixDiagnostic)

        recoveryBackend.setRuntime(nil)
        let retryRecoveryCheck = await recoveryCoordinator.checkClamshellHelperHealth(allowUnresponsiveRepair: true)
        XCTAssertEqual(recoveryBackend.totalRepairCalls, 0)
        XCTAssertEqual(retryRecoveryCheck.diagnosticMessage, expectedRecoveryMessage)
    }

    private func tryUnwrapMessage(_ value: String?, file: StaticString = #filePath, line: UInt = #line) -> String {
        guard let value else {
            XCTFail("Expected diagnostic message", file: file, line: line)
            return ""
        }
        return value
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
        XCTAssertFalse(rightFrame.intersects(centeredSettings))

        let rightEdgeSettings = ClamshellGuideRect(x: 700, y: 180, width: 720, height: 600)
        let leftFrame = ClamshellGuideWindowLayout.frame(
            panelSize: panel,
            visibleFrame: visible,
            settingsWindowFrame: rightEdgeSettings
        )
        XCTAssertEqual(leftFrame.maxX, rightEdgeSettings.minX - 14, accuracy: 0.1)
        XCTAssertEqual(leftFrame.maxY, rightEdgeSettings.maxY, accuracy: 0.1)
        XCTAssertFalse(leftFrame.intersects(rightEdgeSettings))

        let tallPanel = ClamshellGuideSize(width: 328, height: 440)
        let wide1440Settings = ClamshellGuideRect(x: 40, y: 120, width: 1360, height: 700)
        let wide1440Frame = ClamshellGuideWindowLayout.frame(
            panelSize: tallPanel,
            visibleFrame: visible,
            settingsWindowFrame: wide1440Settings
        )
        XCTAssertEqual(wide1440Frame.minX, 16, accuracy: 0.1)
        XCTAssertEqual(wide1440Frame.width, 264, accuracy: 0.1)
        XCTAssertFalse(wide1440Frame.intersects(ClamshellGuideWindowLayout.settingsActionZone(for: wide1440Settings)))
        XCTAssertGreaterThanOrEqual(wide1440Frame.minX, visible.minX + 16)
        XCTAssertLessThanOrEqual(wide1440Frame.maxX, visible.maxX - 16)
        XCTAssertGreaterThanOrEqual(wide1440Frame.minY, visible.minY + 16)
        XCTAssertLessThanOrEqual(wide1440Frame.maxY, visible.maxY - 16)

        let visible1280 = ClamshellGuideRect(x: 0, y: 0, width: 1280, height: 900)
        let wide1280Settings = ClamshellGuideRect(x: 240, y: 120, width: 800, height: 700)
        let wide1280Frame = ClamshellGuideWindowLayout.frame(
            panelSize: tallPanel,
            visibleFrame: visible1280,
            settingsWindowFrame: wide1280Settings
        )
        XCTAssertEqual(wide1280Frame.minX, 16, accuracy: 0.1)
        XCTAssertEqual(wide1280Frame.width, 328, accuracy: 0.1)
        XCTAssertFalse(wide1280Frame.intersects(ClamshellGuideWindowLayout.settingsActionZone(for: wide1280Settings)))
        XCTAssertGreaterThanOrEqual(wide1280Frame.minY, visible1280.minY + 16)
        XCTAssertLessThanOrEqual(wide1280Frame.maxY, visible1280.maxY - 16)

        let compactRightVisible = ClamshellGuideRect(x: 0, y: 0, width: 1280, height: 800)
        let compactRightSettings = ClamshellGuideRect(x: 16, y: 80, width: 960, height: 680)
        let compactRightFrame = ClamshellGuideWindowLayout.frame(
            panelSize: tallPanel,
            visibleFrame: compactRightVisible,
            settingsWindowFrame: compactRightSettings
        )
        XCTAssertEqual(compactRightFrame.minX, 990, accuracy: 0.1)
        XCTAssertEqual(compactRightFrame.width, 274, accuracy: 0.1)
        XCTAssertFalse(compactRightFrame.intersects(compactRightSettings))

        let fullScreenSettings = ClamshellGuideRect(x: 0, y: 0, width: 1440, height: 900)
        let fullScreenFrame = ClamshellGuideWindowLayout.frame(
            panelSize: tallPanel,
            visibleFrame: visible,
            settingsWindowFrame: fullScreenSettings
        )
        XCTAssertEqual(fullScreenFrame.minX, 16, accuracy: 0.1)
        XCTAssertEqual(fullScreenFrame.width, 224, accuracy: 0.1)
        XCTAssertEqual(fullScreenFrame.maxX, 240, accuracy: 0.1)
        XCTAssertFalse(fullScreenFrame.intersects(ClamshellGuideWindowLayout.settingsActionZone(for: fullScreenSettings)))

        let fallbackWithoutSettings = ClamshellGuideWindowLayout.frame(
            panelSize: panel,
            visibleFrame: visible,
            settingsWindowFrame: nil
        )
        XCTAssertEqual(fallbackWithoutSettings.maxX, visible.maxX - 16, accuracy: 0.1)
        XCTAssertEqual(fallbackWithoutSettings.maxY, visible.maxY - 40, accuracy: 0.1)
    }

    func testWindowLayoutNeverIntersectsSettingsActionZoneAcrossInsetsAndResolutions() {
        let panel = ClamshellGuideSize(width: 328, height: 440)
        let insets: [Double] = [0, 8, 16, 24, 40, 100, 200]
        let displays: [ClamshellGuideRect] = [
            ClamshellGuideRect(x: 0, y: 0, width: 1440, height: 900),
            ClamshellGuideRect(x: 0, y: 0, width: 1280, height: 800),
            ClamshellGuideRect(x: 0, y: 0, width: 1024, height: 768),
            ClamshellGuideRect(x: 0, y: 0, width: 800, height: 600),
            ClamshellGuideRect(x: 0, y: 0, width: 640, height: 480),
            ClamshellGuideRect(x: 1440, y: 0, width: 1440, height: 900)
        ]

        for visible in displays {
            for inset in insets {
                let width = max(300, visible.width - inset * 2)
                let settings = ClamshellGuideRect(
                    x: visible.minX + inset,
                    y: visible.minY,
                    width: width,
                    height: visible.height
                )
                let actionZone = ClamshellGuideWindowLayout.settingsActionZone(for: settings)
                let placement = ClamshellGuideWindowLayout.placement(
                    panelSize: panel,
                    visibleFrame: visible,
                    settingsWindowFrame: settings
                )
                let frame = placement.frame
                XCTAssertFalse(
                    frame.intersects(actionZone),
                    "Overlap for visible=\(visible) inset=\(inset) frame=\(frame) actionZone=\(actionZone)"
                )
                if placement.mode == .full {
                    XCTAssertGreaterThanOrEqual(frame.width, ClamshellGuideWindowLayout.minimumNarrowPanelWidth)
                } else {
                    XCTAssertEqual(frame.width, ClamshellGuideWindowLayout.compactRailWidth, accuracy: 0.1)
                }
                XCTAssertGreaterThanOrEqual(frame.minX, visible.minX)
                XCTAssertLessThanOrEqual(frame.maxX, visible.maxX)
                XCTAssertGreaterThanOrEqual(frame.minY, visible.minY)
                XCTAssertLessThanOrEqual(frame.maxY, visible.maxY)
            }
        }

        let primary = ClamshellGuideRect(x: 0, y: 0, width: 1440, height: 900)
        let fullEdgeCases: [ClamshellGuideRect] = [
            ClamshellGuideRect(x: 0, y: 0, width: 1200, height: 900),
            ClamshellGuideRect(x: 240, y: 0, width: 1200, height: 900)
        ]
        for settings in fullEdgeCases {
            let actionZone = ClamshellGuideWindowLayout.settingsActionZone(for: settings)
            let placement = ClamshellGuideWindowLayout.placement(
                panelSize: panel,
                visibleFrame: primary,
                settingsWindowFrame: settings
            )
            XCTAssertEqual(placement.mode, .full)
            XCTAssertFalse(placement.frame.intersects(actionZone), "Overlap for edge settings=\(settings) frame=\(placement.frame)")
            XCTAssertGreaterThanOrEqual(placement.frame.width, ClamshellGuideWindowLayout.minimumNarrowPanelWidth)
            XCTAssertGreaterThanOrEqual(placement.frame.minX, primary.minX)
            XCTAssertLessThanOrEqual(placement.frame.maxX, primary.maxX)
            XCTAssertGreaterThanOrEqual(placement.frame.minY, primary.minY)
            XCTAssertLessThanOrEqual(placement.frame.maxY, primary.maxY)
        }

        let offScreenCases: [(ClamshellGuideRect, Bool)] = [
            (ClamshellGuideRect(x: -100, y: 0, width: 1440, height: 900), true),
            (ClamshellGuideRect(x: -120, y: 0, width: 1440, height: 900), true),
            (ClamshellGuideRect(x: -160, y: 0, width: 1500, height: 900), true),
            (ClamshellGuideRect(x: -190, y: 0, width: 1600, height: 900), true),
            (ClamshellGuideRect(x: -210, y: 0, width: 1650, height: 900), false),
            (ClamshellGuideRect(x: -239, y: 0, width: 1679, height: 900), false),
            (ClamshellGuideRect(x: -240, y: 0, width: 1680, height: 900), false)
        ]
        for (settings, expectsNoOverlap) in offScreenCases {
            let actionZone = ClamshellGuideWindowLayout.settingsActionZone(for: settings)
            let rail = ClamshellGuideWindowLayout.placement(
                panelSize: panel,
                visibleFrame: primary,
                settingsWindowFrame: settings
            )
            XCTAssertEqual(rail.mode, .compactRail, "Expected compactRail for settings=\(settings)")
            XCTAssertEqual(rail.frame.width, ClamshellGuideWindowLayout.compactRailWidth, accuracy: 0.1)
            XCTAssertGreaterThanOrEqual(rail.frame.minX, primary.minX)
            XCTAssertLessThanOrEqual(rail.frame.maxX, primary.maxX)
            XCTAssertGreaterThanOrEqual(rail.frame.minY, primary.minY)
            XCTAssertLessThanOrEqual(rail.frame.maxY, primary.maxY)
            if expectsNoOverlap {
                XCTAssertFalse(rail.frame.intersects(actionZone), "Expected zero overlap for settings=\(settings) frame=\(rail.frame)")
            } else {
                XCTAssertEqual(rail.frame.minX, primary.minX, accuracy: 0.1)
            }

            let expanded = ClamshellGuideWindowLayout.placement(
                panelSize: panel,
                visibleFrame: primary,
                settingsWindowFrame: settings,
                preferExpandedWhenCompact: true
            )
            XCTAssertEqual(expanded.mode, .full)
            XCTAssertEqual(expanded.frame.width, panel.width, accuracy: 0.1)
            XCTAssertGreaterThanOrEqual(expanded.frame.minX, primary.minX)
            XCTAssertLessThanOrEqual(expanded.frame.maxX, primary.maxX)
        }

        let fullScreen1440 = ClamshellGuideWindowLayout.frame(
            panelSize: panel,
            visibleFrame: primary,
            settingsWindowFrame: ClamshellGuideRect(x: 0, y: 0, width: 1440, height: 900)
        )
        XCTAssertEqual(fullScreen1440.width, 224, accuracy: 0.1)
        XCTAssertEqual(fullScreen1440.maxX, 240, accuracy: 0.1)

        let inset16 = ClamshellGuideWindowLayout.frame(
            panelSize: panel,
            visibleFrame: primary,
            settingsWindowFrame: ClamshellGuideRect(x: 16, y: 0, width: 1408, height: 900)
        )
        XCTAssertEqual(inset16.width, 240, accuracy: 0.1)
        XCTAssertEqual(inset16.maxX, 256, accuracy: 0.1)

        XCTAssertEqual(ClamshellGuideWindowLayout.actionBarLayout(forWidth: 328), .inline)
        XCTAssertEqual(ClamshellGuideWindowLayout.actionBarLayout(forWidth: 300), .inline)
        XCTAssertEqual(ClamshellGuideWindowLayout.actionBarLayout(forWidth: 240), .twoRow)
        XCTAssertEqual(ClamshellGuideWindowLayout.actionBarLayout(forWidth: 224), .twoRow)
        XCTAssertEqual(ClamshellGuideWindowLayout.actionBarLayout(forWidth: 200), .twoRow)
        XCTAssertEqual(ClamshellGuideWindowLayout.actionBarLayout(forWidth: 199), .stacked)
        XCTAssertEqual(ClamshellGuideWindowLayout.actionBarLayout(forWidth: 180), .stacked)
        XCTAssertTrue(ClamshellGuideWindowLayout.shouldScrollBody(naturalHeight: 480, frameHeight: 440))
        XCTAssertFalse(ClamshellGuideWindowLayout.shouldScrollBody(naturalHeight: 440, frameHeight: 440))
    }

    func testPlacementTrackerHandlesDelayedSettingsMovementReopenAndUserDrag() {
        var tracker = ClamshellGuidePlacementTracker()
        let visible = ClamshellGuideRect(x: 0, y: 0, width: 1440, height: 900)
        let settingsA = ClamshellGuideRect(x: 660, y: 60, width: 760, height: 680)
        let settingsB = ClamshellGuideRect(x: 40, y: 80, width: 760, height: 680)
        let settingsResized = ClamshellGuideRect(x: 40, y: 80, width: 920, height: 680)

        XCTAssertTrue(tracker.shouldReposition(settingsWindowFrame: nil, visibleScreenFrame: visible))
        tracker.recordAppliedPlacement(settingsWindowFrame: nil, visibleScreenFrame: visible, naturalMode: .full)
        XCTAssertFalse(tracker.shouldReposition(settingsWindowFrame: nil, visibleScreenFrame: visible))
        XCTAssertTrue(tracker.shouldReposition(settingsWindowFrame: nil, visibleScreenFrame: visible, force: true))

        XCTAssertTrue(tracker.shouldReposition(settingsWindowFrame: settingsA, visibleScreenFrame: visible))
        tracker.recordAppliedPlacement(settingsWindowFrame: settingsA, visibleScreenFrame: visible, naturalMode: .compactRail)
        tracker.setRailExpanded(true)
        XCTAssertTrue(tracker.isRailExpanded)

        XCTAssertTrue(tracker.shouldReposition(settingsWindowFrame: settingsB, visibleScreenFrame: visible))
        tracker.recordAppliedPlacement(settingsWindowFrame: settingsB, visibleScreenFrame: visible, naturalMode: .full)
        XCTAssertFalse(tracker.isRailExpanded)
        XCTAssertTrue(tracker.shouldReposition(settingsWindowFrame: settingsResized, visibleScreenFrame: visible))

        tracker.recordUserDrag()
        XCTAssertFalse(tracker.shouldReposition(settingsWindowFrame: settingsA, visibleScreenFrame: visible))
        XCTAssertFalse(tracker.shouldReposition(settingsWindowFrame: settingsA, visibleScreenFrame: visible, force: true))

        tracker.resetForNewSession()
        XCTAssertFalse(tracker.userDidDrag)
        XCTAssertFalse(tracker.hasPositioned)
        XCTAssertNil(tracker.lastSettingsWindowFrame)
        XCTAssertTrue(tracker.shouldReposition(settingsWindowFrame: settingsA, visibleScreenFrame: visible))
    }

    func testApprovedRuntimePresentationDeduplicatesBannerAndPreservesSpecificDiagnostics() {
        XCTAssertFalse(ClamshellGuideDiagnostics.showsSeparateDiagnosticBanner(
            isReady: false,
            isApprovedAwaitingRuntime: true,
            diagnosticMessage: DeckBarErrorFormatter.clamshellApprovedUnresponsiveMessage
        ))
        XCTAssertFalse(ClamshellGuideDiagnostics.showsSeparateDiagnosticBanner(
            isReady: true,
            isApprovedAwaitingRuntime: false,
            diagnosticMessage: "错误"
        ))
        XCTAssertFalse(ClamshellGuideDiagnostics.showsSeparateDiagnosticBanner(
            isReady: false,
            isApprovedAwaitingRuntime: false,
            diagnosticMessage: "   "
        ))
        XCTAssertTrue(ClamshellGuideDiagnostics.showsSeparateDiagnosticBanner(
            isReady: false,
            isApprovedAwaitingRuntime: false,
            diagnosticMessage: "系统未允许注册合盖运行助手。"
        ))

        XCTAssertEqual(
            ClamshellGuideDiagnostics.approvedRuntimeDetailMessage(
                runtimeHealth: .unresponsive,
                diagnosticMessage: DeckBarErrorFormatter.clamshellApprovedUnresponsiveMessage
            ),
            "助手暂时没有响应状态查询，请稍候等待系统拉起，或点击“立即重试检测”。"
        )
        XCTAssertEqual(
            ClamshellGuideDiagnostics.approvedRuntimeDetailMessage(
                runtimeHealth: .unresponsive,
                diagnosticMessage: "特权助手无响应（5 秒超时）。"
            ),
            "特权助手无响应（5 秒超时）。"
        )
        XCTAssertEqual(
            ClamshellGuideDiagnostics.approvedRuntimeDetailMessage(
                runtimeHealth: .recovering(message: "恢复仍在重试"),
                diagnosticMessage: nil
            ),
            "恢复仍在重试"
        )
        XCTAssertEqual(
            ClamshellGuideDiagnostics.approvedRuntimeDetailMessage(
                runtimeHealth: .recovering(message: "回退消息"),
                diagnosticMessage: "优先诊断消息"
            ),
            "优先诊断消息"
        )
        XCTAssertEqual(
            ClamshellGuideDiagnostics.approvedRuntimeDetailMessage(
                runtimeHealth: .recovering(message: "   "),
                diagnosticMessage: "  "
            ),
            "助手正在重试恢复上次合盖休眠设置，恢复完成前无法启用合盖运行。完成后本指引将自动收起。"
        )
    }
}
