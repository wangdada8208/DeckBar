import Foundation
import XCTest
@testable import DeckBarCore
@testable import DeckBarMacOS

final class DefaultLaunchAndSilentUpdateTests: XCTestCase, @unchecked Sendable {
    private let sha256A = String(repeating: "a", count: 64)

    func testPackagedAppEnvironmentDetection() {
        XCTAssertTrue(
            LaunchAtLoginPolicy.isPackagedAppEnvironment(
                bundlePath: "/Applications/DeckBar.app",
                bundleIdentifier: UpdateInstallPlanner.expectedBundleIdentifier,
                environment: [:]
            )
        )
        XCTAssertTrue(
            LaunchAtLoginPolicy.isPackagedAppEnvironment(
                bundlePath: "/Users/alice/Applications/DeckBar.app",
                bundleIdentifier: UpdateInstallPlanner.expectedBundleIdentifier,
                environment: [:]
            )
        )
        XCTAssertFalse(
            LaunchAtLoginPolicy.isPackagedAppEnvironment(
                bundlePath: "/Applications/DeckBar.app",
                bundleIdentifier: UpdateInstallPlanner.expectedBundleIdentifier,
                environment: ["XCTestConfigurationFilePath": "/tmp/test.xctestconfiguration"]
            )
        )
        XCTAssertFalse(
            LaunchAtLoginPolicy.isPackagedAppEnvironment(
                bundlePath: "/Applications/DeckBar.app",
                bundleIdentifier: UpdateInstallPlanner.expectedBundleIdentifier,
                environment: ["XCTestBundlePath": "/tmp/DeckBarCoreTests.xctest"]
            )
        )
        XCTAssertFalse(
            LaunchAtLoginPolicy.isPackagedAppEnvironment(
                bundlePath: "/Applications/DeckBar.app",
                bundleIdentifier: UpdateInstallPlanner.expectedBundleIdentifier,
                environment: ["XCTestSessionIdentifier": "session-1"]
            )
        )
        XCTAssertFalse(
            LaunchAtLoginPolicy.isPackagedAppEnvironment(
                bundlePath: "/Applications/DeckBar.app",
                bundleIdentifier: UpdateInstallPlanner.expectedBundleIdentifier,
                environment: ["DECKBAR_SOURCE_BUILD": "1"]
            )
        )
        XCTAssertFalse(
            LaunchAtLoginPolicy.isPackagedAppEnvironment(
                bundlePath: "/Users/alice/repo/.build/debug/DeckBar",
                bundleIdentifier: UpdateInstallPlanner.expectedBundleIdentifier,
                environment: [:]
            )
        )
        XCTAssertFalse(
            LaunchAtLoginPolicy.isPackagedAppEnvironment(
                bundlePath: "/Applications/DeckBar.app",
                bundleIdentifier: "com.apple.dt.xctest.tool",
                environment: [:]
            )
        )
        XCTAssertFalse(
            LaunchAtLoginPolicy.isPackagedAppEnvironment(
                bundlePath: "/Applications/DeckBar.app",
                bundleIdentifier: nil,
                environment: [:]
            )
        )
        XCTAssertFalse(
            LaunchAtLoginPolicy.isPackagedAppEnvironment(
                bundlePath: "/Volumes/DeckBar/DeckBar.app",
                bundleIdentifier: UpdateInstallPlanner.expectedBundleIdentifier,
                environment: [:]
            )
        )
    }

    func testFirstLaunchDecisionMatrix() {
        XCTAssertEqual(
            LaunchAtLoginPolicy.firstLaunchDecision(
                isPackagedAppEnvironment: false,
                defaultAlreadyApplied: false,
                hasCompletedOnboarding: false,
                isCurrentlyEnabled: false
            ),
            .skip
        )
        XCTAssertEqual(
            LaunchAtLoginPolicy.firstLaunchDecision(
                isPackagedAppEnvironment: false,
                defaultAlreadyApplied: false,
                hasCompletedOnboarding: true,
                isCurrentlyEnabled: false
            ),
            .skip
        )
        XCTAssertEqual(
            LaunchAtLoginPolicy.firstLaunchDecision(
                isPackagedAppEnvironment: true,
                defaultAlreadyApplied: true,
                hasCompletedOnboarding: false,
                isCurrentlyEnabled: false
            ),
            .skip
        )
        XCTAssertEqual(
            LaunchAtLoginPolicy.firstLaunchDecision(
                isPackagedAppEnvironment: true,
                defaultAlreadyApplied: false,
                hasCompletedOnboarding: true,
                isCurrentlyEnabled: false
            ),
            .markAppliedOnly
        )
        XCTAssertEqual(
            LaunchAtLoginPolicy.firstLaunchDecision(
                isPackagedAppEnvironment: true,
                defaultAlreadyApplied: false,
                hasCompletedOnboarding: false,
                isCurrentlyEnabled: true
            ),
            .markAppliedOnly
        )
        XCTAssertEqual(
            LaunchAtLoginPolicy.firstLaunchDecision(
                isPackagedAppEnvironment: true,
                defaultAlreadyApplied: false,
                hasCompletedOnboarding: false,
                isCurrentlyEnabled: false
            ),
            .registerAndMarkApplied
        )
    }

