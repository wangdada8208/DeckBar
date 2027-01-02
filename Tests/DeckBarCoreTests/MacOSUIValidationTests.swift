#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import DeckBarCore
@testable import DeckBarMacOS

private struct UITestQuotaNotifier: QuotaAlertSending {
    func send(_ alert: QuotaAlert) async -> Bool { false }
}

private let uiTestTelemetry = SystemSnapshot(
    timestamp: Date(),
    cpuTotal: 1,
    cpuPerformanceCores: nil,
    cpuEfficiencyCores: nil,
    memoryUsedBytes: 1,
    memoryTotalBytes: 1,
    memoryPressure: .normal,
    diskFreeBytes: 0,
    diskReadBytesPerSec: 0,
    diskWriteBytesPerSec: 0,
    cpuTempCelsius: 99,
    fanRpm: [],
    systemPowerWatts: nil,
    netDownBytesPerSec: 999_000_000,
    netUpBytesPerSec: 0
)

@MainActor
private func makeUIModel(isGateEnforced: Bool = false) -> DeckBarAppModel {
    let quotaHub = AgentQuotaHub(providers: [])
    let tempStore = LicenseKeyFileStore(
        fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("DeckBarUITest-\(UUID().uuidString)/license.key")
    )
    let licenseController = MacLicenseController(store: tempStore, isGateEnforced: isGateEnforced)
    return DeckBarAppModel(
        coordinator: DeckBarCoordinator(
            displayBackend: MockDisplayBackend(displays: []),
            telemetryBackend: MockTelemetryBackend(snapshot: uiTestTelemetry),
            powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
            agentQuotaHub: quotaHub
        ),
        agentQuotaHub: quotaHub,
        quotaNotifier: UITestQuotaNotifier(),
        licenseController: licenseController
    )
}

final class SFSymbolValidationTests: XCTestCase {
    func testAirPodsSymbolIsIncludedInValidation() {
        XCTAssertTrue(DeckBarSymbols.all.contains(DeckBarSymbols.airpodsPro))
    }

    func testEveryDeckBarSymbolExistsOnMacOS() {
        XCTAssertFalse(DeckBarSymbols.all.isEmpty)
        for symbol in DeckBarSymbols.all {
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            XCTAssertNotNil(image, "SF Symbol missing or unavailable: \(symbol)")
        }
    }

    func testSymbolCatalogHasNoDuplicateNames() {
        XCTAssertEqual(Set(DeckBarSymbols.all).count, DeckBarSymbols.all.count)
    }

    func testSystemMetricCategorySymbolsAreIncludedInValidation() {
        for category in SystemMetricCategory.allCases {
            XCTAssertTrue(DeckBarSymbols.all.contains(category.symbolName), "Missing category symbol \(category.symbolName)")
            XCTAssertNotNil(NSImage(systemSymbolName: category.symbolName, accessibilityDescription: nil))
        }
    }

    @MainActor
    func testDiskImageSymbolRendersVisiblePixels() throws {
        let symbol = try XCTUnwrap(NSImage(systemSymbolName: DeckBarSymbols.diskImage, accessibilityDescription: nil))
        let rendered = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
            symbol.draw(in: rect)
            return true
        }
        let data = try XCTUnwrap(rendered.tiffRepresentation)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: data))
        let hasVisiblePixel = (0..<bitmap.pixelsHigh).contains { y in
            (0..<bitmap.pixelsWide).contains { x in
                (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0
            }
        }
        XCTAssertTrue(hasVisiblePixel)
    }
}

final class AppModelLifecycleTests: XCTestCase {
    @MainActor
    func testPublishStateAppliesNewRevisionAndTracksIt() async throws {
        // B8: `stateRevision` only advances on `state.didSet`; a fresh
        // coordinator with empty initial state sits at revision 0 and
        // the async `start()` display load races publishState, making
        // the >0 assertion flaky-by-construction. Seed deterministically
        // BEFORE start (seedDisplays assigns state -> didSet -> rev 1).
        // `model.coordinator` is private, so build the coordinator here.
        let quotaHub = AgentQuotaHub(providers: [])
        let coordinator = DeckBarCoordinator(
            displayBackend: MockDisplayBackend(displays: []),
            telemetryBackend: MockTelemetryBackend(snapshot: uiTestTelemetry),
            powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
            agentQuotaHub: quotaHub
        )
        await coordinator.seedDisplays([
            DisplayItem(id: DisplayID(7), name: "Built-in", isBuiltIn: true, isOnline: true,
                        controlMode: .appleNative, brightness: NormalizedLevel(0.3), volume: nil)
        ])
        let model = DeckBarAppModel(
            coordinator: coordinator,
            agentQuotaHub: quotaHub,
            quotaNotifier: UITestQuotaNotifier()
        )
        model.start()
        defer { model.stop() }
        await model.publishState()
        let applied = model.lastAppliedRevision
        XCTAssertGreaterThan(applied, 0)
        // Publishing again without an intervening mutation is a no-op for the
        // revision counter (still monotonic, never rolls back).
        await model.publishState()
        XCTAssertGreaterThanOrEqual(model.lastAppliedRevision, applied)
    }

    @MainActor
    func testStartStopIsIdempotentAndPublishIsGuardedAfterStop() async {
        let model = makeUIModel()
        model.start()
        model.start()
        model.stop()
        model.stop()
        let applied = model.lastAppliedRevision
        await model.publishState()
        XCTAssertEqual(model.lastAppliedRevision, applied)
    }

    @MainActor
    func testPrepareForTerminationCompletesCleanup() async {
        let model = makeUIModel()
        model.start()
        let cleaned = await model.prepareForTermination()
        XCTAssertTrue(cleaned)
        XCTAssertTrue(model.isTerminationPreparationComplete)
        // Re-entering preparation (e.g. from applicationShouldTerminate after
        // finishInstallation already ran) is an immediate idempotent no-op.
        let secondCleaned = await model.prepareForTermination()
        XCTAssertTrue(secondCleaned)
        // After termination prep the model is stopped: publishes are no-ops.
        let applied = model.lastAppliedRevision
        await model.publishState()
        XCTAssertEqual(model.lastAppliedRevision, applied)
    }

    @MainActor
    func testInstallClamshellHelperNeedsApprovalClearsErrorAndOpensLoginItems() async throws {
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

        final class GatedStubClamshellBackend: ClamshellBackend, @unchecked Sendable {
            private let lock = NSLock()
            private var currentStatus: ClamshellHelperStatus
            private let installResult: ClamshellHelperStatus
            private var statusCalls = 0
            private var failNextInstallWithEPERM = false
            let firstStatusEntered = AsyncLatch()
            let releaseFirstStatus = DispatchSemaphore(value: 0)
            let installDone = AsyncLatch()

            init(status: ClamshellHelperStatus, installResult: ClamshellHelperStatus) {
                self.currentStatus = status
                self.installResult = installResult
            }

            func setFailNextInstallWithEPERM(_ fail: Bool) {
                lock.withLock { failNextInstallWithEPERM = fail }
            }

            func helperStatus() -> ClamshellHelperStatus {
                lock.lock()
                statusCalls += 1
                let callIndex = statusCalls
                let captured = currentStatus
                lock.unlock()

                if callIndex == 1 {
                    firstStatusEntered.signal()
                    _ = releaseFirstStatus.wait(timeout: .now() + 5)
                }
                return captured
            }

            func installHelper() -> ClamshellHelperStatus {
                installHelperOutcome().status
            }

            func installHelperOutcome() -> ClamshellHelperInstallOutcome {
                let shouldFail = lock.withLock { () -> Bool in
                    if failNextInstallWithEPERM {
                        failNextInstallWithEPERM = false
                        return true
                    }
                    currentStatus = installResult
                    return false
                }
                let outcome: ClamshellHelperInstallOutcome
                if shouldFail {
                    outcome = ClamshellHelperRegistration.installOutcome(
                        status: { .notInstalled },
                        register: { throw NSError(domain: NSPOSIXErrorDomain, code: 1, userInfo: nil) }
                    )
                } else {
                    outcome = ClamshellHelperInstallOutcome(
                        status: installResult,
                        requiresSystemApprovalGuide: installResult == .needsApproval
                    )
                }
                installDone.signal()
                return outcome
            }

            func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?) { (false, nil) }
            func disarmSafely() async -> Bool { true }
        }

        @MainActor
        final class RecordingGuidePresenter: ClamshellAuthGuidePresenting {
            struct Presentation: Equatable {
                let status: ClamshellHelperStatus
                let runtimeHealth: ClamshellHelperRuntimeHealth
                let diagnosticMessage: String?
                let bundlePath: String
            }

            var presentations: [Presentation] = []
            var dismissCount = 0

            func present(
                initialStatus: ClamshellHelperStatus,
                initialRuntimeHealth: ClamshellHelperRuntimeHealth,
                diagnosticMessage: String?,
                bundlePath: String
            ) {
                presentations.append(Presentation(
                    status: initialStatus,
                    runtimeHealth: initialRuntimeHealth,
                    diagnosticMessage: diagnosticMessage,
                    bundlePath: bundlePath
                ))
            }

            func dismiss() {
                dismissCount += 1
            }
        }

        let quotaHub = AgentQuotaHub(providers: [])
        let clamshell = GatedStubClamshellBackend(status: .notInstalled, installResult: .needsApproval)
        let guidePresenter = RecordingGuidePresenter()
        var openedLoginItemsCount = 0
        var closePopoverCount = 0
        let model = DeckBarAppModel(
            coordinator: DeckBarCoordinator(
                displayBackend: MockDisplayBackend(displays: []),
                telemetryBackend: MockTelemetryBackend(snapshot: uiTestTelemetry),
                powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
                clamshellBackend: clamshell,
                agentQuotaHub: quotaHub
            ),
            agentQuotaHub: quotaHub,
            quotaNotifier: UITestQuotaNotifier(),
            openLoginItemsSettingsHandler: { openedLoginItemsCount += 1 },
            clamshellGuidePresenter: guidePresenter,
            appBundlePath: "/Applications/DeckBar.app"
        )
        model.onRequestClosePopover = { closePopoverCount += 1 }
        model.start()
        defer {
            clamshell.releaseFirstStatus.signal()
            model.stop()
        }
        await clamshell.firstStatusEntered.wait()
        model.errorMessage = "显示器通信失败"

        model.installClamshellHelper()
        await clamshell.installDone.wait()
        try await Task.sleep(for: .milliseconds(30))
        clamshell.releaseFirstStatus.signal()