    func testDefaultUpdateCheckIntervalIs24Hours() {
        XCTAssertEqual(AppUpdateConfig.defaultCheckIntervalSeconds, 86_400)
        XCTAssertEqual(AppUpdateConfig.default.checkIntervalSeconds, 86_400)
    }

    func testSilentUpdateGuardStateRequiresAllThreeConditionsClear() {
        XCTAssertTrue(SilentUpdateGuardState().isSafeToInstallAndRestart)
        XCTAssertFalse(SilentUpdateGuardState(isPopoverOpen: true).isSafeToInstallAndRestart)
        XCTAssertFalse(SilentUpdateGuardState(isBuiltInBlackoutActive: true).isSafeToInstallAndRestart)
        XCTAssertFalse(SilentUpdateGuardState(isClamshellActive: true).isSafeToInstallAndRestart)
        XCTAssertFalse(
            SilentUpdateGuardState(
                isPopoverOpen: true,
                isBuiltInBlackoutActive: true,
                isClamshellActive: true
            ).isSafeToInstallAndRestart
        )
    }

    func testPerformAutomaticUpdateSilentlyInstallsWhenSafe() async {
        let recorder = SilentFinishRecorder()
        let fixture = makeFixture(version: "0.3.0", finishRecorder: recorder)

        let installed = await fixture.service.performAutomaticUpdate(isSafeToInstall: { true })

        XCTAssertTrue(installed)
        let zipDownloads = await fixture.network.zipDownloadCount
        let verifyCalls = await fixture.installer.verifyCallCount
        let scheduleCalls = await fixture.installer.scheduleCallCount
        let finishCount = await recorder.count
        let state = await fixture.service.state
        XCTAssertEqual(zipDownloads, 1)
        XCTAssertEqual(verifyCalls, 1)
        XCTAssertEqual(scheduleCalls, 1)
        XCTAssertEqual(finishCount, 1)
        XCTAssertEqual(state, .installing(version: SemanticVersion(major: 0, minor: 3, patch: 0)))
    }

    func testPerformAutomaticUpdateStagesAndDefersWhenUnsafeThenInstallsWhenSafe() async {
        let recorder = SilentFinishRecorder()
        let guardFlag = SafeFlag(false)
        let fixture = makeFixture(version: "0.3.0", finishRecorder: recorder)

        let installedWhileUnsafe = await fixture.service.performAutomaticUpdate {
            await guardFlag.value
        }

        XCTAssertFalse(installedWhileUnsafe)
        let hasPending = await fixture.service.hasPendingStagedUpdate
        let stateWhileDeferred = await fixture.service.state
        let scheduleBefore = await fixture.installer.scheduleCallCount
        let finishBefore = await recorder.count
        let downloadsBefore = await fixture.network.zipDownloadCount
        XCTAssertTrue(hasPending)
        guard case .readyToInstall(let stagedUpdate) = stateWhileDeferred else {
            XCTFail("Expected readyToInstall, got \(stateWhileDeferred)")
            return
        }
        XCTAssertEqual(stagedUpdate.version, SemanticVersion(major: 0, minor: 3, patch: 0))
        XCTAssertEqual(downloadsBefore, 1)
        XCTAssertEqual(scheduleBefore, 0)
        XCTAssertEqual(finishBefore, 0)

        let retryWhileUnsafe = await fixture.service.commitPendingSilentUpdateIfSafe {
            await guardFlag.value
        }
        XCTAssertFalse(retryWhileUnsafe)
        let scheduleStillZero = await fixture.installer.scheduleCallCount
        XCTAssertEqual(scheduleStillZero, 0)

        await guardFlag.set(true)
        let committed = await fixture.service.commitPendingSilentUpdateIfSafe {
            await guardFlag.value
        }
        XCTAssertTrue(committed)
        let downloadsAfter = await fixture.network.zipDownloadCount
        let scheduleAfter = await fixture.installer.scheduleCallCount
        let finishAfter = await recorder.count
        let pendingAfter = await fixture.service.hasPendingStagedUpdate
        let finalState = await fixture.service.state
        XCTAssertEqual(downloadsAfter, 1)
        XCTAssertEqual(scheduleAfter, 1)
        XCTAssertEqual(finishAfter, 1)
        XCTAssertFalse(pendingAfter)
        XCTAssertEqual(finalState, .installing(version: SemanticVersion(major: 0, minor: 3, patch: 0)))
    }

    func testPerformAutomaticUpdateBacksOffFailedVersionAcrossTicksAndRestartsUntilNewer() async {
        let clock = MutableTestClock(Date(timeIntervalSince1970: 1_000))
        let failureStore = InMemorySilentUpdateFailureStore()
        let recorder = SilentFinishRecorder()
        let fixture = makeFixture(
            version: "0.3.0",
            clock: clock,
            failureStore: failureStore,
            finishRecorder: recorder
        )
        await fixture.installer.setScheduleFailure(.installFailed("模拟安装失败"))

        let firstAttempt = await fixture.service.performAutomaticUpdate(isSafeToInstall: { true })
        XCTAssertFalse(firstAttempt)
        let failedVersion = await fixture.service.failedSilentInstallVersion
        XCTAssertEqual(failedVersion, SemanticVersion(major: 0, minor: 3, patch: 0))
        XCTAssertEqual(failureStore.loadFailedVersion(), SemanticVersion(major: 0, minor: 3, patch: 0))
        let stateAfterFailure = await fixture.service.state
        guard case .failed(let message) = stateAfterFailure else {
            XCTFail("Expected failed state, got \(stateAfterFailure)")
            return
        }
        XCTAssertEqual(message, "模拟安装失败")

        await fixture.installer.setScheduleFailure(nil)
        clock.advance(by: 86_400)
        let repeatedAttempt = await fixture.service.performAutomaticUpdate(isSafeToInstall: { true })
        XCTAssertFalse(repeatedAttempt)
        let downloadsAfterRepeat = await fixture.network.zipDownloadCount
        let scheduleAfterRepeat = await fixture.installer.scheduleCallCount
        XCTAssertEqual(downloadsAfterRepeat, 1)
        XCTAssertEqual(scheduleAfterRepeat, 1)

        let restartedFixture = makeFixture(
            version: "0.3.0",
            clock: clock,
            failureStore: failureStore,
            finishRecorder: recorder
        )
        let afterRestartSameVersion = await restartedFixture.service.performAutomaticUpdate(isSafeToInstall: { true })
        XCTAssertFalse(afterRestartSameVersion)
        let restartDownloadsSame = await restartedFixture.network.zipDownloadCount
        XCTAssertEqual(restartDownloadsSame, 0)

        await restartedFixture.network.setManifest(manifestJSON(version: "0.3.1", sha256: sha256A))
        clock.advance(by: 86_400)
        let newerAttempt = await restartedFixture.service.performAutomaticUpdate(isSafeToInstall: { true })
        XCTAssertTrue(newerAttempt)
        let clearedBackoff = await restartedFixture.service.failedSilentInstallVersion
        let finishCount = await recorder.count
        XCTAssertNil(clearedBackoff)
        XCTAssertNil(failureStore.loadFailedVersion())
        XCTAssertEqual(finishCount, 1)
    }

    func testManualUpdateOverridesBackoffAndClearsFailedVersion() async {
        let failureStore = InMemorySilentUpdateFailureStore()
        let recorder = SilentFinishRecorder()
        let fixture = makeFixture(
            version: "0.3.0",
            failureStore: failureStore,
            finishRecorder: recorder
        )
        await fixture.installer.setScheduleFailure(.installFailed("首次静默失败"))

        let autoResult = await fixture.service.performAutomaticUpdate(isSafeToInstall: { true })
        XCTAssertFalse(autoResult)
        XCTAssertEqual(failureStore.loadFailedVersion(), SemanticVersion(major: 0, minor: 3, patch: 0))

        await fixture.installer.setScheduleFailure(nil)
        let manualFound = await fixture.service.checkForUpdates(manual: true)
        XCTAssertTrue(manualFound)
        let manualInstalled = await fixture.service.installAvailableUpdate()
        XCTAssertTrue(manualInstalled)
        let backoff = await fixture.service.failedSilentInstallVersion
        let finishCount = await recorder.count
        XCTAssertNil(backoff)
        XCTAssertNil(failureStore.loadFailedVersion())
        XCTAssertEqual(finishCount, 1)
    }