        for _ in 0..<50 where openedLoginItemsCount == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }

        XCTAssertEqual(model.clamshellHelperStatus, .needsApproval)
        XCTAssertEqual(model.errorMessage, "显示器通信失败")
        XCTAssertEqual(openedLoginItemsCount, 1)
        XCTAssertEqual(closePopoverCount, 1)
        XCTAssertEqual(guidePresenter.presentations.count, 1)
        XCTAssertEqual(guidePresenter.presentations.first?.status, .needsApproval)
        XCTAssertNil(guidePresenter.presentations.first?.diagnosticMessage)
        XCTAssertEqual(guidePresenter.presentations.first?.bundlePath, "/Applications/DeckBar.app")

        let ownedModel = DeckBarAppModel(
            coordinator: DeckBarCoordinator(
                displayBackend: MockDisplayBackend(displays: []),
                telemetryBackend: MockTelemetryBackend(snapshot: uiTestTelemetry),
                powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
                clamshellBackend: clamshell,
                agentQuotaHub: quotaHub
            ),
            agentQuotaHub: quotaHub,
            quotaNotifier: UITestQuotaNotifier(),
            openLoginItemsSettingsHandler: { openedLoginItemsCount += 1 },
            clamshellGuidePresenter: guidePresenter,
            appBundlePath: "/Applications/DeckBar.app"
        )
        ownedModel.start()
        defer { ownedModel.stop() }
        clamshell.setFailNextInstallWithEPERM(true)
        ownedModel.installClamshellHelper()
        for _ in 0..<50 where ownedModel.errorMessage == nil {
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertNotNil(ownedModel.errorMessage)
        let presentationsBeforeRetry = guidePresenter.presentations.count
        ownedModel.installClamshellHelper()
        for _ in 0..<50 where guidePresenter.presentations.count == presentationsBeforeRetry {
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertNil(ownedModel.errorMessage)
    }

    @MainActor
    func testInstallClamshellHelperEPERMStayingNotInstalledOpensLoginItemsAndGuide() async throws {
        @MainActor
        final class RecordingGuidePresenter: ClamshellAuthGuidePresenting {
            var presentations: [(ClamshellHelperStatus, String?, String)] = []
            func present(
                initialStatus: ClamshellHelperStatus,
                initialRuntimeHealth: ClamshellHelperRuntimeHealth,
                diagnosticMessage: String?,
                bundlePath: String
            ) {
                presentations.append((initialStatus, diagnosticMessage, bundlePath))
            }
            func dismiss() {}
        }

        final class EPERMNotInstalledBackend: ClamshellBackend, @unchecked Sendable {
            func helperStatus() -> ClamshellHelperStatus { .notInstalled }

            func installHelper() -> ClamshellHelperStatus {
                installHelperOutcome().status
            }

            func installHelperOutcome() -> ClamshellHelperInstallOutcome {
                ClamshellHelperRegistration.installOutcome(
                    status: { .notInstalled },
                    register: { throw NSError(domain: NSPOSIXErrorDomain, code: 1, userInfo: nil) }
                )
            }

            func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?) { (false, nil) }
            func disarmSafely() async -> Bool { true }
        }

        let quotaHub = AgentQuotaHub(providers: [])
        let guidePresenter = RecordingGuidePresenter()
        var openedLoginItemsCount = 0
        let model = DeckBarAppModel(
            coordinator: DeckBarCoordinator(
                displayBackend: MockDisplayBackend(displays: []),
                telemetryBackend: MockTelemetryBackend(snapshot: uiTestTelemetry),
                powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
                clamshellBackend: EPERMNotInstalledBackend(),
                agentQuotaHub: quotaHub
            ),
            agentQuotaHub: quotaHub,
            quotaNotifier: UITestQuotaNotifier(),
            openLoginItemsSettingsHandler: { openedLoginItemsCount += 1 },
            clamshellGuidePresenter: guidePresenter,
            appBundlePath: "/Users/alice/Downloads/DeckBar.app"
        )
        model.start()
        defer { model.stop() }

        model.installClamshellHelper()
        for _ in 0..<50 where openedLoginItemsCount == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }

        XCTAssertEqual(model.clamshellHelperStatus, .notInstalled)
        XCTAssertEqual(openedLoginItemsCount, 1)
        XCTAssertEqual(guidePresenter.presentations.count, 1)
        XCTAssertEqual(guidePresenter.presentations.first?.0, .notInstalled)
        XCTAssertEqual(guidePresenter.presentations.first?.2, "/Users/alice/Downloads/DeckBar.app")
        let message = try XCTUnwrap(model.errorMessage)
        XCTAssertEqual(guidePresenter.presentations.first?.1, message)
        XCTAssertTrue(message.contains("登录项与扩展"))
        XCTAssertFalse(message.lowercased().contains("operation not permitted"))
    }

    @MainActor
    func testInstallClamshellHelperGuideMatrixMatchesServiceManagementErrors() async throws {
        @MainActor
        final class RecordingGuidePresenter: ClamshellAuthGuidePresenting {
            var presentations: [(status: ClamshellHelperStatus, diagnostic: String?)] = []
            var dismissCount = 0
            func present(
                initialStatus: ClamshellHelperStatus,
                initialRuntimeHealth: ClamshellHelperRuntimeHealth,
                diagnosticMessage: String?,
                bundlePath: String
            ) {
                presentations.append((initialStatus, diagnosticMessage))
            }
            func dismiss() {
                dismissCount += 1
            }
        }

        final class MatrixClamshellBackend: ClamshellBackend, @unchecked Sendable {
            private let lock = NSLock()
            private var currentStatus: ClamshellHelperStatus
            private let postStatus: ClamshellHelperStatus
            private let runtimeStatus: ClamshellHelperRuntimeStatus?
            private let thrownError: NSError?
            private var registerCalls = 0
            private var installCalls = 0

            init(
                initial: ClamshellHelperStatus,
                post: ClamshellHelperStatus,
                runtimeStatus: ClamshellHelperRuntimeStatus?,
                error: NSError?
            ) {
                self.currentStatus = initial
                self.postStatus = post
                self.runtimeStatus = runtimeStatus
                self.thrownError = error
            }

            var recordedRegisterCalls: Int { lock.withLock { registerCalls } }
            var recordedInstallCalls: Int { lock.withLock { installCalls } }

            func helperStatus() -> ClamshellHelperStatus {
                lock.withLock { currentStatus }
            }

            func helperRuntimeStatus() async -> ClamshellHelperRuntimeStatus? {
                lock.withLock { runtimeStatus }
            }

            func installHelper() -> ClamshellHelperStatus {
                installHelperOutcome().status
            }

            func installHelperOutcome() -> ClamshellHelperInstallOutcome {
                let outcome = ClamshellHelperRegistration.installOutcome(
                    status: { self.lock.withLock { self.currentStatus } },
                    register: {
                        self.lock.withLock {
                            self.registerCalls += 1
                            self.currentStatus = self.postStatus
                        }
                        if let error = self.thrownError {
                            throw error
                        }
                    }
                )
                lock.withLock { installCalls += 1 }
                return outcome
            }

            func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?) { (false, nil) }
            func disarmSafely() async -> Bool { true }
        }

        struct CaseSpec {
            let name: String
            let initial: ClamshellHelperStatus
            let post: ClamshellHelperStatus
            let runtimeStatus: ClamshellHelperRuntimeStatus?
            let error: NSError?
            let initialErrorMessage: String?
            let expectedSettingsOpens: Int
            let expectedGuideOpens: Int
            let expectedRegisterCalls: Int
            let expectedErrorMessage: String?
            let expectedClamshellError: String?
            let expectedDismissCount: Int
        }

        let cases: [CaseSpec] = [
            CaseSpec(
                name: "needsApproval/sm11",
                initial: .needsApproval,
                post: .needsApproval,
                runtimeStatus: nil,
                error: NSError(domain: "SMAppServiceErrorDomain", code: 11, userInfo: nil),
                initialErrorMessage: nil,
                expectedSettingsOpens: 1,
                expectedGuideOpens: 1,
                expectedRegisterCalls: 0,
                expectedErrorMessage: nil,
                expectedClamshellError: nil,
                expectedDismissCount: 0
            ),
            CaseSpec(
                name: "needsApproval/sm12",
                initial: .needsApproval,
                post: .needsApproval,
                runtimeStatus: nil,
                error: NSError(domain: "SMAppServiceErrorDomain", code: 12, userInfo: nil),
                initialErrorMessage: nil,
                expectedSettingsOpens: 1,
                expectedGuideOpens: 1,
                expectedRegisterCalls: 0,
                expectedErrorMessage: nil,
                expectedClamshellError: nil,
                expectedDismissCount: 0
            ),
            CaseSpec(
                name: "notInstalled/sm11",
                initial: .notInstalled,
                post: .notInstalled,
                runtimeStatus: nil,
                error: NSError(domain: "SMAppServiceErrorDomain", code: 11, userInfo: nil),
                initialErrorMessage: nil,
                expectedSettingsOpens: 1,
                expectedGuideOpens: 1,
                expectedRegisterCalls: 1,
                expectedErrorMessage: DeckBarErrorFormatter.clamshellInstallFailureMessage(for: NSError(domain: "SMAppServiceErrorDomain", code: 11, userInfo: nil)),
                expectedClamshellError: nil,
                expectedDismissCount: 0
            ),
            CaseSpec(
                name: "notInstalled/eperm",
                initial: .notInstalled,
                post: .notInstalled,
                runtimeStatus: nil,
                error: NSError(domain: NSPOSIXErrorDomain, code: 1, userInfo: nil),
                initialErrorMessage: nil,
                expectedSettingsOpens: 1,
                expectedGuideOpens: 1,
                expectedRegisterCalls: 1,
                expectedErrorMessage: DeckBarErrorFormatter.clamshellInstallFailureMessage(for: NSError(domain: NSPOSIXErrorDomain, code: 1, userInfo: nil)),
                expectedClamshellError: nil,
                expectedDismissCount: 0
            ),
            CaseSpec(
                name: "notInstalledToNeedsApproval/sm11",
                initial: .notInstalled,
                post: .needsApproval,
                runtimeStatus: nil,
                error: NSError(domain: "SMAppServiceErrorDomain", code: 11, userInfo: nil),
                initialErrorMessage: nil,
                expectedSettingsOpens: 1,
                expectedGuideOpens: 1,
                expectedRegisterCalls: 1,
                expectedErrorMessage: nil,
                expectedClamshellError: nil,
                expectedDismissCount: 0
            ),
            CaseSpec(
                name: "notInstalledToNeedsApproval/sm12",
                initial: .notInstalled,
                post: .needsApproval,
                runtimeStatus: nil,
                error: NSError(domain: "SMAppServiceErrorDomain", code: 12, userInfo: nil),
                initialErrorMessage: nil,
                expectedSettingsOpens: 1,
                expectedGuideOpens: 1,
                expectedRegisterCalls: 1,
                expectedErrorMessage: nil,
                expectedClamshellError: nil,
                expectedDismissCount: 0
            ),
            CaseSpec(
                name: "notInstalledToNeedsApproval/posix22",
                initial: .notInstalled,
                post: .needsApproval,
                runtimeStatus: nil,
                error: NSError(domain: NSPOSIXErrorDomain, code: 22, userInfo: nil),
                initialErrorMessage: nil,
                expectedSettingsOpens: 1,
                expectedGuideOpens: 1,
                expectedRegisterCalls: 1,
                expectedErrorMessage: DeckBarErrorFormatter.clamshellInstallFailureMessage(for: NSError(domain: NSPOSIXErrorDomain, code: 22, userInfo: nil)),
                expectedClamshellError: nil,
                expectedDismissCount: 0
            ),
            CaseSpec(
                name: "notInstalled/posix22",
                initial: .notInstalled,
                post: .notInstalled,
                runtimeStatus: nil,
                error: NSError(domain: NSPOSIXErrorDomain, code: 22, userInfo: nil),
                initialErrorMessage: nil,
                expectedSettingsOpens: 0,
                expectedGuideOpens: 0,
                expectedRegisterCalls: 1,
                expectedErrorMessage: DeckBarErrorFormatter.clamshellInstallFailureMessage(for: NSError(domain: NSPOSIXErrorDomain, code: 22, userInfo: nil)),
                expectedClamshellError: nil,
                expectedDismissCount: 0
            ),
            CaseSpec(
                name: "notInstalled/invalidSignature3",
                initial: .notInstalled,
                post: .notInstalled,
                runtimeStatus: nil,
                error: NSError(domain: "SMAppServiceErrorDomain", code: 3, userInfo: nil),
                initialErrorMessage: nil,
                expectedSettingsOpens: 0,
                expectedGuideOpens: 0,
                expectedRegisterCalls: 1,
                expectedErrorMessage: DeckBarErrorFormatter.clamshellInstallFailureMessage(for: NSError(domain: "SMAppServiceErrorDomain", code: 3, userInfo: nil)),
                expectedClamshellError: nil,
                expectedDismissCount: 0
            ),
            CaseSpec(
                name: "ready",
                initial: .ready,
                post: .ready,
                runtimeStatus: ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: false),
                error: nil,
                initialErrorMessage: nil,
                expectedSettingsOpens: 0,
                expectedGuideOpens: 0,
                expectedRegisterCalls: 0,
                expectedErrorMessage: nil,
                expectedClamshellError: nil,
                expectedDismissCount: 1
            ),
            CaseSpec(
                name: "ready/unresponsive",
                initial: .ready,
                post: .ready,
                runtimeStatus: nil,
                error: nil,
                initialErrorMessage: nil,
                expectedSettingsOpens: 0,
                expectedGuideOpens: 0,
                expectedRegisterCalls: 0,
                expectedErrorMessage: DeckBarErrorFormatter.clamshellApprovedUnresponsiveMessage,
                expectedClamshellError: nil,
                expectedDismissCount: 0
            ),
            CaseSpec(
                name: "ready/recovering",
                initial: .ready,
                post: .ready,
                runtimeStatus: ClamshellHelperRuntimeStatus(
                    isSleepDisabled: false,
                    recoveryPending: true,
                    recoveryErrorMessage: "恢复仍在重试"
                ),
                error: nil,
                initialErrorMessage: "显示器通信失败",
                expectedSettingsOpens: 0,
                expectedGuideOpens: 0,
                expectedRegisterCalls: 0,
                expectedErrorMessage: "显示器通信失败",
                expectedClamshellError: "恢复仍在重试",
                expectedDismissCount: 0
            )
        ]

        for spec in cases {
            let quotaHub = AgentQuotaHub(providers: [])
            let backend = MatrixClamshellBackend(
                initial: spec.initial,
                post: spec.post,
                runtimeStatus: spec.runtimeStatus,
                error: spec.error
            )
            let guidePresenter = RecordingGuidePresenter()
            var openedLoginItemsCount = 0
            let model = DeckBarAppModel(
                coordinator: DeckBarCoordinator(
                    displayBackend: MockDisplayBackend(displays: []),
                    telemetryBackend: MockTelemetryBackend(snapshot: uiTestTelemetry),
                    powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
                    clamshellBackend: backend,
                    agentQuotaHub: quotaHub
                ),
                agentQuotaHub: quotaHub,
                quotaNotifier: UITestQuotaNotifier(),
                openLoginItemsSettingsHandler: { openedLoginItemsCount += 1 },
                clamshellGuidePresenter: guidePresenter
            )
            model.start()
            model.errorMessage = spec.initialErrorMessage
            model.installClamshellHelper()
            for _ in 0..<50 where backend.recordedInstallCalls == 0 {
                try await Task.sleep(for: .milliseconds(15))
            }
            for _ in 0..<50 where (
                openedLoginItemsCount != spec.expectedSettingsOpens
                    || guidePresenter.presentations.count != spec.expectedGuideOpens
                    || guidePresenter.dismissCount != spec.expectedDismissCount
                    || model.errorMessage != spec.expectedErrorMessage
                    || model.clamshellError != spec.expectedClamshellError
            ) {
                try await Task.sleep(for: .milliseconds(15))
            }

            XCTAssertEqual(backend.recordedRegisterCalls, spec.expectedRegisterCalls, spec.name)
            XCTAssertEqual(openedLoginItemsCount, spec.expectedSettingsOpens, spec.name)
            XCTAssertEqual(guidePresenter.presentations.count, spec.expectedGuideOpens, spec.name)
            XCTAssertEqual(guidePresenter.dismissCount, spec.expectedDismissCount, spec.name)
            XCTAssertEqual(model.errorMessage, spec.expectedErrorMessage, spec.name)
            XCTAssertEqual(model.clamshellError, spec.expectedClamshellError, spec.name)
            model.stop()
        }
    }
}

final class MacAppVersionInfoTests: XCTestCase {
    func testSwiftPackageVersionFallbackMatchesRelease() {
        XCTAssertEqual(MacAppVersionInfo.shortVersion, "0.13.10")
        XCTAssertEqual(MacAppVersionInfo.buildNumber, "24")
        XCTAssertEqual(MacAppVersionInfo.semanticVersion, SemanticVersion(major: 0, minor: 13, patch: 10))
    }
}