    func testPerformAutomaticUpdateSkipsWhenAutoCheckDisabledAndRespectsDisableWhileStaged() async {
        let disabledFixture = makeFixture(
            version: "0.3.0",
            config: AppUpdateConfig(autoCheckEnabled: false)
        )
        let disabledResult = await disabledFixture.service.performAutomaticUpdate(isSafeToInstall: { true })
        XCTAssertFalse(disabledResult)
        let disabledFetchCount = await disabledFixture.network.fetchCount
        XCTAssertEqual(disabledFetchCount, 0)

        let fixture = makeFixture(version: "0.3.0")
        let deferred = await fixture.service.performAutomaticUpdate(isSafeToInstall: { false })
        XCTAssertFalse(deferred)
        let hasPending = await fixture.service.hasPendingStagedUpdate
        XCTAssertTrue(hasPending)

        await fixture.service.setAutoCheckEnabled(false)
        let committedWhileDisabled = await fixture.service.commitPendingSilentUpdateIfSafe(isSafeToInstall: { true })
        XCTAssertFalse(committedWhileDisabled)
        let scheduleCount = await fixture.installer.scheduleCallCount
        XCTAssertEqual(scheduleCount, 0)
    }

    func testManualCheckStopsAtAvailableWithReleaseNotesAndManualInstallFromReadyToInstall() async {
        let recorder = SilentFinishRecorder()
        let fixture = makeFixture(version: "0.3.0", releaseNotes: "修复若干问题", finishRecorder: recorder)

        let found = await fixture.service.checkForUpdates(manual: true)
        XCTAssertTrue(found)
        let state = await fixture.service.state
        guard case .available(let update) = state else {
            XCTFail("Expected available state, got \(state)")
            return
        }
        XCTAssertEqual(update.releaseNotes, "修复若干问题")
        let downloadsAfterManualCheck = await fixture.network.zipDownloadCount
        XCTAssertEqual(downloadsAfterManualCheck, 0)

        let manualFixture = makeFixture(version: "0.4.0", releaseNotes: "新版说明", finishRecorder: recorder)
        _ = await manualFixture.service.performAutomaticUpdate(isSafeToInstall: { false })
        let downloadsBeforeManualInstall = await manualFixture.network.zipDownloadCount
        XCTAssertEqual(downloadsBeforeManualInstall, 1)

        let manualInstall = await manualFixture.service.installAvailableUpdate()
        XCTAssertTrue(manualInstall)
        let downloadsAfterManualInstall = await manualFixture.network.zipDownloadCount
        let finishCount = await recorder.count
        XCTAssertEqual(downloadsAfterManualInstall, 1)
        XCTAssertEqual(finishCount, 1)
    }

    private func makeFixture(
        version: String,
        releaseNotes: String = "更新说明",
        config: AppUpdateConfig = .default,
        clock: any Clock = SystemClock(),
        failureStore: (any SilentUpdateFailureStore)? = nil,
        finishRecorder: SilentFinishRecorder = SilentFinishRecorder()
    ) -> SilentUpdateFixture {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeckBarSilentUpdateTest-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let archiveURL = tempDir.appendingPathComponent("DeckBar-v\(version)-arm64.zip")
        let stagingURL = tempDir.appendingPathComponent("stage", isDirectory: true)
        let stagedAppURL = stagingURL.appendingPathComponent("DeckBar.app", isDirectory: true)
        let network = SilentStubNetwork(manifest: manifestJSON(version: version, sha256: sha256A, releaseNotes: releaseNotes), archiveURL: archiveURL)
        let staged = UpdateStagedInstallation(
            version: SemanticVersion(parsing: version)!,
            archiveURL: archiveURL,
            stagingDirectoryURL: stagingURL,
            stagedAppURL: stagedAppURL
        )
        let installer = SilentStubInstaller(staged: staged)
        let service = AppUpdaterService(
            config: config,
            currentVersion: SemanticVersion(major: 0, minor: 2, patch: 0),
            architecture: "arm64",
            networkBackend: network,
            installerBackend: installer,
            authProvider: SilentNoAuthProvider(),
            clock: clock,
            failedSilentVersionStore: failureStore,
            finishInstallation: {
                await finishRecorder.record()
            }
        )
        return SilentUpdateFixture(service: service, network: network, installer: installer)
    }

    private func manifestJSON(version: String, sha256: String, releaseNotes: String = "更新说明") -> Data {
        jsonData([
            "version": version,
            "build": 100,
            "publishedAt": "2027-01-02T00:00:00Z",
            "releaseNotes": releaseNotes,
            "arm64": [
                "dmgUrl": "https://deckbar.wangdada8208.xyz/downloads/DeckBar-v\(version)-arm64.dmg",
                "zipUrl": "https://deckbar.wangdada8208.xyz/downloads/DeckBar-v\(version)-arm64.zip",
                "sha256": sha256,
                "size": 1024
            ]
        ])
    }
}

private struct SilentUpdateFixture {
    let service: AppUpdaterService
    let network: SilentStubNetwork
    let installer: SilentStubInstaller
}

private actor SafeFlag {
    private(set) var value: Bool

    init(_ value: Bool) {
        self.value = value
    }

    func set(_ newValue: Bool) {
        value = newValue
    }
}

private actor SilentFinishRecorder {
    private(set) var count = 0

    func record() {
        count += 1
    }
}

private final class MutableTestClock: Clock, @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ initial: Date) {
        self.current = initial
    }

    func now() -> Date {
        lock.withLock { current }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }
}

private final class InMemorySilentUpdateFailureStore: SilentUpdateFailureStore, @unchecked Sendable {
    private let lock = NSLock()
    private var version: SemanticVersion?

    func loadFailedVersion() -> SemanticVersion? {
        lock.withLock { version }
    }

    func saveFailedVersion(_ version: SemanticVersion?) {
        lock.withLock { self.version = version }
    }
}

private actor SilentStubNetwork: UpdateNetworkBackend {
    private var manifest: Data
    private let archiveURL: URL
    private(set) var fetchCount = 0
    private(set) var zipDownloadCount = 0

    init(manifest: Data, archiveURL: URL) {
        self.manifest = manifest
        self.archiveURL = archiveURL
    }

    func setManifest(_ data: Data) {
        manifest = data
    }

    func fetchLatestRelease(config: AppUpdateConfig, authentication: UpdateAuthentication) async throws -> UpdateHTTPResponse {
        fetchCount += 1
        return UpdateHTTPResponse(statusCode: 200, data: manifest)
    }

    func downloadAssetData(_ asset: ReleaseAsset, authentication: UpdateAuthentication) async throws -> Data {
        throw UpdateFailure.downloadFailed
    }

    func downloadAssetToFile(
        _ asset: ReleaseAsset,
        authentication: UpdateAuthentication,
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws -> URL {
        zipDownloadCount += 1
        await progress(1.0)
        return archiveURL
    }
}

private actor SilentStubInstaller: UpdateInstallerBackend {
    private let staged: UpdateStagedInstallation
    private var scheduleFailure: UpdateFailure?
    private(set) var verifyCallCount = 0
    private(set) var scheduleCallCount = 0

    init(staged: UpdateStagedInstallation) {
        self.staged = staged
    }

    func setScheduleFailure(_ failure: UpdateFailure?) {
        scheduleFailure = failure
    }

    func verifyAndStage(update: AvailableUpdate, archiveURL: URL, expectedSHA256: String) async throws -> UpdateStagedInstallation {
        verifyCallCount += 1
        return UpdateStagedInstallation(
            version: update.version,
            archiveURL: archiveURL,
            stagingDirectoryURL: staged.stagingDirectoryURL,
            stagedAppURL: staged.stagedAppURL
        )
    }

    func scheduleInstallation(of stagedInstallation: UpdateStagedInstallation) async throws {
        scheduleCallCount += 1
        if let scheduleFailure { throw scheduleFailure }
    }
}

private struct SilentNoAuthProvider: UpdateAuthProvider {
    func authentication() async -> UpdateAuthentication { .none }
    func saveToken(_ token: String) async throws {}
    func clearToken() async throws {}
}

#if os(macOS)
private struct MacSilentQuotaNotifier: QuotaAlertSending {
    func send(_ alert: QuotaAlert) async -> Bool { false }
}

private final class FakeLaunchAtLoginController: LaunchAtLoginControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var enabled: Bool
    private(set) var registerCount = 0
    private(set) var unregisterCount = 0

    init(enabled: Bool) {
        self.enabled = enabled
    }

    var isEnabled: Bool {
        lock.withLock { enabled }
    }

    func register() throws {
        lock.withLock {
            registerCount += 1
            enabled = true
        }
    }

    func unregister() throws {
        lock.withLock {
            unregisterCount += 1
            enabled = false
        }
    }
}

private actor ReadyStubClamshellBackend: ClamshellBackend {
    private var sleepDisabled = false

    nonisolated func helperStatus() -> ClamshellHelperStatus { .ready }

    func setDisableSleep(_ enabled: Bool, leaseSeconds: Int) async -> (success: Bool, errorMessage: String?) {
        sleepDisabled = enabled
        return (true, nil)
    }

    func disarmSafely() async -> Bool {
        sleepDisabled = false
        return true
    }

    func isSleepDisabled() async -> Bool? {
        sleepDisabled
    }

    func helperRuntimeStatus() async -> ClamshellHelperRuntimeStatus? {
        ClamshellHelperRuntimeStatus(isSleepDisabled: sleepDisabled)
    }

    func heartbeatClamshellLease(leaseSeconds: Int) async -> Bool {
        true
    }
}