final class MenuBarStatusViewTests: XCTestCase {
    @MainActor
    func testRealStatusItemPinsModuleWidthsWhilePopoverIsOpen() async throws {
        _ = NSApplication.shared
        let model = makeUIModel()
        model.showsMenuBarSummary = true
        model.enabledMenuBarMetrics = Set(MenuBarMetric.allCases)

        let controller = MenuBarController(model: model)
        let item = controller.statusItem
        defer { NSStatusBar.system.removeStatusItem(item) }
        let button = try XCTUnwrap(item.button)
        let status = try XCTUnwrap(button.subviews.compactMap { $0 as? MenuBarStatusView }.first)
        XCTAssertEqual(status.moduleFrames.count, 5)
        XCTAssertEqual(item.length, status.preferredWidth)
        XCTAssertLessThanOrEqual(item.length, 240)

        let shown = Notification(name: NSPopover.willShowNotification)
        let closed = Notification(name: NSPopover.didCloseNotification)
        let originalLength = item.length
        // Regression: pinning happens before `show`, so a metric change in
        // the same click dispatch (before willShow) must not resize the item.
        controller.pinModulesBeforeShow()
        model.setMenuBarItem(.cpu, enabled: false)
        XCTAssertEqual(item.length, originalLength)
        // Restore the metric, then exercise the delegate path as before.
        model.setMenuBarItem(.cpu, enabled: true)
        XCTAssertEqual(item.length, originalLength)
        controller.popoverWillShow(shown)
        model.setMenuBarItem(.cpu, enabled: false)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(item.length, originalLength)
        controller.popoverDidClose(closed)
        XCTAssertLessThan(item.length, originalLength)
    }

    @MainActor
    func testRetinaModulesFitAndRenderInAquaAndDarkAqua() throws {
        _ = NSApplication.shared
        let cases: [Set<MenuBarMetric>] = [[.cpu], [.cpu, .network, .quota], Set(MenuBarMetric.allCases)]
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            for metrics in cases {
                let sample = MenuBarVisualSnapshot(
                    metrics: metrics, telemetry: uiTestTelemetry, quotaRemaining: 100, showsIcon: metrics.count == 5
                )
                let view = MenuBarStatusView(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
                view.appearance = try XCTUnwrap(NSAppearance(named: appearance))
                XCTAssertTrue(view.apply(sample))
                view.setFrameSize(NSSize(width: view.preferredWidth, height: 24))
                XCTAssertLessThanOrEqual(view.preferredWidth, 240)
                XCTAssertEqual(view.moduleFrames.count, metrics.count)
                for (_, frame) in view.moduleFrames {
                    XCTAssertTrue(view.bounds.contains(frame))
                }
                view.needsDisplay = false
                XCTAssertFalse(view.apply(sample))
                XCTAssertFalse(view.needsDisplay)
                let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                let alphas = (0..<bitmap.pixelsHigh).contains { y in
                    (0..<bitmap.pixelsWide).contains { x in
                        (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0
                    }
                }
                XCTAssertTrue(alphas, "Empty render in \(appearance.rawValue) for \(metrics)")
                print("Status view \(appearance.rawValue): \(metrics.count) modules, \(view.preferredWidth) pt")
            }
        }
    }
}

final class PopoverFittingSizeTests: XCTestCase {
    @MainActor
    func testRoutingCardFitsAllModesAndPersistsWithoutStartingHAL() throws {
        let suite = "DeckBar.routing.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = MacAirPodsHighStereoController(defaults: defaults)
        XCTAssertEqual(controller.routingMode, .followSystem)
        for scheme in [ColorScheme.light, .dark] {
            var baseline: CGFloat?
            for mode in MicrophoneInputRoutingMode.allCases {
                controller.setRoutingMode(mode)
                let restored = MacAirPodsHighStereoController(defaults: defaults)
                XCTAssertEqual(restored.routingMode, mode)
                XCTAssertEqual(restored.microphonePermission, .inactive)
                let card = AirPodsHighStereoCard(controller: restored)
                    .environment(\.colorScheme, scheme)
                    .fixedSize(horizontal: true, vertical: true)
                let size = NSHostingView(rootView: card).fittingSize
                XCTAssertLessThanOrEqual(size.width, DeckBarTheme.windowWidth - 32)
                XCTAssertGreaterThan(size.height, 0)
                XCTAssertEqual(size.height, baseline ?? size.height, accuracy: 0.5)
                baseline = size.height
            }
        }
    }

    @MainActor
    func testProtectionIndicatorCardFitsDisplayTabWidthAndLivesInDisplayTabOnly() throws {
        let suite = "DeckBar.protection.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let controller = MacProtectionIndicatorController(defaults: defaults, enablesLiveMonitoring: false)
        let contentWidth = DeckBarTheme.windowWidth - DeckBarTheme.outerPadding * 2 - 2

        for scheme in [ColorScheme.light, .dark] {
            let card = ProtectionIndicatorCard(controller: controller)
                .environment(\.colorScheme, scheme)
                .frame(width: contentWidth)
            let hosting = NSHostingView(rootView: card)
            hosting.frame = NSRect(x: 0, y: 0, width: contentWidth, height: 1)
            hosting.layoutSubtreeIfNeeded()
            let size = hosting.fittingSize
            XCTAssertLessThanOrEqual(size.width, contentWidth + 0.5)
            XCTAssertGreaterThan(size.height, 0)
        }

        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let displayTab = try String(contentsOf: repoRoot.appendingPathComponent("Sources/DeckBarMacOS/UI/DisplayTabView.swift"), encoding: .utf8)
        let settingsView = try String(contentsOf: repoRoot.appendingPathComponent("Sources/DeckBarMacOS/UI/SettingsView.swift"), encoding: .utf8)
        XCTAssertTrue(displayTab.contains("ProtectionIndicatorCard("))
        XCTAssertFalse(settingsView.contains("ProtectionIndicatorCard"))
        XCTAssertFalse(settingsView.contains("protectionIndicatorSection"))
    }

    @MainActor
    func testDarkAquaPopoverFitsEachPage() async throws {
        try await assertPopoverFitsEachPage(appearance: .darkAqua, colorScheme: .dark, isGateEnforced: false)
    }

    @MainActor
    func testAquaPopoverFitsEachPage() async throws {
        try await assertPopoverFitsEachPage(appearance: .aqua, colorScheme: .light, isGateEnforced: false)
    }

    @MainActor
    func testFreeTierDarkAquaPopoverFitsEachPage() async throws {
        try await assertPopoverFitsEachPage(appearance: .darkAqua, colorScheme: .dark, isGateEnforced: true)
    }

    @MainActor
    func testFreeTierAquaPopoverFitsEachPage() async throws {
        try await assertPopoverFitsEachPage(appearance: .aqua, colorScheme: .light, isGateEnforced: true)
    }

    @MainActor
    private func assertPopoverFitsEachPage(appearance: NSAppearance.Name, colorScheme: ColorScheme, isGateEnforced: Bool) async throws {
        _ = NSApplication.shared
        let model = makeUIModel(isGateEnforced: isGateEnforced)
        let sampleEntries: [ProcessUsageEntry] = (1...12).map { (index: Int) -> ProcessUsageEntry in
            let descending = Double(13 - index)
            return ProcessUsageEntry(
                pid: Int32(2000 + index),
                name: "VeryLongProcessApplicationNameExample Helper (Renderer) #\(index)",
                bundleIdentifier: "com.example.app\(index)",
                cpuPercent: Double(80 - index * 4),
                memoryBytes: UInt64(13 - index) * 250_000_000,
                diskReadBytesPerSec: descending * 2_400_000,
                diskWriteBytesPerSec: descending * 650_000,
                networkDownBytesPerSec: descending * 85_000,
                networkUpBytesPerSec: descending * 14_000,
                isCurrentUserOwned: index > 2
            )
        }
        model.processDrilldown.seedForTesting(
            snapshot: ProcessResourceSnapshot(
                timestamp: Date(),
                entries: sampleEntries,
                hasRateBaseline: true,
                networkStatus: .ready,
                isPartialVisibility: true,
                logicalCPUCount: 8
            )
        )
        let pages: [(DeckBarPopoverSurfaceKind, DeckBarPopoverTabKind, DeckBarQuickPanelKind, ClosedRange<CGFloat>)] =
            DeckBarPopoverTabKind.allCases.map { (.main, $0, .none, 452...452) }
            + SystemMetricCategory.allCases.map { (.processDrilldown($0), .system, .none, 452...452) }
            + [
                (.main, .display, .keepAwake, 453...520),
                (.main, .quota, .clamshell, 453...520),
                (.settings, .display, .none, 520...520),
                (.onboarding, .display, .none, 500...500)
            ]

        for (surface, tab, panel, heightRange) in pages {
            var preferredHeight: CGFloat = 0
            let root = DeckBarPopoverView(model: model, initialSurface: surface, initialTab: tab, initialQuickPanel: panel) {
                preferredHeight = $0
            }
            .environment(\.colorScheme, colorScheme)
            let hosting = NSHostingView(rootView: root)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: DeckBarTheme.windowWidth, height: DeckBarTheme.defaultWindowHeight),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.appearance = try XCTUnwrap(NSAppearance(named: appearance))
            window.contentView = hosting
            defer { window.close() }

            for _ in 0..<50 {
                hosting.layoutSubtreeIfNeeded()
                let size = hosting.fittingSize
                if heightRange.contains(size.height), abs(size.height - preferredHeight) <= 0.5 { break }
                try await Task.sleep(for: .milliseconds(20))
            }

            let size = hosting.fittingSize
            let page = "\(appearance.rawValue) \(surface)/\(tab)/\(panel)"
            print("Popover fitting size \(page): \(size.width) × \(size.height) pt (preferred \(preferredHeight) pt)")
            XCTAssertEqual(size.width, DeckBarTheme.windowWidth, accuracy: 0.5, page)
            XCTAssertTrue(heightRange.contains(size.height), "\(page) height \(size.height) outside \(heightRange)")
            XCTAssertEqual(size.height, preferredHeight, accuracy: 0.5, page)
        }
    }
}

@MainActor
private final class TabBodyTracker {
    private(set) var counts: [DeckBarPopoverTabKind: Int] = [:]

    func record(_ tab: DeckBarPopoverTabKind) {
        counts[tab, default: 0] += 1
    }

    func count(for tab: DeckBarPopoverTabKind) -> Int {
        counts[tab, default: 0]
    }
}

private struct ObservedTabProbeView: View {
    let tab: DeckBarPopoverTabKind
    let model: DeckBarAppModel
    let tracker: TabBodyTracker

    var body: some View {
        let _ = observeTabDependencies()
        Color.clear
    }

    private func observeTabDependencies() {
        tracker.record(tab)
        switch tab {
        case .display:
            _ = model.displays.cards
        case .peripherals:
            _ = model.externalVolumes
        case .clipboard:
            _ = model.visibleClipboardEntries
            _ = model.clipboardSearchText
        case .system:
            _ = model.telemetry.snapshot
            _ = model.telemetry.cpuHistory
            _ = model.telemetry.networkDownHistory
        case .quota:
            _ = model.agentQuotaSnapshots
            _ = model.showUninstalledAgentQuotas
        }
    }
}

final class PopoverActiveTabMountingTests: XCTestCase {
    @MainActor
    func testHiddenPopoverTabsDoNotMountOrInvalidateWhileClosedAndInactive() async throws {
        _ = NSApplication.shared
        let quotaHub = AgentQuotaHub(providers: [])
        let telemetryBackend = MockTelemetryBackend(snapshot: makeTelemetrySample(index: 1, cpu: 0.25, netDown: 100))
        let coordinator = DeckBarCoordinator(
            displayBackend: MockDisplayBackend(displays: []),
            telemetryBackend: telemetryBackend,
            powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
            agentQuotaHub: quotaHub
        )
        let model = DeckBarAppModel(
            coordinator: coordinator,
            agentQuotaHub: quotaHub,
            quotaNotifier: UITestQuotaNotifier()
        )
        model.showsMenuBarSummary = false
        model.start()
        defer { model.stop() }

        let tracker = TabBodyTracker()
        let root = DeckBarPopoverView(
            model: model,
            initialSurface: .main,
            initialTab: .display,
            tabContentBuilder: { tab in
                AnyView(ObservedTabProbeView(tab: tab, model: model, tracker: tracker))
            }
        )
        let hosting = NSHostingView(rootView: root)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: DeckBarTheme.windowWidth, height: DeckBarTheme.defaultWindowHeight),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer { window.close() }