final class MacDefaultLaunchAndSilentUpdateTests: XCTestCase {
    private func makeDefaults() throws -> (UserDefaults, String) {
        let suiteName = "com.deckbar.tests.default-launch.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    private func makeSnapshot() -> SystemSnapshot {
        SystemSnapshot(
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
            cpuTempCelsius: 45,
            fanRpm: [],
            systemPowerWatts: nil,
            netDownBytesPerSec: 0,
            netUpBytesPerSec: 0
        )
    }

    private func makeManifestData(version: String, releaseNotes: String = "静默更新说明") -> Data {
        jsonData([
            "version": version,
            "build": 100,
            "publishedAt": "2027-01-02T00:00:00Z",
            "releaseNotes": releaseNotes,
            "arm64": [
                "dmgUrl": "https://deckbar.wangdada8208.xyz/downloads/DeckBar-v\(version)-arm64.dmg",
                "zipUrl": "https://deckbar.wangdada8208.xyz/downloads/DeckBar-v\(version)-arm64.zip",
                "sha256": String(repeating: "a", count: 64),
                "size": 1024
            ]
        ])
    }

    @MainActor
    func testFirstLaunchAutoRegistersLaunchAtLoginOnceAndRespectsManualDisable() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = FakeLaunchAtLoginController(enabled: false)
        let quotaHub = AgentQuotaHub(providers: [])
        let makeModel: () -> DeckBarAppModel = {
            DeckBarAppModel(
                coordinator: DeckBarCoordinator(
                    displayBackend: MockDisplayBackend(displays: []),
                    telemetryBackend: MockTelemetryBackend(snapshot: self.makeSnapshot()),
                    powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: BatteryPercentage(clamping: 80), isCharging: false, isOnACPower: true)),
                    agentQuotaHub: quotaHub
                ),
                agentQuotaHub: quotaHub,
                quotaNotifier: MacSilentQuotaNotifier(),
                launchAtLoginController: controller,
                isPackagedAppEnvironment: true,
                userDefaults: defaults
            )
        }

        let first = makeModel()
        first.start()
        XCTAssertTrue(first.launchAtLogin)
        XCTAssertEqual(controller.registerCount, 1)
        XCTAssertTrue(defaults.bool(forKey: LaunchAtLoginPolicy.defaultAppliedKey))

        first.toggleLaunchAtLogin(false)
        XCTAssertFalse(first.launchAtLogin)
        XCTAssertEqual(controller.unregisterCount, 1)
        first.stop()

        let second = makeModel()
        second.start()
        defer { second.stop() }
        XCTAssertFalse(second.launchAtLogin)
        XCTAssertEqual(controller.registerCount, 1)
    }

    @MainActor
    func testFirstLaunchMarksAppliedWithoutRegisterWhenAlreadyEnabled() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = FakeLaunchAtLoginController(enabled: true)
        let quotaHub = AgentQuotaHub(providers: [])
        let model = DeckBarAppModel(
            coordinator: DeckBarCoordinator(
                displayBackend: MockDisplayBackend(displays: []),
                telemetryBackend: MockTelemetryBackend(snapshot: makeSnapshot()),
                powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: BatteryPercentage(clamping: 80), isCharging: false, isOnACPower: true)),
                agentQuotaHub: quotaHub
            ),
            agentQuotaHub: quotaHub,
            quotaNotifier: MacSilentQuotaNotifier(),
            launchAtLoginController: controller,
            isPackagedAppEnvironment: true,
            userDefaults: defaults
        )
        model.start()
        defer { model.stop() }

        XCTAssertTrue(model.launchAtLogin)
        XCTAssertEqual(controller.registerCount, 0)
        XCTAssertTrue(defaults.bool(forKey: LaunchAtLoginPolicy.defaultAppliedKey))
    }

    @MainActor
    func testUpgradeFromExistingInstallMarksAppliedWithoutRegisteringLaunchAtLogin() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(true, forKey: "app.hasCompletedOnboarding")

        let controller = FakeLaunchAtLoginController(enabled: false)
        let quotaHub = AgentQuotaHub(providers: [])
        let model = DeckBarAppModel(
            coordinator: DeckBarCoordinator(
                displayBackend: MockDisplayBackend(displays: []),
                telemetryBackend: MockTelemetryBackend(snapshot: makeSnapshot()),
                powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: BatteryPercentage(clamping: 80), isCharging: false, isOnACPower: true)),
                agentQuotaHub: quotaHub
            ),
            agentQuotaHub: quotaHub,
            quotaNotifier: MacSilentQuotaNotifier(),
            launchAtLoginController: controller,
            isPackagedAppEnvironment: true,
            userDefaults: defaults
        )
        model.start()
        defer { model.stop() }

        XCTAssertFalse(model.launchAtLogin)
        XCTAssertEqual(controller.registerCount, 0)
        XCTAssertTrue(defaults.bool(forKey: LaunchAtLoginPolicy.defaultAppliedKey))
    }

    @MainActor
    func testFirstLaunchSkipsRegistrationOutsidePackagedEnvironment() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = FakeLaunchAtLoginController(enabled: false)
        let quotaHub = AgentQuotaHub(providers: [])
        let model = DeckBarAppModel(
            coordinator: DeckBarCoordinator(
                displayBackend: MockDisplayBackend(displays: []),
                telemetryBackend: MockTelemetryBackend(snapshot: makeSnapshot()),
                powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: BatteryPercentage(clamping: 80), isCharging: false, isOnACPower: true)),
                agentQuotaHub: quotaHub
            ),
            agentQuotaHub: quotaHub,
            quotaNotifier: MacSilentQuotaNotifier(),
            launchAtLoginController: controller,
            isPackagedAppEnvironment: false,
            userDefaults: defaults
        )
        model.start()
        defer { model.stop() }

        XCTAssertFalse(model.launchAtLogin)
        XCTAssertEqual(controller.registerCount, 0)
        XCTAssertFalse(defaults.bool(forKey: LaunchAtLoginPolicy.defaultAppliedKey))
    }

    @MainActor
    func testUpdatesPollingScheduleUses24HourIntervalAndTolerance() throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let quotaHub = AgentQuotaHub(providers: [])
        let model = DeckBarAppModel(
            coordinator: DeckBarCoordinator(
                displayBackend: MockDisplayBackend(displays: []),
                telemetryBackend: MockTelemetryBackend(snapshot: makeSnapshot()),
                powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: BatteryPercentage(clamping: 80), isCharging: false, isOnACPower: true)),
                agentQuotaHub: quotaHub
            ),
            agentQuotaHub: quotaHub,
            quotaNotifier: MacSilentQuotaNotifier(),
            launchAtLoginController: FakeLaunchAtLoginController(enabled: false),
            isPackagedAppEnvironment: false,
            userDefaults: defaults
        )
        model.start()
        defer { model.stop() }

        XCTAssertEqual(model.pollingInterval(for: .updates), .seconds(86_400))
        XCTAssertEqual(model.pollingTolerance(for: .updates), .seconds(1_800))
    }

    @MainActor
    func testSilentAutoUpdateHidesBannerAndDefersUntilPopoverBlackoutAndClamshellAllClear() async throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeckBarMacSilentUpdate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let archiveURL = tempDir.appendingPathComponent("DeckBar-v0.3.0-arm64.zip")
        let stagingURL = tempDir.appendingPathComponent("stage", isDirectory: true)
        let stagedAppURL = stagingURL.appendingPathComponent("DeckBar.app", isDirectory: true)
        let finishRecorder = SilentFinishRecorder()
        let network = SilentStubNetwork(manifest: makeManifestData(version: "0.3.0"), archiveURL: archiveURL)
        let installer = SilentStubInstaller(
            staged: UpdateStagedInstallation(
                version: SemanticVersion(major: 0, minor: 3, patch: 0),
                archiveURL: archiveURL,
                stagingDirectoryURL: stagingURL,
                stagedAppURL: stagedAppURL
            )
        )
        let updateService = AppUpdaterService(
            currentVersion: SemanticVersion(major: 0, minor: 2, patch: 0),
            architecture: "arm64",
            networkBackend: network,
            installerBackend: installer,
            authProvider: SilentNoAuthProvider(),
            finishInstallation: {
                await finishRecorder.record()
            }
        )

        let displays = [
            DisplayItem(id: DisplayID(1), name: "Built-in", isBuiltIn: true, isOnline: true, controlMode: .appleNative, brightness: NormalizedLevel(0.6), volume: nil),
            DisplayItem(id: DisplayID(2), name: "External", isBuiltIn: false, isOnline: true, controlMode: .ddcHardware, brightness: NormalizedLevel(0.7), volume: nil)
        ]
        let quotaHub = AgentQuotaHub(providers: [])
        let coordinator = DeckBarCoordinator(
            displayBackend: MockDisplayBackend(displays: displays),
            telemetryBackend: MockTelemetryBackend(snapshot: makeSnapshot()),
            powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: BatteryPercentage(clamping: 80), isCharging: false, isOnACPower: true)),
            clamshellBackend: ReadyStubClamshellBackend(),
            agentQuotaHub: quotaHub
        )
        let model = DeckBarAppModel(
            coordinator: coordinator,
            agentQuotaHub: quotaHub,
            quotaNotifier: MacSilentQuotaNotifier(),
            updateService: updateService,
            launchAtLoginController: FakeLaunchAtLoginController(enabled: false),
            isPackagedAppEnvironment: false,
            userDefaults: defaults,
            finishUpdateInstallationHandler: {
                await finishRecorder.record()
            }
        )
        model.start()
        defer { model.stop() }

        await coordinator.seedDisplays(displays)
        try await coordinator.setExternalOnlyMode(enabled: true)
        await coordinator.setClamshellEnabled(true)
        await model.publishState()
        model.setPopoverVisible(true)

        await model.performUpdateCheck(manual: false)
        XCTAssertFalse(model.shouldShowUpdateBanner)
        XCTAssertNil(model.errorMessage)
        guard case .readyToInstall = model.updateState else {
            XCTFail("Expected readyToInstall, got \(model.updateState)")
            return
        }
        let scheduleAfterCheck = await installer.scheduleCallCount
        XCTAssertEqual(scheduleAfterCheck, 0)

        model.setPopoverVisible(false)
        try await Task.sleep(for: .milliseconds(50))
        let scheduleAfterPopoverClose = await installer.scheduleCallCount
        XCTAssertEqual(scheduleAfterPopoverClose, 0)

        try await coordinator.setExternalOnlyMode(enabled: false)
        await model.publishState()
        try await Task.sleep(for: .milliseconds(50))
        let scheduleAfterBlackoutOff = await installer.scheduleCallCount
        XCTAssertEqual(scheduleAfterBlackoutOff, 0)

        await coordinator.setClamshellEnabled(false)
        await model.publishState()
        for _ in 0..<40 {
            if await installer.scheduleCallCount == 1 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let scheduleFinal = await installer.scheduleCallCount
        let finishFinal = await finishRecorder.count
        XCTAssertEqual(scheduleFinal, 1)
        XCTAssertEqual(finishFinal, 1)
        XCTAssertFalse(model.shouldShowUpdateBanner)
    }

    @MainActor
    func testSilentAutoUpdateFailureStaysSilentOnHomepageWhileManualCheckDisplaysAvailable() async throws {
        let (defaults, suiteName) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeckBarMacSilentFail-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let archiveURL = tempDir.appendingPathComponent("DeckBar-v0.3.0-arm64.zip")
        let stagingURL = tempDir.appendingPathComponent("stage", isDirectory: true)
        let stagedAppURL = stagingURL.appendingPathComponent("DeckBar.app", isDirectory: true)
        let network = SilentStubNetwork(manifest: makeManifestData(version: "0.3.0", releaseNotes: "手动可见更新说明"), archiveURL: archiveURL)
        let installer = SilentStubInstaller(
            staged: UpdateStagedInstallation(
                version: SemanticVersion(major: 0, minor: 3, patch: 0),
                archiveURL: archiveURL,
                stagingDirectoryURL: stagingURL,
                stagedAppURL: stagedAppURL
            )
        )
        await installer.setScheduleFailure(.installFailed("安装目录不可写"))
        let updateService = AppUpdaterService(
            currentVersion: SemanticVersion(major: 0, minor: 2, patch: 0),
            architecture: "arm64",
            networkBackend: network,
            installerBackend: installer,
            authProvider: SilentNoAuthProvider(),
            finishInstallation: {}
        )
        let quotaHub = AgentQuotaHub(providers: [])
        let model = DeckBarAppModel(
            coordinator: DeckBarCoordinator(
                displayBackend: MockDisplayBackend(displays: []),
                telemetryBackend: MockTelemetryBackend(snapshot: makeSnapshot()),
                powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: BatteryPercentage(clamping: 80), isCharging: false, isOnACPower: true)),
                agentQuotaHub: quotaHub
            ),
            agentQuotaHub: quotaHub,
            quotaNotifier: MacSilentQuotaNotifier(),
            updateService: updateService,
            launchAtLoginController: FakeLaunchAtLoginController(enabled: false),
            isPackagedAppEnvironment: false,
            userDefaults: defaults,
            finishUpdateInstallationHandler: {}
        )
        model.start()
        defer { model.stop() }

        await model.performUpdateCheck(manual: false)
        XCTAssertFalse(model.shouldShowUpdateBanner)
        XCTAssertNil(model.errorMessage)
        guard case .failed(let message) = model.updateState else {
            XCTFail("Expected failed state, got \(model.updateState)")
            return
        }
        XCTAssertEqual(message, "安装目录不可写")

        await model.performUpdateCheck(manual: true)
        XCTAssertTrue(model.shouldShowUpdateBanner)
        guard case .available(let update) = model.updateState else {
            XCTFail("Expected available state after manual check, got \(model.updateState)")
            return
        }
        XCTAssertEqual(update.releaseNotes, "手动可见更新说明")
    }
}
#endif