        func pumpLayout(turns: Int = 3) async throws {
            for _ in 0..<turns {
                hosting.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
        }

        func pumpLayout(until condition: () -> Bool) async throws {
            for _ in 0..<20 {
                hosting.layoutSubtreeIfNeeded()
                if condition() { break }
                try await Task.sleep(for: .milliseconds(20))
            }
        }

        // 1. Popover closed: telemetry updates accumulate history without mounting any tab views.
        await coordinator.refreshTelemetry()
        await model.publishState()
        await telemetryBackend.setSnapshot(makeTelemetrySample(index: 2, cpu: 0.45, netDown: 200))
        await coordinator.refreshTelemetry()
        await model.publishState()
        try await pumpLayout()

        for tab in DeckBarPopoverTabKind.allCases {
            XCTAssertEqual(tracker.count(for: tab), 0, "Tab \(tab) must not evaluate while popover is closed")
        }
        XCTAssertEqual(model.telemetry.cpuHistory.count, 2)
        XCTAssertEqual(model.telemetry.networkDownHistory.count, 2)

        // 2. Popover open on Display: only Display mounts; telemetry ticks do not evaluate System.
        model.setPopoverVisible(true)
        try await pumpLayout { tracker.count(for: .display) > 0 }
        XCTAssertGreaterThan(tracker.count(for: .display), 0)
        for tab in DeckBarPopoverTabKind.allCases where tab != .display {
            XCTAssertEqual(tracker.count(for: tab), 0, "Inactive tab \(tab) must not evaluate while Display is selected")
        }

        await telemetryBackend.setSnapshot(makeTelemetrySample(index: 3, cpu: 0.65, netDown: 300))
        await coordinator.refreshTelemetry()
        await model.publishState()
        try await pumpLayout()
        XCTAssertEqual(tracker.count(for: .system), 0, "System tab must not evaluate while Display is active")
        XCTAssertEqual(model.telemetry.cpuHistory.count, 3)

        // 3. Hotkey switches to Clipboard: only Clipboard mounts next; other tabs remain unmounted.
        model.handleClipboardHotKeyTriggered()
        try await pumpLayout { tracker.count(for: .clipboard) > 0 }
        XCTAssertGreaterThan(tracker.count(for: .clipboard), 0)
        for tab in [DeckBarPopoverTabKind.peripherals, .system, .quota] {
            XCTAssertEqual(tracker.count(for: tab), 0, "Unselected tab \(tab) must remain unmounted")
        }

        // 4. Popover closes again: active tab unmounts and subsequent telemetry causes zero evaluations.
        model.setPopoverVisible(false)
        try await pumpLayout()
        let countsAfterClose = tracker.counts

        await telemetryBackend.setSnapshot(makeTelemetrySample(index: 4, cpu: 0.85, netDown: 400))
        await coordinator.refreshTelemetry()
        await model.publishState()
        try await pumpLayout()

        for tab in DeckBarPopoverTabKind.allCases {
            XCTAssertEqual(
                tracker.count(for: tab),
                countsAfterClose[tab, default: 0],
                "Tab \(tab) must not evaluate after popover closes"
            )
        }
        XCTAssertEqual(model.telemetry.cpuHistory.count, 4)
    }

    @MainActor
    func testClipboardHotKeyFocusRequestIsConsumedOnce() {
        let model = makeUIModel()
        var didRequestOpen = false
        model.onRequestOpenPopover = { didRequestOpen = true }

        XCTAssertFalse(model.consumeClipboardSearchFocusRequest())

        model.handleClipboardHotKeyTriggered()
        XCTAssertTrue(didRequestOpen)
        XCTAssertEqual(model.requestedTab, .clipboard)
        XCTAssertTrue(model.consumeClipboardSearchFocusRequest())
        XCTAssertFalse(model.consumeClipboardSearchFocusRequest())

        model.handleClipboardHotKeyTriggered()
        XCTAssertTrue(model.consumeClipboardSearchFocusRequest())
        XCTAssertFalse(model.consumeClipboardSearchFocusRequest())
    }

    @MainActor
    func testHoistedTabStatePersistsAcrossPopoverCloseAndReopen() {
        let model = makeUIModel()
        model.setPopoverVisible(true)
        model.clipboardSearchText = "invoice"
        model.showUninstalledAgentQuotas = true

        model.setPopoverVisible(false)
        XCTAssertFalse(model.isPopoverOpen)

        model.setPopoverVisible(true)
        XCTAssertTrue(model.isPopoverOpen)
        XCTAssertEqual(model.clipboardSearchText, "invoice")
        XCTAssertTrue(model.showUninstalledAgentQuotas)
    }

    private func makeTelemetrySample(index: Int, cpu: Double, netDown: UInt64) -> SystemSnapshot {
        SystemSnapshot(
            timestamp: Date(timeIntervalSince1970: Double(index)),
            cpuTotal: cpu,
            cpuPerformanceCores: nil,
            cpuEfficiencyCores: nil,
            memoryUsedBytes: 1,
            memoryTotalBytes: 1,
            memoryPressure: .normal,
            diskFreeBytes: 0,
            diskReadBytesPerSec: 0,
            diskWriteBytesPerSec: 0,
            cpuTempCelsius: 50,
            fanRpm: [],
            systemPowerWatts: nil,
            netDownBytesPerSec: netDown,
            netUpBytesPerSec: 0
        )
    }
}

private actor QuotaFetchProbe {
    private var count = 0

    func record() {
        count += 1
    }

    func fetchCount() -> Int {
        count
    }
}

private struct FreeTierCountingQuotaProvider: AgentQuotaProvider {
    let providerID = "counting-test"
    let displayName = "Counting Test"
    let probe: QuotaFetchProbe

    func isInstalledLocally() -> Bool { true }

    func fetchQuota() async -> AgentQuotaSnapshot {
        await probe.record()
        return AgentQuotaSnapshot(
            id: providerID,
            displayName: displayName,
            status: .warning,
            remainingPercent: 10,
            usageSummary: "低额测试",
            resetsAt: nil,
            updatedAt: Date(),
            windows: []
        )
    }
}

private actor RecordingQuotaNotifier: QuotaAlertSending {
    private var sentCount = 0

    func send(_ alert: QuotaAlert) async -> Bool {
        sentCount += 1
        return true
    }

    func count() -> Int {
        sentCount
    }
}

final class FreeTierQuotaGatingTests: XCTestCase {
    private let officialVectorKey =
        "DECKBAR-PRO-eyJlbWFpbCI6InZlY3RvckBkZWNrYmFyLnRlc3QiLCJpZCI6InRlc3QtdmVjdG9yLTAwMSIsImlzc3VlZEF0IjoxNzY2MTMxMjAwLCJ0aWVyIjoicHJvIiwidiI6MX0.8TQVzL9ARZgYiJ6cEDrlNtLlel1fvEHzBgI-AspTe3Bqp4LjN9j_iAuFVVFP-qk-wMkW0bLFpselj8DalIFADg"

    func testVisibleTabsExcludeQuotaWhenLockedAndIncludeQuotaWhenUnlocked() {
        XCTAssertEqual(
            DeckBarPopoverTabKind.visibleTabs(isAgentQuotaUnlocked: false),
            [.display, .peripherals, .clipboard, .system]
        )
        XCTAssertEqual(
            DeckBarPopoverTabKind.visibleTabs(isAgentQuotaUnlocked: true),
            [.display, .peripherals, .clipboard, .system, .quota]
        )
    }

    @MainActor
    func testFreeTierDefaultMetricsExcludeQuotaAndDropMenuBarWidthBy49pt() {
        let defaults = UserDefaults.standard
        let savedValues = Dictionary(uniqueKeysWithValues: MenuBarMetric.allCases.map {
            ($0.defaultsKey, defaults.object(forKey: $0.defaultsKey))
        })
        defer {
            for (key, value) in savedValues {
                if let value {
                    defaults.set(value, forKey: key)
                } else {
                    defaults.removeObject(forKey: key)
                }
            }
        }
        for metric in MenuBarMetric.allCases {
            defaults.removeObject(forKey: metric.defaultsKey)
        }

        let freeModel = makeUIModel(isGateEnforced: true)
        XCTAssertEqual(freeModel.enabledMenuBarMetrics, [.cpu, .network])
        XCTAssertEqual(freeModel.effectiveEnabledMenuBarMetrics, [.cpu, .network])

        let proModel = makeUIModel(isGateEnforced: false)
        XCTAssertEqual(proModel.enabledMenuBarMetrics, [.cpu, .network, .quota])

        let freeView = MenuBarStatusView(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        _ = freeView.apply(freeModel.menuBarVisualSnapshot(for: [.cpu, .network, .quota], showsIcon: false))

        let proView = MenuBarStatusView(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        _ = proView.apply(proModel.menuBarVisualSnapshot(for: [.cpu, .network, .quota], showsIcon: false))

        XCTAssertEqual(freeView.moduleFrames.map(\.metric), [.cpu, .network])
        XCTAssertEqual(proView.moduleFrames.map(\.metric), [.cpu, .network, .quota])
        XCTAssertEqual(proView.preferredWidth - freeView.preferredWidth, 49, accuracy: 0.5)
    }

    @MainActor
    func testFreeTierBlocksQuotaRefreshAlertsAndSyncsOnLicenseToggle() async throws {
        let probe = QuotaFetchProbe()
        let notifier = RecordingQuotaNotifier()
        let quotaHub = AgentQuotaHub(providers: [FreeTierCountingQuotaProvider(probe: probe)])
        let tempStore = LicenseKeyFileStore(
            fileURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("DeckBarQuotaGateTest-\(UUID().uuidString)/license.key")
        )
        let licenseController = MacLicenseController(store: tempStore, isGateEnforced: true)
        let model = DeckBarAppModel(
            coordinator: DeckBarCoordinator(
                displayBackend: MockDisplayBackend(displays: []),
                telemetryBackend: MockTelemetryBackend(snapshot: uiTestTelemetry),
                powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
                agentQuotaHub: quotaHub
            ),
            agentQuotaHub: quotaHub,
            quotaNotifier: notifier,
            licenseController: licenseController
        )

        var menuBarChangeCount = 0
        model.onMenuBarChange = { menuBarChangeCount += 1 }
        model.showsMenuBarSummary = true
        model.enabledMenuBarMetrics = [.cpu, .network, .quota]

        // Locked: effective metrics exclude .quota, enabling .quota is ignored, and zero refreshes/alerts run.
        XCTAssertEqual(model.effectiveEnabledMenuBarMetrics, [.cpu, .network])
        XCTAssertFalse(model.menuBarVisualSnapshot(for: model.enabledMenuBarMetrics, showsIcon: false).metrics.contains(.quota))

        model.enabledMenuBarMetrics = [.cpu, .network]
        model.setMenuBarItem(.quota, enabled: true)
        XCTAssertFalse(model.enabledMenuBarMetrics.contains(.quota))

        // Restore persisted .quota preference and verify zero polling/alerts while Free.
        model.enabledMenuBarMetrics = [.cpu, .network, .quota]
        model.start()
        defer { model.stop() }
        model.setPopoverVisible(true)
        model.setDisplayedTab(.quota)
        model.refreshAgentQuota()
        try await Task.sleep(for: .milliseconds(100))

        let lockedFetches = await probe.fetchCount()
        let lockedAlerts = await notifier.count()
        XCTAssertEqual(lockedFetches, 0)
        XCTAssertEqual(lockedAlerts, 0)

        // Activate Pro: triggers onMenuBarChange, restores .quota effective metric, and permits refresh.
        let beforeActivateChanges = menuBarChangeCount
        XCTAssertTrue(model.activateProLicense(officialVectorKey))
        XCTAssertGreaterThan(menuBarChangeCount, beforeActivateChanges)
        XCTAssertTrue(model.effectiveEnabledMenuBarMetrics.contains(.quota))
        XCTAssertTrue(model.menuBarVisualSnapshot(for: model.enabledMenuBarMetrics, showsIcon: false).metrics.contains(.quota))

        model.refreshAgentQuota()
        for _ in 0..<20 {
            if await probe.fetchCount() > 0 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let unlockedFetches = await probe.fetchCount()
        XCTAssertGreaterThan(unlockedFetches, 0)

        // Deactivate Pro: triggers onMenuBarChange, hides .quota again while preserving enabledMenuBarMetrics.
        let beforeDeactivateChanges = menuBarChangeCount
        model.deactivateProLicense()
        XCTAssertGreaterThan(menuBarChangeCount, beforeDeactivateChanges)
        XCTAssertTrue(model.enabledMenuBarMetrics.contains(.quota))
        XCTAssertFalse(model.effectiveEnabledMenuBarMetrics.contains(.quota))
        XCTAssertFalse(model.menuBarVisualSnapshot(for: model.enabledMenuBarMetrics, showsIcon: false).metrics.contains(.quota))
    }
}

final class ProPromptGatingTests: XCTestCase {
    private let officialVectorKey =
        "DECKBAR-PRO-eyJlbWFpbCI6InZlY3RvckBkZWNrYmFyLnRlc3QiLCJpZCI6InRlc3QtdmVjdG9yLTAwMSIsImlzc3VlZEF0IjoxNzY2MTMxMjAwLCJ0aWVyIjoicHJvIiwidiI6MX0.8TQVzL9ARZgYiJ6cEDrlNtLlel1fvEHzBgI-AspTe3Bqp4LjN9j_iAuFVVFP-qk-wMkW0bLFpselj8DalIFADg"

    @MainActor
    func testLockedProActionsOpenContextualPromptInsteadOfSettings() {
        let model = makeUIModel(isGateEnforced: true)
        let initialSettingsRequests = model.openSettingsRequestID

        model.toggleClamshell(enabled: true)
        XCTAssertEqual(model.promptedProFeature, .clamshellKeepAwake)
        XCTAssertEqual(model.openSettingsRequestID, initialSettingsRequests)

        model.dismissProPrompt()
        XCTAssertNil(model.promptedProFeature)

        model.setSmoothMouseScrollEnabled(true)
        XCTAssertEqual(model.promptedProFeature, .smoothMouseScroll)
        XCTAssertFalse(model.mouseScrollSettings.smoothMouseScrollEnabled)
        XCTAssertEqual(model.openSettingsRequestID, initialSettingsRequests)

        model.dismissProPrompt()
        model.setClipboardPasteOnSelectEnabled(true)
        XCTAssertEqual(model.promptedProFeature, .clipboardProFeatures)
        XCTAssertFalse(model.clipboardSettings.pasteOnSelectEnabled)
        XCTAssertEqual(model.openSettingsRequestID, initialSettingsRequests)

        model.dismissProPrompt()
        model.toggleClipboardPin(id: UUID())
        XCTAssertEqual(model.promptedProFeature, .clipboardProFeatures)
        XCTAssertEqual(model.openSettingsRequestID, initialSettingsRequests)
    }

    @MainActor
    func testActivatingValidLicenseDismissesProPromptAndUnlocksFeatures() {
        let model = makeUIModel(isGateEnforced: true)
        model.presentProPrompt(for: .processDrilldown)
        XCTAssertEqual(model.promptedProFeature, .processDrilldown)

        XCTAssertTrue(model.activateProLicense(officialVectorKey))
        XCTAssertNil(model.promptedProFeature)
        XCTAssertTrue(model.isProUnlocked)
        XCTAssertTrue(model.isFeatureUnlocked(.processDrilldown))
        XCTAssertTrue(model.isFeatureUnlocked(.clamshellKeepAwake))

        model.presentProPrompt(for: .clamshellKeepAwake)
        XCTAssertNil(model.promptedProFeature)
    }

    @MainActor
    func testPopoverWithContextualUnlockSheetFitsBoundsOnMainAndSettings() async throws {
        _ = NSApplication.shared
        let model = makeUIModel(isGateEnforced: true)
        let cases: [(DeckBarPopoverSurfaceKind, DeckBarPopoverTabKind, DeckBarFeature, CGFloat)] = [
            (.main, .system, .processDrilldown, DeckBarTheme.defaultWindowHeight),
            (.settings, .display, .clipboardProFeatures, DeckBarTheme.maximumWindowHeight)
        ]

        for (surface, tab, feature, expectedHeight) in cases {
            model.presentProPrompt(for: feature)
            var preferredHeight: CGFloat = 0
            let root = DeckBarPopoverView(model: model, initialSurface: surface, initialTab: tab) {
                preferredHeight = $0
            }
            .environment(\.colorScheme, .dark)
            let hosting = NSHostingView(rootView: root)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: DeckBarTheme.windowWidth, height: expectedHeight),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.appearance = try XCTUnwrap(NSAppearance(named: .darkAqua))
            window.contentView = hosting
            defer { window.close() }

            for _ in 0..<25 {
                hosting.layoutSubtreeIfNeeded()
                let size = hosting.fittingSize
                if abs(size.height - expectedHeight) <= 0.5, abs(preferredHeight - expectedHeight) <= 0.5 { break }
                try await Task.sleep(for: .milliseconds(20))
            }

            let size = hosting.fittingSize
            XCTAssertEqual(size.width, DeckBarTheme.windowWidth, accuracy: 0.5)
            XCTAssertEqual(size.height, expectedHeight, accuracy: 0.5)
            XCTAssertLessThanOrEqual(size.height, DeckBarTheme.maximumWindowHeight)
        }
    }
}

final class ClamshellAuthGuideControllerTests: XCTestCase {
    @MainActor
    func testPollingDetectsReadyCancelsTimerAndAutoDismisses() async throws {
        var checkCount = 0
        var readyCallbackCount = 0
        let controller = ClamshellAuthGuideController(
            checkStatus: {
                checkCount += 1
                if checkCount >= 2 {
                    return ClamshellAuthGuideCheckResult(
                        registrationStatus: .ready,
                        runtimeHealth: .healthy
                    )
                }
                return ClamshellAuthGuideCheckResult(
                    registrationStatus: .needsApproval,
                    runtimeHealth: .notApplicable
                )
            },
            openSystemSettings: {},
            onReadyDetected: { readyCallbackCount += 1 },
            pollInterval: .milliseconds(30),
            readyAutoDismissDelay: .milliseconds(250),
            repositionDelay: .milliseconds(500),
            enablesPanelWindow: false
        )

        controller.present(initialStatus: .needsApproval, diagnosticMessage: nil, bundlePath: "/Applications/DeckBar.app")
        XCTAssertTrue(controller.state.isPresented)
        XCTAssertTrue(controller.hasActivePollingTask)

        for _ in 0..<80 where !controller.state.isReady {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(controller.state.isReady)
        XCTAssertEqual(readyCallbackCount, 1)
        XCTAssertFalse(controller.hasActivePollingTask)
        XCTAssertTrue(controller.hasActiveAutoDismissTask)

        for _ in 0..<80 where controller.state.isPresented {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(controller.state.isPresented)
        XCTAssertFalse(controller.hasActivePollingTask)
        XCTAssertFalse(controller.hasActiveAutoDismissTask)
        XCTAssertEqual(checkCount, 2)
    }

    @MainActor
    func testRetryNowInvokesManualRetryCheckStatusWhilePollingUsesCheckStatus() async throws {
        var pollChecks = 0
        var manualChecks = 0
        let controller = ClamshellAuthGuideController(
            checkStatus: {
                pollChecks += 1
                return ClamshellAuthGuideCheckResult(
                    registrationStatus: .ready,
                    runtimeHealth: .unresponsive,
                    diagnosticMessage: DeckBarErrorFormatter.clamshellApprovedUnresponsiveMessage
                )
            },
            manualRetryCheckStatus: {
                manualChecks += 1
                return ClamshellAuthGuideCheckResult(
                    registrationStatus: .ready,
                    runtimeHealth: .healthy
                )
            },
            openSystemSettings: {},
            onReadyDetected: {},
            pollInterval: .milliseconds(30),
            readyAutoDismissDelay: .milliseconds(250),
            repositionDelay: .milliseconds(500),
            enablesPanelWindow: false
        )

        controller.present(initialStatus: .ready, diagnosticMessage: nil, bundlePath: "/Applications/DeckBar.app")
        for _ in 0..<50 where pollChecks == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertGreaterThanOrEqual(pollChecks, 1)
        XCTAssertEqual(manualChecks, 0)

        controller.retryNow()
        for _ in 0..<50 where !controller.state.isReady {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(manualChecks, 1)
        XCTAssertTrue(controller.state.isReady)
        controller.dismiss()
    }

    @MainActor
    func testDismissAndRepresentCancelPreviousPollingWithoutLeak() async throws {
        var checkCount = 0
        let controller = ClamshellAuthGuideController(
            checkStatus: {
                checkCount += 1
                return ClamshellAuthGuideCheckResult(
                    registrationStatus: .needsApproval,
                    runtimeHealth: .notApplicable
                )
            },
            openSystemSettings: {},
            onReadyDetected: {},
            pollInterval: .milliseconds(25),
            readyAutoDismissDelay: .milliseconds(50),
            repositionDelay: .milliseconds(500),
            enablesPanelWindow: false
        )

        controller.present(initialStatus: .notInstalled, diagnosticMessage: "需批准", bundlePath: "/Users/alice/Downloads/DeckBar.app")
        XCTAssertNotNil(controller.state.locationBlockerMessage)
        XCTAssertTrue(controller.hasActivePollingTask)

        controller.present(initialStatus: .needsApproval, diagnosticMessage: nil, bundlePath: "/Applications/DeckBar.app")
        XCTAssertNil(controller.state.locationBlockerMessage)
        XCTAssertTrue(controller.hasActivePollingTask)

        for _ in 0..<40 where checkCount == 0 {
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertGreaterThanOrEqual(checkCount, 1)

        controller.dismiss()
        let countAtDismiss = checkCount
        XCTAssertFalse(controller.state.isPresented)
        XCTAssertFalse(controller.hasActivePollingTask)
        XCTAssertFalse(controller.hasActiveAutoDismissTask)

        try await Task.sleep(for: .milliseconds(90))
        XCTAssertEqual(checkCount, countAtDismiss)
    }

    @MainActor
    func testGuidePollingStaysPendingOnNilRuntimePreservesUnrelatedErrorThenBecomesReady() async throws {
        final class RuntimeSequenceBackend: ClamshellBackend, @unchecked Sendable {
            private let lock = NSLock()
            private var status: ClamshellHelperStatus = .needsApproval
            private var runtime: ClamshellHelperRuntimeStatus? = nil
            private var checks = 0

            func setState(status: ClamshellHelperStatus, runtime: ClamshellHelperRuntimeStatus?) {
                lock.withLock {
                    self.status = status
                    self.runtime = runtime
                }
            }

            var checkCount: Int { lock.withLock { checks } }

            func helperStatus() -> ClamshellHelperStatus {
                lock.withLock {
                    checks += 1
                    return status
                }
            }

            func helperRuntimeStatus() async -> ClamshellHelperRuntimeStatus? {
                lock.withLock { runtime }
            }

            func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?) { (false, nil) }
            func disarmSafely() async -> Bool { false }
        }

        let backend = RuntimeSequenceBackend()
        let quotaHub = AgentQuotaHub(providers: [])
        let coordinator = DeckBarCoordinator(
            displayBackend: MockDisplayBackend(displays: []),
            telemetryBackend: MockTelemetryBackend(snapshot: uiTestTelemetry),
            powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
            clamshellBackend: backend,
            agentQuotaHub: quotaHub
        )
        var openSettingsCount = 0
        let model = DeckBarAppModel(
            coordinator: coordinator,
            agentQuotaHub: quotaHub,
            quotaNotifier: UITestQuotaNotifier(),
            openLoginItemsSettingsHandler: { openSettingsCount += 1 }
        )
        let guide = model.makeClamshellGuideController(
            pollInterval: .milliseconds(25),
            readyAutoDismissDelay: .milliseconds(250),
            repositionDelay: .milliseconds(500),
            enablesPanelWindow: false
        )
        model.setClamshellGuidePresenter(guide)
        model.start()
        defer { model.stop() }

        model.errorMessage = "显示器通信失败"
        guide.present(initialStatus: .needsApproval, diagnosticMessage: nil, bundlePath: "/Applications/DeckBar.app")

        backend.setState(status: .ready, runtime: nil)
        for _ in 0..<80 where guide.state.runtimeHealth != .unresponsive {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(guide.state.runtimeHealth, .unresponsive)
        XCTAssertFalse(guide.state.isReady)
        XCTAssertTrue(guide.state.isApprovedAwaitingRuntime)
        XCTAssertTrue(guide.hasActivePollingTask)
        XCTAssertFalse(guide.hasActiveAutoDismissTask)
        XCTAssertEqual(guide.state.diagnosticMessage, DeckBarErrorFormatter.clamshellApprovedUnresponsiveMessage)
        XCTAssertEqual(model.errorMessage, "显示器通信失败")
        XCTAssertEqual(openSettingsCount, 0)

        backend.setState(status: .ready, runtime: ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: false))
        for _ in 0..<80 where !guide.state.isReady {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(guide.state.isReady)
        XCTAssertFalse(guide.hasActivePollingTask)
        XCTAssertTrue(guide.hasActiveAutoDismissTask)
        XCTAssertEqual(model.errorMessage, "显示器通信失败")

        for _ in 0..<80 where guide.state.isPresented {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(guide.state.isPresented)
        XCTAssertEqual(model.errorMessage, "显示器通信失败")
        XCTAssertEqual(openSettingsCount, 0)
    }

    @MainActor
    func testGuidePollingStaysPendingDuringRecoveryPreservesCoreAndDisplayErrorsThenBecomesReady() async throws {
        final class RecoverySequenceBackend: ClamshellBackend, @unchecked Sendable {
            private let lock = NSLock()
            private var status: ClamshellHelperStatus = .needsApproval
            private var runtime: ClamshellHelperRuntimeStatus? = ClamshellHelperRuntimeStatus(
                isSleepDisabled: false,
                recoveryPending: true,
                recoveryErrorMessage: "恢复仍在重试"
            )

            func setState(status: ClamshellHelperStatus, runtime: ClamshellHelperRuntimeStatus?) {
                lock.withLock {
                    self.status = status
                    self.runtime = runtime
                }
            }

            func helperStatus() -> ClamshellHelperStatus { lock.withLock { status } }
            func helperRuntimeStatus() async -> ClamshellHelperRuntimeStatus? { lock.withLock { runtime } }
            func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?) { (false, "恢复仍在重试") }
            func disarmSafely() async -> Bool { false }
        }

        let backend = RecoverySequenceBackend()
        let quotaHub = AgentQuotaHub(providers: [])
        let coordinator = DeckBarCoordinator(
            displayBackend: MockDisplayBackend(displays: []),
            telemetryBackend: MockTelemetryBackend(snapshot: uiTestTelemetry),
            powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
            clamshellBackend: backend,
            agentQuotaHub: quotaHub
        )
        var openSettingsCount = 0
        let model = DeckBarAppModel(
            coordinator: coordinator,
            agentQuotaHub: quotaHub,
            quotaNotifier: UITestQuotaNotifier(),
            openLoginItemsSettingsHandler: { openSettingsCount += 1 }
        )
        let guide = model.makeClamshellGuideController(
            pollInterval: .milliseconds(25),
            readyAutoDismissDelay: .milliseconds(250),
            repositionDelay: .milliseconds(500),
            enablesPanelWindow: false
        )
        model.setClamshellGuidePresenter(guide)
        model.start()
        defer { model.stop() }

        model.errorMessage = "显示器通信失败"
        guide.present(initialStatus: .needsApproval, diagnosticMessage: nil, bundlePath: "/Applications/DeckBar.app")

        backend.setState(
            status: .ready,
            runtime: ClamshellHelperRuntimeStatus(
                isSleepDisabled: false,
                recoveryPending: true,
                recoveryErrorMessage: "恢复仍在重试"
            )
        )
        for _ in 0..<80 where guide.state.runtimeHealth != .recovering(message: "恢复仍在重试") {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(guide.state.isReady)
        XCTAssertTrue(guide.state.isApprovedAwaitingRuntime)
        XCTAssertTrue(guide.hasActivePollingTask)
        XCTAssertFalse(guide.hasActiveAutoDismissTask)
        let corePending = await coordinator.state
        XCTAssertEqual(corePending.clamshellError, "恢复仍在重试")
        XCTAssertEqual(model.clamshellError, "恢复仍在重试")
        XCTAssertEqual(model.errorMessage, "显示器通信失败")
        XCTAssertEqual(openSettingsCount, 0)

        backend.setState(status: .ready, runtime: ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: false))
        for _ in 0..<80 where !guide.state.isReady {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(guide.state.isReady)
        let coreHealthy = await coordinator.state
        XCTAssertNil(coreHealthy.clamshellError)
        XCTAssertNil(model.clamshellError)
        XCTAssertEqual(model.errorMessage, "显示器通信失败")

        for _ in 0..<80 where guide.state.isPresented {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(guide.state.isPresented)
        XCTAssertEqual(openSettingsCount, 0)
    }

    @MainActor
    func testGuideReadyClearsOnlyInstallOwnedErrorAndPreservesDisplayError() async throws {
        final class TransitionBackend: ClamshellBackend, @unchecked Sendable {
            private let lock = NSLock()
            private var status: ClamshellHelperStatus = .notInstalled
            private var runtime: ClamshellHelperRuntimeStatus? = nil

            func approveHealthy() {
                lock.withLock {
                    status = .ready
                    runtime = ClamshellHelperRuntimeStatus(isSleepDisabled: false, recoveryPending: false)
                }
            }

            func resetToNotInstalled() {
                lock.withLock {
                    status = .notInstalled
                    runtime = nil
                }
            }

            func helperStatus() -> ClamshellHelperStatus { lock.withLock { status } }
            func helperRuntimeStatus() async -> ClamshellHelperRuntimeStatus? { lock.withLock { runtime } }

            func installHelper() -> ClamshellHelperStatus { installHelperOutcome().status }

            func installHelperOutcome() -> ClamshellHelperInstallOutcome {
                ClamshellHelperRegistration.installOutcome(
                    status: { .notInstalled },
                    register: { throw NSError(domain: NSPOSIXErrorDomain, code: 1, userInfo: nil) }
                )
            }

            func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?) { (false, nil) }
            func disarmSafely() async -> Bool { false }
        }

        let backend = TransitionBackend()
        let quotaHub = AgentQuotaHub(providers: [])
        let model = DeckBarAppModel(
            coordinator: DeckBarCoordinator(
                displayBackend: MockDisplayBackend(displays: []),
                telemetryBackend: MockTelemetryBackend(snapshot: uiTestTelemetry),
                powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
                clamshellBackend: backend,
                agentQuotaHub: quotaHub
            ),
            agentQuotaHub: quotaHub,
            quotaNotifier: UITestQuotaNotifier(),
            openLoginItemsSettingsHandler: {}
        )
        let guide = model.makeClamshellGuideController(
            pollInterval: .milliseconds(25),
            readyAutoDismissDelay: .milliseconds(250),
            repositionDelay: .milliseconds(500),
            enablesPanelWindow: false
        )
        model.setClamshellGuidePresenter(guide)
        model.start()
        defer { model.stop() }

        model.installClamshellHelper()
        for _ in 0..<80 where model.errorMessage == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNotNil(model.errorMessage)
        backend.approveHealthy()
        for _ in 0..<80 where !guide.state.isReady {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(model.errorMessage)

        guide.dismiss()
        backend.resetToNotInstalled()
        model.installClamshellHelper()
        for _ in 0..<80 where model.errorMessage == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        model.errorMessage = "显示器通信失败"
        backend.approveHealthy()
        for _ in 0..<80 where !guide.state.isReady {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(model.errorMessage, "显示器通信失败")
    }

    @MainActor
    func testGuideDismissDuringUnresponsiveOrRecoveringCancelsPollingWithoutLeak() async throws {
        for health in [ClamshellHelperRuntimeHealth.unresponsive, .recovering(message: "恢复仍在重试")] {
            var checkCount = 0
            var readyCallbackCount = 0
            let controller = ClamshellAuthGuideController(
                checkStatus: {
                    checkCount += 1
                    return ClamshellAuthGuideCheckResult(
                        registrationStatus: .ready,
                        runtimeHealth: health,
                        diagnosticMessage: "等待中"
                    )
                },
                openSystemSettings: {},
                onReadyDetected: { readyCallbackCount += 1 },
                pollInterval: .milliseconds(25),
                readyAutoDismissDelay: .milliseconds(50),
                repositionDelay: .milliseconds(500),
                enablesPanelWindow: false
            )

            controller.present(
                initialStatus: .ready,
                initialRuntimeHealth: health,
                diagnosticMessage: "等待中",
                bundlePath: "/Applications/DeckBar.app"
            )
            XCTAssertTrue(controller.hasActivePollingTask)
            for _ in 0..<40 where checkCount == 0 {
                try await Task.sleep(for: .milliseconds(15))
            }
            XCTAssertGreaterThanOrEqual(checkCount, 1)
            XCTAssertFalse(controller.state.isReady)

            controller.dismiss()
            let countAtDismiss = checkCount
            try await Task.sleep(for: .milliseconds(90))
            XCTAssertEqual(checkCount, countAtDismiss)
            XCTAssertEqual(readyCallbackCount, 0)
            XCTAssertFalse(controller.hasActivePollingTask)
            XCTAssertFalse(controller.hasActiveAutoDismissTask)
        }
    }

    @MainActor
    func testGuideWithRealPowerHelperStaysPendingWhenDisarmFailsIntoRecoveryThenBecomesReady() async throws {
        final class SimulatedDisarmGate: @unchecked Sendable {
            private let lock = NSLock()
            private var failDisarm = true
            private var sleepDisabled = false

            func setFailDisarm(_ value: Bool) {
                lock.withLock { failDisarm = value }
            }

            func isSleepDisabled() -> Bool {
                lock.withLock { sleepDisabled }
            }

            func applyPmset(_ command: PmsetCommand) throws {
                try lock.withLock {
                    if command.arguments == PmsetCommandPolicy.armArguments {
                        sleepDisabled = true
                    } else if command.arguments == PmsetCommandPolicy.disarmArguments {
                        if failDisarm {
                            throw DeckBarPowerHelperError.pmsetFailed(terminationStatus: 1)
                        }
                        sleepDisabled = false
                    }
                }
            }
        }

        final class RealPowerHelperBridge: ClamshellBackend, @unchecked Sendable {
            let gate = SimulatedDisarmGate()
            let helper: DeckBarPowerHelper

            init() {
                let gate = self.gate
                self.helper = DeckBarPowerHelper(
                    pmsetRunner: { command in
                        try gate.applyPmset(command)
                    },
                    pmsetOutputRunner: { _ in
                        "System-wide power settings:\n SleepDisabled\t\t\(gate.isSleepDisabled() ? 1 : 0)\n"
                    },
                    recoveryRetryIntervalSeconds: 0.05
                )
            }

            func helperStatus() -> ClamshellHelperStatus { .ready }

            func helperRuntimeStatus() async -> ClamshellHelperRuntimeStatus? {
                await withCheckedContinuation { continuation in
                    helper.queryStatus { raw in
                        let isSleepDisabled = (raw["disableSleepEnabled"] as? NSNumber)?.boolValue ?? false
                        let recoveryPending = (raw["recoveryPending"] as? NSNumber)?.boolValue ?? false
                        let recoveryErrorMessage = raw["recoveryError"] as? String
                        continuation.resume(returning: ClamshellHelperRuntimeStatus(
                            isSleepDisabled: isSleepDisabled,
                            recoveryPending: recoveryPending,
                            recoveryErrorMessage: recoveryErrorMessage
                        ))
                    }
                }
            }

            func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?) {
                await withCheckedContinuation { continuation in
                    helper.setDisableSleep(enabled, leaseSeconds: leaseSeconds) { success, message in
                        continuation.resume(returning: (success, message))
                    }
                }
            }

            func disarmSafely() async -> Bool { false }
        }

        let bridge = RealPowerHelperBridge()
        let armed = await bridge.setDisableSleep(true, leaseSeconds: 30)
        XCTAssertTrue(armed.success)

        let safeSnapshot = SystemSnapshot(
            timestamp: Date(),
            cpuTotal: 0.2,
            cpuPerformanceCores: nil,
            cpuEfficiencyCores: nil,
            memoryUsedBytes: 4,
            memoryTotalBytes: 8,
            memoryPressure: .normal,
            diskFreeBytes: 0,
            diskReadBytesPerSec: 0,
            diskWriteBytesPerSec: 0,
            cpuTempCelsius: 42,
            fanRpm: [],
            systemPowerWatts: nil,
            netDownBytesPerSec: 0,
            netUpBytesPerSec: 0
        )
        let quotaHub = AgentQuotaHub(providers: [])
        let coordinator = DeckBarCoordinator(
            displayBackend: MockDisplayBackend(displays: []),
            telemetryBackend: MockTelemetryBackend(snapshot: safeSnapshot),
            powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
            clamshellBackend: bridge,
            agentQuotaHub: quotaHub
        )
        let model = DeckBarAppModel(
            coordinator: coordinator,
            agentQuotaHub: quotaHub,
            quotaNotifier: UITestQuotaNotifier(),
            openLoginItemsSettingsHandler: {}
        )
        let guide = model.makeClamshellGuideController(
            pollInterval: .milliseconds(25),
            readyAutoDismissDelay: .milliseconds(150),
            repositionDelay: .milliseconds(500),
            enablesPanelWindow: false
        )
        model.setClamshellGuidePresenter(guide)
        model.start()
        defer {
            guide.dismiss()
            model.stop()
        }

        guide.present(initialStatus: .needsApproval, diagnosticMessage: nil, bundlePath: "/Applications/DeckBar.app")

        for _ in 0..<80 where guide.state.status != .ready {
            try await Task.sleep(for: .milliseconds(10))
        }
        let runtimeAfterFail = await bridge.helperRuntimeStatus()
        XCTAssertEqual(runtimeAfterFail?.recoveryPending, true)
        if case .recovering = guide.state.runtimeHealth {
        } else {
            XCTFail("Expected .recovering runtimeHealth, got \(guide.state.runtimeHealth)")
        }
        XCTAssertFalse(guide.state.isReady)
        XCTAssertTrue(guide.hasActivePollingTask)
        XCTAssertFalse(guide.hasActiveAutoDismissTask)
        let errorState = await coordinator.state
        XCTAssertNotNil(errorState.clamshellError)

        try await Task.sleep(for: .milliseconds(250))
        XCTAssertTrue(guide.state.isPresented)
        XCTAssertFalse(guide.state.isReady)

        bridge.gate.setFailDisarm(false)
        for _ in 0..<120 where !guide.state.isReady {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(guide.state.isReady)
        XCTAssertEqual(guide.state.runtimeHealth, .healthy)
        XCTAssertFalse(guide.hasActivePollingTask)
        XCTAssertTrue(guide.hasActiveAutoDismissTask)
        let clearedState = await coordinator.state
        XCTAssertNil(clearedState.clamshellError)

        for _ in 0..<80 where guide.state.isPresented {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(guide.state.isPresented)
    }

    @MainActor
    func testGuideControllerRepositionsOnDelayedSettingsMovementReopenAndRespectsManualDrag() async throws {
        _ = NSApplication.shared
        let screenRect = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1024, height: 680)
        let visible = ClamshellGuideRect(
            x: Double(screenRect.origin.x),
            y: Double(screenRect.origin.y),
            width: min(1024, Double(screenRect.width)),
            height: min(680, Double(screenRect.height))
        )
        let settingsY = visible.minY + 40
        let settingsHeight = max(240, visible.height - 80)
        let sideWidth = min(560, visible.width - 420)
        let reopenX = visible.minX + 380
        let reopenWidth = max(360, visible.maxX - 24 - reopenX)
        var settingsWindow: ClamshellGuideRect? = nil
        let rightSideSettings = ClamshellGuideRect(x: visible.maxX - 20 - sideWidth, y: settingsY, width: sideWidth, height: settingsHeight)
        let leftSideSettings = ClamshellGuideRect(x: visible.minX + 20, y: settingsY, width: sideWidth, height: settingsHeight)
        let offScreenSettings = ClamshellGuideRect(x: visible.minX - 210, y: settingsY, width: visible.width + 210, height: settingsHeight)
        let reopenSettingsFrame = ClamshellGuideRect(x: reopenX, y: settingsY, width: reopenWidth, height: settingsHeight)

        let controller = ClamshellAuthGuideController(
            checkStatus: {
                ClamshellAuthGuideCheckResult(
                    registrationStatus: .needsApproval,
                    runtimeHealth: .notApplicable
                )
            },
            openSystemSettings: {},
            onReadyDetected: {},
            pollInterval: .milliseconds(40),
            readyAutoDismissDelay: .milliseconds(100),
            repositionDelay: .milliseconds(30),
            enablesPanelWindow: true,
            settingsWindowFrameProvider: { settingsWindow },
            visibleScreenFrameProvider: { _ in visible }
        )
        defer { controller.dismiss() }

        controller.present(initialStatus: .needsApproval, diagnosticMessage: nil, bundlePath: "/Applications/DeckBar.app")
        let initialFrame = try XCTUnwrap(controller.currentPanelFrame)
        XCTAssertEqual(initialFrame.maxX, visible.maxX - 16, accuracy: 0.5)
        XCTAssertTrue(initialFrame.intersects(ClamshellGuideWindowLayout.settingsActionZone(for: rightSideSettings)))

        try await Task.sleep(for: .milliseconds(55))
        settingsWindow = rightSideSettings
        for _ in 0..<40 {
            if let frame = controller.currentPanelFrame,
               !frame.intersects(ClamshellGuideWindowLayout.settingsActionZone(for: rightSideSettings)) {
                break
            }
            try await Task.sleep(for: .milliseconds(15))
        }
        let avoidedRight = try XCTUnwrap(controller.currentPanelFrame)
        XCTAssertFalse(avoidedRight.intersects(ClamshellGuideWindowLayout.settingsActionZone(for: rightSideSettings)))

        settingsWindow = leftSideSettings
        for _ in 0..<40 {
            if let frame = controller.currentPanelFrame,
               !frame.intersects(ClamshellGuideWindowLayout.settingsActionZone(for: leftSideSettings)),
               frame.minX > leftSideSettings.maxX {
                break
            }
            try await Task.sleep(for: .milliseconds(15))
        }
        let avoidedLeft = try XCTUnwrap(controller.currentPanelFrame)
        XCTAssertFalse(avoidedLeft.intersects(ClamshellGuideWindowLayout.settingsActionZone(for: leftSideSettings)))
        XCTAssertGreaterThanOrEqual(avoidedLeft.minX, leftSideSettings.maxX + 13.5)

        settingsWindow = reopenSettingsFrame
        controller.reopenSettings()
        let afterReopen = try XCTUnwrap(controller.currentPanelFrame)
        XCTAssertFalse(afterReopen.intersects(ClamshellGuideWindowLayout.settingsActionZone(for: reopenSettingsFrame)))

        controller.windowDidMove(Notification(name: NSWindow.didMoveNotification))
        let draggedFrame = try XCTUnwrap(controller.currentPanelFrame)
        settingsWindow = leftSideSettings
        controller.reopenSettings()
        try await Task.sleep(for: .milliseconds(120))
        let afterDragReopen = try XCTUnwrap(controller.currentPanelFrame)
        XCTAssertEqual(afterDragReopen.x, draggedFrame.x, accuracy: 0.5)
        XCTAssertEqual(afterDragReopen.y, draggedFrame.y, accuracy: 0.5)

        controller.dismiss()
        XCTAssertFalse(controller.hasActivePollingTask)
        XCTAssertFalse(controller.hasActiveRepositionTask)
        XCTAssertFalse(controller.hasActiveAutoDismissTask)

        settingsWindow = offScreenSettings
        controller.present(initialStatus: .needsApproval, diagnosticMessage: nil, bundlePath: "/Applications/DeckBar.app")
        XCTAssertEqual(controller.presentationMode, .compactRail)
        XCTAssertFalse(controller.isRailCollapsible)
        let railFrame = try XCTUnwrap(controller.currentPanelFrame)
        XCTAssertEqual(railFrame.width, ClamshellGuideWindowLayout.compactRailWidth, accuracy: 0.5)

        controller.toggleRailExpanded()
        XCTAssertEqual(controller.presentationMode, .full)
        XCTAssertTrue(controller.isRailCollapsible)
        let expandedFrame = try XCTUnwrap(controller.currentPanelFrame)
        XCTAssertEqual(expandedFrame.width, ClamshellAuthGuideView.panelWidth, accuracy: 0.5)

        controller.toggleRailExpanded()
        XCTAssertEqual(controller.presentationMode, .compactRail)
        XCTAssertFalse(controller.isRailCollapsible)

        settingsWindow = rightSideSettings
        for _ in 0..<40 where controller.presentationMode != .full {
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertEqual(controller.presentationMode, .full)
        XCTAssertFalse(controller.isRailCollapsible)

        controller.dismiss()
        XCTAssertFalse(controller.hasActivePollingTask)
        XCTAssertFalse(controller.hasActiveRepositionTask)
        XCTAssertFalse(controller.hasActiveAutoDismissTask)
    }

    @MainActor
    func testAppModelPowerScheduleRenewsOnceWhenSafeAndNeverRenewsWhenOverheated() async throws {
        final class ScheduleClock: DeckBarCore.Clock, @unchecked Sendable {
            private let lock = NSLock()
            private var current: Date
            init(_ start: Date) { current = start }
            func now() -> Date { lock.withLock { current } }
            func set(_ date: Date) { lock.withLock { current = date } }
        }

        actor ScheduleClamshellBackend: ClamshellBackend {
            var armed = false
            var dropDisarm = false
            private(set) var renewals = 0
            private(set) var writes: [Bool] = []

            func setDropDisarm(_ value: Bool) { dropDisarm = value }
            func resetCounters() { renewals = 0; writes.removeAll() }
            nonisolated func helperStatus() -> ClamshellHelperStatus { .ready }
            func helperRuntimeStatus() async -> ClamshellHelperRuntimeStatus? {
                ClamshellHelperRuntimeStatus(isSleepDisabled: armed, recoveryPending: false)
            }
            func heartbeatClamshellLease(leaseSeconds: Int) async -> Bool {
                renewals += 1
                return armed
            }
            func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?) {
                writes.append(enabled)
                if !enabled && dropDisarm {
                    return (false, "模拟撤销请求未送达")
                }
                armed = enabled
                return (true, nil)
            }
            func disarmSafely() async -> Bool { false }
        }

        func makeSample(temp: Double, date: Date) -> SystemSnapshot {
            SystemSnapshot(
                timestamp: date,
                cpuTotal: 0.2,
                cpuPerformanceCores: nil,
                cpuEfficiencyCores: nil,
                memoryUsedBytes: 4,
                memoryTotalBytes: 8,
                memoryPressure: .normal,
                diskFreeBytes: 0,
                diskReadBytesPerSec: 0,
                diskWriteBytesPerSec: 0,
                cpuTempCelsius: temp,
                fanRpm: [],
                systemPowerWatts: nil,
                netDownBytesPerSec: 0,
                netUpBytesPerSec: 0
            )
        }

        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let clock = ScheduleClock(t0)
        let backend = ScheduleClamshellBackend()
        let telemetry = MockTelemetryBackend(snapshot: makeSample(temp: 42, date: t0))
        let quotaHub = AgentQuotaHub(providers: [])
        let coordinator = DeckBarCoordinator(
            displayBackend: MockDisplayBackend(displays: []),
            telemetryBackend: telemetry,
            powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
            clock: clock,
            clamshellBackend: backend,
            agentQuotaHub: quotaHub
        )
        let manualModel = DeckBarAppModel(
            coordinator: coordinator,
            agentQuotaHub: quotaHub,
            quotaNotifier: UITestQuotaNotifier(),
            openLoginItemsSettingsHandler: {},
            powerScheduleInterval: .seconds(60)
        )
        manualModel.start()
        defer { manualModel.stop() }

        await coordinator.refreshTelemetry()
        await backend.resetCounters()
        await coordinator.setClamshellEnabled(true)
        await manualModel.publishState()
        for _ in 0..<100 {
            if await backend.renewals >= 1 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        await manualModel.publishState()

        for step in 1...3 {
            clock.set(t0.addingTimeInterval(Double(step) * 10))
            await telemetry.setSnapshot(makeSample(temp: 42, date: clock.now()))
            await coordinator.refreshTelemetry()
            let renewalsBefore = await backend.renewals
            await manualModel.performPowerScheduleTick()
            let renewalsAfter = await backend.renewals
            XCTAssertEqual(renewalsAfter - renewalsBefore, 1)
        }

        for shift in [0.0, -120.0] {
            for drop in [false, true] {
                let wasActive = manualModel.clamshellRequested || manualModel.clamshellArmed
                await backend.setDropDisarm(false)
                await coordinator.refreshTelemetry()
                clock.set(t0.addingTimeInterval(40))
                await telemetry.setSnapshot(makeSample(temp: 42, date: clock.now()))
                await coordinator.refreshTelemetry()
                await backend.resetCounters()
                await coordinator.setClamshellEnabled(true)
                await manualModel.publishState()
                if !wasActive {
                    for _ in 0..<100 {
                        if await backend.renewals >= 1 { break }
                        try await Task.sleep(for: .milliseconds(5))
                    }
                    await manualModel.publishState()
                }
                await backend.setDropDisarm(drop)
                await backend.resetCounters()

                for tick in 1...3 {
                    clock.set(t0.addingTimeInterval(40 + shift + Double(tick) * 10))
                    await telemetry.setSnapshot(makeSample(temp: 95, date: clock.now()))
                    await coordinator.refreshTelemetry()
                    await manualModel.performPowerScheduleTick()
                }
                let renewals = await backend.renewals
                let writes = await backend.writes
                XCTAssertEqual(renewals, 0, "Expected zero renewals for shift=\(shift) drop=\(drop)")
                XCTAssertFalse(writes.isEmpty)
                XCTAssertTrue(writes.allSatisfy { !$0 })
            }
        }

        manualModel.stop()

        let liveModel = DeckBarAppModel(
            coordinator: coordinator,
            agentQuotaHub: quotaHub,
            quotaNotifier: UITestQuotaNotifier(),
            openLoginItemsSettingsHandler: {},
            powerScheduleInterval: .milliseconds(35)
        )
        liveModel.start()
        defer { liveModel.stop() }

        await backend.setDropDisarm(false)
        clock.set(t0.addingTimeInterval(100))
        await telemetry.setSnapshot(makeSample(temp: 42, date: clock.now()))
        await coordinator.refreshTelemetry()
        await coordinator.setClamshellEnabled(true)
        await liveModel.publishState()
        await backend.resetCounters()
        for _ in 0..<40 {
            if await backend.renewals >= 2 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let liveSafeRenewals = await backend.renewals
        XCTAssertGreaterThanOrEqual(liveSafeRenewals, 2)

        await backend.setDropDisarm(true)
        clock.set(t0.addingTimeInterval(110))
        await telemetry.setSnapshot(makeSample(temp: 95, date: clock.now()))
        await coordinator.refreshTelemetry()
        _ = await coordinator.evaluatePowerSafety()
        await backend.resetCounters()
        for _ in 0..<25 {
            if await !backend.writes.isEmpty { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(100))
        let liveOverheatRenewals = await backend.renewals
        let liveOverheatWrites = await backend.writes
        XCTAssertEqual(liveOverheatRenewals, 0)
        XCTAssertFalse(liveOverheatWrites.isEmpty)
        XCTAssertTrue(liveOverheatWrites.allSatisfy { !$0 })
    }

    @MainActor
    func testErrorToastAndPopoverWithClamshellErrorRenderOpaqueAndUnclipped() async throws {
        _ = NSApplication.shared
        let longError = DeckBarErrorFormatter.clamshellInstallFailureMessage(
            for: NSError(domain: NSPOSIXErrorDomain, code: 1, userInfo: nil)
        )
        let toastWidth = DeckBarTheme.windowWidth - DeckBarTheme.outerPadding * 2

        let builtInDisplay = DisplayItem(
            id: DisplayID(1),
            name: "Built-in Display",
            isBuiltIn: true,
            isOnline: true,
            controlMode: .appleNative,
            brightness: NormalizedLevel(0.3),
            volume: nil
        )
        let externalDisplay = DisplayItem(
            id: DisplayID(2),
            name: "T2755U",
            isBuiltIn: false,
            isOnline: true,
            controlMode: .softwareDimming,
            brightness: NormalizedLevel(1.0),
            volume: nil
        )

        func bitmapRegionStats(
            bitmap: NSBitmapImageRep,
            viewSize: CGSize,
            rect: CGRect
        ) -> (centerAlpha: CGFloat, lightPixelCount: Int, nonEmptyPixelCount: Int) {
            let scaleX = CGFloat(bitmap.pixelsWide) / max(1, viewSize.width)
            let scaleY = CGFloat(bitmap.pixelsHigh) / max(1, viewSize.height)
            let minX = max(0, min(bitmap.pixelsWide - 1, Int(floor(rect.minX * scaleX))))
            let maxX = max(minX + 1, min(bitmap.pixelsWide, Int(ceil(rect.maxX * scaleX))))
            let minY = max(0, min(bitmap.pixelsHigh - 1, Int(floor(rect.minY * scaleY))))
            let maxY = max(minY + 1, min(bitmap.pixelsHigh, Int(ceil(rect.maxY * scaleY))))
            let centerX = min(bitmap.pixelsWide - 1, max(0, Int(((rect.minX + rect.maxX) * 0.5) * scaleX)))
            let centerY = min(bitmap.pixelsHigh - 1, max(0, Int(((rect.minY + rect.maxY) * 0.5) * scaleY)))
            let centerAlpha = bitmap.colorAt(x: centerX, y: centerY)?.alphaComponent ?? 0
            var lightPixels = 0
            var nonEmptyPixels = 0
            for y in minY..<maxY {
                for x in minX..<maxX {
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    if color.alphaComponent > 0.1 { nonEmptyPixels += 1 }
                    let luminance = 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
                    if luminance > 0.50 { lightPixels += 1 }
                }
            }
            return (centerAlpha, lightPixels, nonEmptyPixels)
        }

        for (appearanceName, scheme) in [(NSAppearance.Name.darkAqua, ColorScheme.dark), (.aqua, .light)] {
            var standaloneFrames: [PopoverLayoutFrameRegion: CGRect] = [:]
            let toast = ErrorToast(message: longError, dismiss: {})
                .coordinateSpace(name: PopoverCoordinateSpace.name)
                .environment(\.reportPopoverLayoutFrames, true)
                .environment(\.colorScheme, scheme)
                .onPreferenceChange(PopoverLayoutFramesKey.self) { standaloneFrames = $0 }
                .frame(width: toastWidth)
            let toastHosting = NSHostingView(rootView: toast)
            toastHosting.appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
            toastHosting.frame = NSRect(x: 0, y: 0, width: toastWidth, height: 1)
            toastHosting.layoutSubtreeIfNeeded()
            let toastSize = toastHosting.fittingSize
            XCTAssertLessThanOrEqual(toastSize.width, toastWidth + 0.5)
            XCTAssertGreaterThanOrEqual(toastSize.height, 64)
            toastHosting.frame = NSRect(x: 0, y: 0, width: toastWidth, height: toastSize.height)
            for _ in 0..<10 {
                toastHosting.layoutSubtreeIfNeeded()
                if standaloneFrames[.errorToastText] != nil { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            let standaloneTextHeight = try XCTUnwrap(standaloneFrames[.errorToastText]?.height)
            let toastBitmap = try XCTUnwrap(toastHosting.bitmapImageRepForCachingDisplay(in: toastHosting.bounds))
            toastHosting.cacheDisplay(in: toastHosting.bounds, to: toastBitmap)
            let centerPixel = try XCTUnwrap(toastBitmap.colorAt(x: toastBitmap.pixelsWide / 2, y: toastBitmap.pixelsHigh / 2))
            XCTAssertEqual(centerPixel.alphaComponent, 1.0, accuracy: 0.02, "ErrorToast surface must be opaque")

            let scenarios: [(DeckBarQuickPanelKind, [DisplayItem])] = [
                (.clamshell, [externalDisplay, builtInDisplay]),
                (.none, [builtInDisplay, externalDisplay])
            ]
            for (quickPanel, displays) in scenarios {
                let quotaHub = AgentQuotaHub(providers: [])
                let coordinator = DeckBarCoordinator(
                    displayBackend: MockDisplayBackend(displays: displays),
                    telemetryBackend: MockTelemetryBackend(snapshot: uiTestTelemetry),
                    powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
                    agentQuotaHub: quotaHub
                )
                await coordinator.seedDisplays(displays)
                let model = DeckBarAppModel(
                    coordinator: coordinator,
                    agentQuotaHub: quotaHub,
                    quotaNotifier: UITestQuotaNotifier(),
                    licenseController: MacLicenseController(
                        store: LicenseKeyFileStore(
                            fileURL: FileManager.default.temporaryDirectory
                                .appendingPathComponent("DeckBarUITest-\(UUID().uuidString)/license.key")
                        ),
                        isGateEnforced: false
                    )
                )
                model.start()
                defer { model.stop() }
                model.setPopoverVisible(true)
                await model.publishState()
                model.errorMessage = longError

                var preferredHeight: CGFloat = 0
                var frames: [PopoverLayoutFrameRegion: CGRect] = [:]
                let popover = DeckBarPopoverView(
                    model: model,
                    initialSurface: .main,
                    initialTab: .display,
                    initialQuickPanel: quickPanel
                ) { preferredHeight = $0 }
                .environment(\.reportPopoverLayoutFrames, true)
                .environment(\.colorScheme, scheme)
                .onPreferenceChange(PopoverLayoutFramesKey.self) { frames = $0 }
                let popoverHosting = NSHostingView(rootView: popover)
                let window = NSWindow(
                    contentRect: NSRect(x: 0, y: 0, width: DeckBarTheme.windowWidth, height: DeckBarTheme.maximumWindowHeight),
                    styleMask: [.borderless],
                    backing: .buffered,
                    defer: false
                )
                window.isReleasedWhenClosed = false
                window.appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
                window.contentView = popoverHosting
                defer { window.close() }
                for _ in 0..<30 {
                    popoverHosting.layoutSubtreeIfNeeded()
                    if abs(popoverHosting.fittingSize.height - preferredHeight) <= 0.5,
                       frames[.tabContent] != nil,
                       frames[.errorToast] != nil,
                       frames[.errorToastText] != nil,
                       frames[.errorToastDismissButton] != nil {
                        break
                    }
                    try await Task.sleep(for: .milliseconds(20))
                }
                XCTAssertTrue(model.isPopoverOpen)
                XCTAssertEqual(model.displays.cards.count, 2)
                XCTAssertEqual(popoverHosting.fittingSize.width, DeckBarTheme.windowWidth, accuracy: 0.5)
                XCTAssertEqual(popoverHosting.fittingSize.height, preferredHeight, accuracy: 0.5)
                XCTAssertLessThanOrEqual(popoverHosting.fittingSize.height, DeckBarTheme.maximumWindowHeight)

                let tabRect = try XCTUnwrap(frames[.tabContent])
                let toastRect = try XCTUnwrap(frames[.errorToast])
                let textRect = try XCTUnwrap(frames[.errorToastText])
                let dismissRect = try XCTUnwrap(frames[.errorToastDismissButton])

                XCTAssertGreaterThan(tabRect.height, 60)
                XCTAssertLessThanOrEqual(tabRect.maxY, toastRect.minY + 0.5)
                XCTAssertGreaterThanOrEqual(dismissRect.width, 22)
                XCTAssertGreaterThanOrEqual(dismissRect.height, 22)
                XCTAssertLessThanOrEqual(dismissRect.maxX, toastRect.maxX + 0.5)
                XCTAssertGreaterThanOrEqual(dismissRect.minX, toastRect.minX - 0.5)
                XCTAssertLessThanOrEqual(textRect.maxX, dismissRect.minX + 0.5)
                XCTAssertGreaterThanOrEqual(textRect.height, standaloneTextHeight - 0.5)

                if let pillRect = frames[.builtInDisplayPill] {
                    let visiblePill = pillRect.intersection(tabRect)
                    if quickPanel == .none {
                        XCTAssertFalse(visiblePill.isNull)
                        XCTAssertGreaterThan(visiblePill.height, 8)
                    }
                    if !visiblePill.isNull && visiblePill.width > 0 && visiblePill.height > 0 {
                        XCTAssertFalse(visiblePill.intersects(toastRect))
                        XCTAssertFalse(visiblePill.intersects(dismissRect))
                    }
                } else if quickPanel == .none {
                    XCTFail("Expected builtInDisplayPill frame when built-in display is first and quick panel is collapsed")
                }

                window.setContentSize(NSSize(width: DeckBarTheme.windowWidth, height: preferredHeight))
                popoverHosting.frame = NSRect(x: 0, y: 0, width: DeckBarTheme.windowWidth, height: preferredHeight)
                popoverHosting.layoutSubtreeIfNeeded()
                let popoverBitmap = try XCTUnwrap(popoverHosting.bitmapImageRepForCachingDisplay(in: popoverHosting.bounds))
                popoverHosting.cacheDisplay(in: popoverHosting.bounds, to: popoverBitmap)

                let toastStats = bitmapRegionStats(bitmap: popoverBitmap, viewSize: popoverHosting.bounds.size, rect: toastRect)
                XCTAssertEqual(toastStats.centerAlpha, 1.0, accuracy: 0.02)

                let bottomLineRect = CGRect(
                    x: textRect.minX,
                    y: max(textRect.minY, textRect.maxY - 18),
                    width: textRect.width,
                    height: min(18, textRect.height)
                )
                let bottomLineStats = bitmapRegionStats(bitmap: popoverBitmap, viewSize: popoverHosting.bounds.size, rect: bottomLineRect)
                XCTAssertGreaterThan(bottomLineStats.lightPixelCount, 12, "Expected visible text pixels on bottom line of ErrorToast")

                let tabStats = bitmapRegionStats(bitmap: popoverBitmap, viewSize: popoverHosting.bounds.size, rect: tabRect)
                XCTAssertGreaterThan(tabStats.nonEmptyPixelCount, 100, "Expected rendered display card pixels inside tabContent")
            }
        }
    }

    @MainActor
    func testGuideViewPendingWithBlockerAndReadyFitAndRenderPixels() async throws {
        _ = NSApplication.shared
        let states: [ClamshellAuthGuideState] = [
            ClamshellAuthGuideState(
                status: .notInstalled,
                diagnosticMessage: "系统未允许注册合盖运行助手。",
                locationBlockerMessage: ClamshellGuideDiagnostics.installLocationBlocker(bundlePath: "/Users/alice/Downloads/DeckBar.app")
            ),
            ClamshellAuthGuideState(
                status: .ready,
                runtimeHealth: .unresponsive,
                diagnosticMessage: DeckBarErrorFormatter.clamshellApprovedUnresponsiveMessage
            ),
            ClamshellAuthGuideState(
                status: .ready,
                runtimeHealth: .recovering(message: "恢复仍在重试"),
                diagnosticMessage: "恢复仍在重试"
            ),
            ClamshellAuthGuideState(status: .ready, runtimeHealth: .healthy)
        ]

        let cases: [(ClamshellAuthGuideState, CGFloat, CGFloat?, ClamshellGuidePresentationMode, Bool)] = [
            (states[0], ClamshellAuthGuideView.panelWidth, nil, .full, false),
            (states[0], ClamshellAuthGuideView.panelWidth, nil, .full, true),
            (states[0], 264, nil, .full, false),
            (states[0], 240, nil, .full, false),
            (states[0], 224, nil, .full, false),
            (states[0], 224, 340, .full, false),
            (states[0], 180, nil, .full, false),
            (states[0], CGFloat(ClamshellGuideWindowLayout.compactRailWidth), nil, .compactRail, false),
            (states[1], ClamshellAuthGuideView.panelWidth, nil, .full, false),
            (states[1], 264, nil, .full, false),
            (states[1], 224, nil, .full, false),
            (states[1], 180, nil, .full, false),
            (states[1], CGFloat(ClamshellGuideWindowLayout.compactRailWidth), nil, .compactRail, false),
            (states[2], ClamshellAuthGuideView.panelWidth, nil, .full, false),
            (states[2], 264, nil, .full, false),
            (states[2], 224, nil, .full, false),
            (states[2], 180, nil, .full, false),
            (states[2], CGFloat(ClamshellGuideWindowLayout.compactRailWidth), nil, .compactRail, false),
            (states[3], ClamshellAuthGuideView.panelWidth, nil, .full, false),
            (states[3], 224, nil, .full, false),
            (states[3], 180, nil, .full, false),
            (states[3], CGFloat(ClamshellGuideWindowLayout.compactRailWidth), nil, .compactRail, false)
        ]

        for (guideState, width, maxHeight, mode, collapsible) in cases {
            var reportedFrames: [ClamshellGuideLayoutFrameRegion: CGRect] = [:]
            let view = ClamshellAuthGuideView(
                state: guideState,
                panelWidth: width,
                maxPanelHeight: maxHeight,
                presentationMode: mode,
                canCollapseToRail: collapsible,
                onOpenSettings: {},
                onRetry: {},
                onDismiss: {},
                onToggleRailExpanded: {}
            )
            .environment(\.reportGuideLayoutFrames, true)
            .environment(\.colorScheme, .dark)
            .onPreferenceChange(ClamshellGuideLayoutFramesKey.self) { reportedFrames = $0 }
            let hosting = NSHostingView(rootView: view)
            hosting.appearance = try XCTUnwrap(NSAppearance(named: .darkAqua))
            hosting.frame = NSRect(x: 0, y: 0, width: width, height: maxHeight ?? 1)
            hosting.layoutSubtreeIfNeeded()
            let size = hosting.fittingSize
            XCTAssertEqual(size.width, width, accuracy: 0.5)
            let minExpectedHeight: CGFloat = mode == .compactRail ? 120 : 140
            if let maxHeight {
                XCTAssertEqual(size.height, maxHeight, accuracy: 0.5)
            } else {
                XCTAssertGreaterThanOrEqual(size.height, minExpectedHeight)
            }
            let renderedHeight = maxHeight ?? size.height
            hosting.frame = NSRect(x: 0, y: 0, width: size.width, height: renderedHeight)
            for _ in 0..<10 {
                hosting.layoutSubtreeIfNeeded()
                if !reportedFrames.isEmpty { break }
                try await Task.sleep(for: .milliseconds(10))
            }

            let expectedRegions: [ClamshellGuideLayoutFrameRegion]
            if mode == .compactRail {
                if guideState.isReady {
                    expectedRegions = [.expandButton, .dismissButton]
                } else if guideState.isApprovedAwaitingRuntime {
                    expectedRegions = [.expandButton, .retryButton, .dismissButton]
                } else {
                    expectedRegions = [.expandButton, .openSettingsButton, .retryButton, .dismissButton]
                }
            } else {
                var regions: [ClamshellGuideLayoutFrameRegion]
                if guideState.isReady {
                    regions = [.dismissButton]
                } else if guideState.isApprovedAwaitingRuntime {
                    regions = [.retryButton, .dismissButton]
                } else {
                    regions = [.openSettingsButton, .retryButton, .dismissButton]
                }
                if collapsible {
                    regions.append(.collapseButton)
                }
                expectedRegions = regions
            }

            let bounds = CGRect(x: 0, y: 0, width: size.width, height: renderedHeight)
            for region in expectedRegions {
                let rect = try XCTUnwrap(reportedFrames[region], "Missing \(region) for mode=\(mode) width=\(width)")
                XCTAssertGreaterThanOrEqual(rect.width, 22, "Too narrow \(region) rect=\(rect)")
                XCTAssertGreaterThanOrEqual(rect.height, 22, "Too short \(region) rect=\(rect)")
                XCTAssertGreaterThanOrEqual(rect.minX, bounds.minX - 0.5)
                XCTAssertLessThanOrEqual(rect.maxX, bounds.maxX + 0.5)
                XCTAssertGreaterThanOrEqual(rect.minY, bounds.minY - 0.5)
                XCTAssertLessThanOrEqual(rect.maxY, bounds.maxY + 0.5)
            }
            for i in 0..<expectedRegions.count {
                for j in (i + 1)..<expectedRegions.count {
                    let a = try XCTUnwrap(reportedFrames[expectedRegions[i]])
                    let b = try XCTUnwrap(reportedFrames[expectedRegions[j]])
                    XCTAssertFalse(a.intersects(b), "Buttons overlap: \(expectedRegions[i])=\(a) \(expectedRegions[j])=\(b)")
                }
            }

            let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            let centerPixel = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2))
            XCTAssertGreaterThan(centerPixel.alphaComponent, 0.95)
            if mode == .full && (maxHeight != nil || width <= 240) {
                let actionBarStartY = max(0, bitmap.pixelsHigh - 84)
                var visibleActionPixels = 0
                for y in actionBarStartY..<bitmap.pixelsHigh {
                    for x in 12..<max(13, bitmap.pixelsWide - 12) {
                        if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) {
                            let luminance = 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent
                            if luminance > 0.20 {
                                visibleActionPixels += 1
                            }
                        }
                    }
                }
                XCTAssertGreaterThan(visibleActionPixels, 40, "Expected visible action bar controls for width=\(width) maxHeight=\(String(describing: maxHeight))")
            }
        }
    }
}
#endif
