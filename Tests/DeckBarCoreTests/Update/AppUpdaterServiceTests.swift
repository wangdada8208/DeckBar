import XCTest
@testable import DeckBarCore

final class AppUpdaterServiceTests: XCTestCase, @unchecked Sendable {
    private let testToken = "secret-token-12345"
    private let zipSHA256 = String(repeating: "a", count: 64)

    func testCheckFindsNewerRelease() async {
        let fixture = makeFixture()
        let found = await fixture.service.checkForUpdates(manual: true)

        XCTAssertTrue(found)
        guard case .available(let update) = await fixture.service.state else {
            XCTFail("Expected available state")
            return
        }
        XCTAssertEqual(update.version, SemanticVersion(parsing: "0.3.0"))
        let fetchCount = await fixture.network.fetchCount
        XCTAssertEqual(fetchCount, 1)
    }

    func testCheckReportsUpToDateForSameVersion() async {
        let fixture = makeFixture(releaseTag: "v0.2.0")
        let found = await fixture.service.checkForUpdates(manual: true)

        XCTAssertFalse(found)
        guard case .upToDate = await fixture.service.state else {
            XCTFail("Expected up-to-date state")
            return
        }
    }

    func testAutomaticCheckDoesNothingWhenDisabled() async {
        let fixture = makeFixture(config: AppUpdateConfig(autoCheckEnabled: false))
        let found = await fixture.service.checkForUpdates(manual: false)

        XCTAssertFalse(found)
        let fetchCount = await fixture.network.fetchCount
        let state = await fixture.service.state
        XCTAssertEqual(fetchCount, 0)
        XCTAssertEqual(state, .idle)
    }

    func testAutomaticChecksAreThrottledByInterval() async {
        let fixture = makeFixture()
        let first = await fixture.service.checkForUpdates(manual: false)
        let second = await fixture.service.checkForUpdates(manual: false)

        XCTAssertTrue(first)
        XCTAssertFalse(second)
        let fetchCount = await fixture.network.fetchCount
        XCTAssertEqual(fetchCount, 1)
    }

    func testConcurrentChecksAreDeduplicated() async {
        let fixture = makeFixture()
        await fixture.network.setFetchDelay(nanoseconds: 200_000_000)

        async let first = fixture.service.checkForUpdates(manual: true)
        async let second = fixture.service.checkForUpdates(manual: true)
        let firstResult = await first
        let secondResult = await second

        XCTAssertEqual([firstResult, secondResult].filter { $0 }.count, 1)
        let fetchCount = await fixture.network.fetchCount
        XCTAssertEqual(fetchCount, 1)
    }

    func testSuccessfulInstallRunsDownloadVerificationSchedulingAndFinish() async {
        let finishRecorder = FinishRecorder()
        let fixture = makeFixture(finishRecorder: finishRecorder)
        let found = await fixture.service.checkForUpdates(manual: true)
        XCTAssertTrue(found)

        let installed = await fixture.service.installAvailableUpdate()

        XCTAssertTrue(installed)
        let zipDownloadCount = await fixture.network.zipDownloadCount
        let progressValues = await fixture.network.progressValues
        let verifyCallCount = await fixture.installer.verifyCallCount
        let lastExpectedSHA256 = await fixture.installer.lastExpectedSHA256
        let scheduleCallCount = await fixture.installer.scheduleCallCount
        let finishCount = await finishRecorder.count
        let finalState = await fixture.service.state
        XCTAssertEqual(zipDownloadCount, 1)
        XCTAssertEqual(progressValues, [0.25, 0.68, 1.0])
        XCTAssertEqual(verifyCallCount, 1)
        XCTAssertEqual(lastExpectedSHA256, zipSHA256)
        XCTAssertEqual(scheduleCallCount, 1)
        XCTAssertEqual(finishCount, 1)
        XCTAssertEqual(finalState, .installing(version: SemanticVersion(major: 0, minor: 3, patch: 0)))
    }

    func testVerificationFailureStopsInstallationAndRedactsToken() async {
        let fixture = makeFixture()
        await fixture.installer.setVerifyFailure(.installFailed("Bearer secret-token-12345"))
        let found = await fixture.service.checkForUpdates(manual: true)
        XCTAssertTrue(found)

        let installed = await fixture.service.installAvailableUpdate()

        XCTAssertFalse(installed)
        let scheduleCallCount = await fixture.installer.scheduleCallCount
        XCTAssertEqual(scheduleCallCount, 0)
        guard case .failed(let message, _, _) = await fixture.service.state else {
            XCTFail("Expected failed state")
            return
        }
        XCTAssertFalse(message.contains(testToken), "Token must never appear in update errors: \(message)")
        XCTAssertTrue(message.contains(QuotaSecretRedactor.redactionPlaceholder))
    }

    func testMissingChecksumAssetRefusesInstallBeforeDownloadingZip() async {
        let fixture = makeFixture(includeChecksumAsset: false)
        let found = await fixture.service.checkForUpdates(manual: true)
        XCTAssertTrue(found)

        let installed = await fixture.service.installAvailableUpdate()

        XCTAssertFalse(installed)
        let zipDownloadCount = await fixture.network.zipDownloadCount
        XCTAssertEqual(zipDownloadCount, 0)
        guard case .failed(let message, _, _) = await fixture.service.state else {
            XCTFail("Expected failed state")
            return
        }
        XCTAssertEqual(message, UpdateFailure.checksumManifestMissing.description)
    }

    func testMissingChecksumEntryRefusesInstall() async {
        let fixture = makeFixture(checksumText: "\(String(repeating: "b", count: 64))  other.zip\n")
        let found = await fixture.service.checkForUpdates(manual: true)
        XCTAssertTrue(found)

        let installed = await fixture.service.installAvailableUpdate()

        XCTAssertFalse(installed)
        let zipDownloadCount = await fixture.network.zipDownloadCount
        XCTAssertEqual(zipDownloadCount, 0)
        guard case .failed(let message, _, _) = await fixture.service.state else {
            XCTFail("Expected failed state")
            return
        }
        XCTAssertTrue(message.contains("完整性校验文件"))
    }

    func testSchedulingFailureDoesNotFinishInstallation() async {
        let finishRecorder = FinishRecorder()
        let fixture = makeFixture(finishRecorder: finishRecorder)
        await fixture.installer.setScheduleFailure(.installFailed("无法复制新版本。"))
        let found = await fixture.service.checkForUpdates(manual: true)
        XCTAssertTrue(found)

        let installed = await fixture.service.installAvailableUpdate()

        XCTAssertFalse(installed)
        let finishCount = await finishRecorder.count
        XCTAssertEqual(finishCount, 0)
        guard case .failed(let message, _, _) = await fixture.service.state else {
            XCTFail("Expected failed state")
            return
        }
        XCTAssertEqual(message, "无法复制新版本。")
    }

    func testReleaseAuthenticationErrorProducesPrivateRepositoryGuidance() async {
        let fixture = makeFixture()
        await fixture.network.setFetchFailure(.unauthorizedPrivateRepository)

        let found = await fixture.service.checkForUpdates(manual: true)

        XCTAssertFalse(found)
        guard case .failed(let message, let retryableUpdate, let requiresCredentials) = await fixture.service.state else {
            XCTFail("Expected failed state")
            return
        }
        XCTAssertNil(retryableUpdate)
        XCTAssertTrue(requiresCredentials)
        XCTAssertTrue(message.contains("gh auth login"))
        XCTAssertFalse(message.contains(testToken))
    }

    func testFailedAutomaticCheckIsThrottledLikeSuccessfulOne() async {
        let fixture = makeFixture()
        await fixture.network.setFetchFailure(.networkUnavailable)

        let first = await fixture.service.checkForUpdates(manual: false)
        let second = await fixture.service.checkForUpdates(manual: false)

        XCTAssertFalse(first)
        XCTAssertFalse(second)
        // Failure must also record the throttle timestamp so a private repo
        // without a token (401) does not retry on every launch (U-P1-05).
        let fetchCount = await fixture.network.fetchCount
        XCTAssertEqual(fetchCount, 1)
        guard case .failed = await fixture.service.state else {
            XCTFail("Expected failed state to persist after throttled retry")
            return
        }
    }

    func testInstallDuringInFlightCheckIsRejected() async {
        let fixture = makeFixture()
        await fixture.network.setFetchDelay(nanoseconds: 300_000_000)
        async let checkResult = fixture.service.checkForUpdates(manual: true)
        // Give the check a chance to enter its await window, then try install.
        try? await Task.sleep(for: .milliseconds(80))
        let installedDuringCheck = await fixture.service.installAvailableUpdate()
        let checked = await checkResult

        XCTAssertTrue(checked)
        XCTAssertFalse(installedDuringCheck, "install must not run concurrently with an in-flight check (U-P1-07)")
        let scheduleCallCount = await fixture.installer.scheduleCallCount
        XCTAssertEqual(scheduleCallCount, 0)
    }

    func testStaleCheckResultDoesNotOverwriteInstallProgress() async {
        let fixture = makeFixture()
        // First check succeeds and offers an update.
        let found = await fixture.service.checkForUpdates(manual: true)
        XCTAssertTrue(found)
        await fixture.installer.setScheduleDelay(nanoseconds: 300_000_000)
        async let installResult = fixture.service.installAvailableUpdate()
        // Give install a chance to enter its await window, then try a manual
        // check: it must be refused and must not clobber install progress.
        try? await Task.sleep(for: .milliseconds(80))
        let secondCheck = await fixture.service.checkForUpdates(manual: true)
        let installed = await installResult

        XCTAssertTrue(installed)
        XCTAssertFalse(secondCheck, "manual check during install must be rejected (generation guard)")
        let finalState = await fixture.service.state
        XCTAssertEqual(finalState, .installing(version: SemanticVersion(major: 0, minor: 3, patch: 0)))
        let fetchCount = await fixture.network.fetchCount
        XCTAssertEqual(fetchCount, 1, "rejected check must not hit the network again")
    }

    func testSaveAndClearTokenAreForwardedToAuthProvider() async throws {
        let fixture = makeFixture()
        try await fixture.service.saveToken("saved-token")
        let savedTokens = await fixture.auth.savedTokens
        let authenticationSource = await fixture.service.authenticationSource
        XCTAssertEqual(savedTokens, ["saved-token"])
        XCTAssertEqual(authenticationSource, .keychainToken)

        try await fixture.service.clearToken()
        let clearCallCount = await fixture.auth.clearCallCount
        XCTAssertEqual(clearCallCount, 1)
    }

    func testPublicWebsiteManifestCheckSkipsAuthentication() async {
        let fixture = makeFixture(config: AppUpdateConfig.default)
        let found = await fixture.service.checkForUpdates(manual: true)

        XCTAssertTrue(found)
        let authCalls = await fixture.auth.authenticationCallCount
        let lastFetchAuth = await fixture.network.lastFetchAuthentication
        XCTAssertEqual(authCalls, 0)
        XCTAssertEqual(lastFetchAuth, UpdateAuthentication.none)
    }

    func testNilManifestURLCheckFetchesAuthentication() async {
        let fixture = makeFixture(config: AppUpdateConfig(manifestURL: nil))
        let found = await fixture.service.checkForUpdates(manual: true)

        XCTAssertTrue(found)
        let authCalls = await fixture.auth.authenticationCallCount
        let lastFetchAuth = await fixture.network.lastFetchAuthentication
        XCTAssertEqual(authCalls, 1)
        XCTAssertEqual(lastFetchAuth?.token, testToken)
    }

    func testGitHubManifestURLCheckFetchesAuthentication() async {
        let fixture = makeFixture(
            config: AppUpdateConfig(manifestURL: "https://api.github.com/repos/wangdada8208/DeckBar/releases/latest")
        )
        let found = await fixture.service.checkForUpdates(manual: true)

        XCTAssertTrue(found)
        let authCalls = await fixture.auth.authenticationCallCount
        let lastFetchAuth = await fixture.network.lastFetchAuthentication
        XCTAssertEqual(authCalls, 1)
        XCTAssertEqual(lastFetchAuth?.token, testToken)
    }

    func testGitHubAssetInstallFetchesAuthenticationAfterWebsiteManifestCheck() async {
        let fixture = makeFixture(config: AppUpdateConfig.default)
        let found = await fixture.service.checkForUpdates(manual: true)
        XCTAssertTrue(found)
        let authCallsAfterCheck = await fixture.auth.authenticationCallCount
        XCTAssertEqual(authCallsAfterCheck, 0)

        let installed = await fixture.service.installAvailableUpdate()
        XCTAssertTrue(installed)
        let authCallsAfterInstall = await fixture.auth.authenticationCallCount
        XCTAssertEqual(authCallsAfterInstall, 1)
    }

    // v0.3.0 6b7d3d6: checksum, verification, or scheduling failure must stop subsequent install effects.
    @MainActor
    func testFailedUpdateDoesNotPerformLaterInstallStepsProperty() async {
        await assertAsyncProperty(generator: { ($0.int(0...4), $0.string()) }, shrink: { input in
            PropertyShrink.int(input.0).map { ($0, input.1) }
                + PropertyShrink.string(input.1).map { (input.0, $0) }
        }) { [self] stage, detail in
            let finish = FinishRecorder()
            let fixture = makeFixture(includeChecksumAsset: stage != 0,
                                      checksumText: stage == 1 ? "deadbeef  DeckBar-v0.3.0-arm64.zip" : nil,
                                      finishRecorder: finish)
            if stage == 2 { await fixture.installer.setVerifyFailure(.installFailed("\(detail) \(testToken)")) }
            if stage == 3 { await fixture.installer.setScheduleFailure(.installFailed("\(detail) \(testToken)")) }
            guard await fixture.service.checkForUpdates(manual: true) else { return false }
            let installed = await fixture.service.installAvailableUpdate()
            let state = await fixture.service.state
            let downloads = await fixture.network.zipDownloadCount
            let verifications = await fixture.installer.verifyCallCount
            let schedules = await fixture.installer.scheduleCallCount
            let finishes = await finish.count
            guard installed == (stage == 4), downloads == (stage >= 2 ? 1 : 0),
                  verifications == (stage >= 2 ? 1 : 0), schedules == (stage >= 3 ? 1 : 0),
                  finishes == (stage == 4 ? 1 : 0) else { return false }
            if stage == 4 { return state == .installing(version: SemanticVersion(major: 0, minor: 3, patch: 0)) }
            guard case .failed(let message, _, _) = state else { return false }
            return !message.contains(testToken)
        }
    }

    func testInstallEmitsPreparingBeforeDownloading() async {
        let fixture = makeFixture()
        let recorder = StateRecorder()
        await fixture.service.setStateObserver { recorder.record($0) }

        let found = await fixture.service.checkForUpdates(manual: true)
        XCTAssertTrue(found)

        let installed = await fixture.service.installAvailableUpdate()
        XCTAssertTrue(installed)

        let version = SemanticVersion(major: 0, minor: 3, patch: 0)
        let states = recorder.snapshot()
        guard let preparingIndex = states.firstIndex(of: .preparing(version: version)),
              let downloadingIndex = states.firstIndex(of: .downloading(version: version, progress: 0)) else {
            XCTFail("Expected both .preparing and .downloading states, got: \(states)")
            return
        }
        XCTAssertLessThan(preparingIndex, downloadingIndex)
    }

    func testInstallFailureRetainsRetryableUpdateAndRetryInstallsDirectly() async {
        let fixture = makeFixture()
        await fixture.installer.setVerifyFailure(.downloadFailed)

        let found = await fixture.service.checkForUpdates(manual: true)
        XCTAssertTrue(found)

        let firstInstall = await fixture.service.installAvailableUpdate()
        XCTAssertFalse(firstInstall)

        let expectedVersion = SemanticVersion(major: 0, minor: 3, patch: 0)
        guard case .failed(_, let retryableUpdate, let requiresCredentials) = await fixture.service.state else {
            XCTFail("Expected failed state after install failure")
            return
        }
        XCTAssertEqual(retryableUpdate?.version, expectedVersion)
        XCTAssertFalse(requiresCredentials)

        await fixture.installer.setVerifyFailure(nil)
        let retried = await fixture.service.retryLastUpdate()
        XCTAssertTrue(retried)

        let fetchCount = await fixture.network.fetchCount
        let zipDownloadCount = await fixture.network.zipDownloadCount
        let finalState = await fixture.service.state
        XCTAssertEqual(fetchCount, 1, "Retry with cached AvailableUpdate should install directly without re-checking releases")
        XCTAssertEqual(zipDownloadCount, 2)
        XCTAssertEqual(finalState, .installing(version: expectedVersion))
    }

    func testCheckFailureRetryTriggersManualCheck() async {
        let fixture = makeFixture()
        await fixture.network.setFetchFailure(.unauthorizedPrivateRepository)

        let firstCheck = await fixture.service.checkForUpdates(manual: true)
        XCTAssertFalse(firstCheck)
        guard case .failed(_, let retryableUpdate, let requiresCredentials) = await fixture.service.state else {
            XCTFail("Expected failed state")
            return
        }
        XCTAssertNil(retryableUpdate)
        XCTAssertTrue(requiresCredentials)

        await fixture.network.setFetchFailure(nil)
        let retried = await fixture.service.retryLastUpdate()
        XCTAssertTrue(retried)

        let fetchCount = await fixture.network.fetchCount
        XCTAssertEqual(fetchCount, 2)
        guard case .available(let update) = await fixture.service.state else {
            XCTFail("Expected available state after retrying failed check")
            return
        }
        XCTAssertEqual(update.version, SemanticVersion(major: 0, minor: 3, patch: 0))
    }

    func testUpdateStateBannerVisibilityAndBusyFlags() {
        let version = SemanticVersion(major: 0, minor: 3, patch: 0)
        let asset = ReleaseAsset(
            id: 1,
            name: "DeckBar-v0.3.0-arm64.zip",
            apiURL: "https://example.com/asset",
            browserDownloadURL: "https://example.com/asset.zip",
            sizeBytes: 1024
        )
        let update = AvailableUpdate(
            version: version,
            tagName: "v0.3.0",
            releaseURL: "https://example.com/release",
            releaseNotes: "",
            zipAsset: asset,
            checksumAsset: nil,
            publishedAt: nil
        )

        XCTAssertFalse(UpdateState.idle.shouldShowBanner(dismissedTagName: nil, isFailureDismissed: false))
        XCTAssertFalse(UpdateState.checking.shouldShowBanner(dismissedTagName: nil, isFailureDismissed: false))
        XCTAssertFalse(UpdateState.upToDate(checkedAt: Date()).shouldShowBanner(dismissedTagName: nil, isFailureDismissed: false))
        XCTAssertTrue(UpdateState.available(update).shouldShowBanner(dismissedTagName: nil, isFailureDismissed: false))
        XCTAssertFalse(UpdateState.available(update).shouldShowBanner(dismissedTagName: "v0.3.0", isFailureDismissed: false))
        XCTAssertTrue(UpdateState.preparing(version: version).shouldShowBanner(dismissedTagName: "v0.3.0", isFailureDismissed: true))
        XCTAssertTrue(UpdateState.downloading(version: version, progress: 0.4).shouldShowBanner(dismissedTagName: nil, isFailureDismissed: true))
        XCTAssertTrue(UpdateState.verifying(version: version).shouldShowBanner(dismissedTagName: nil, isFailureDismissed: true))
        XCTAssertTrue(UpdateState.installing(version: version).shouldShowBanner(dismissedTagName: nil, isFailureDismissed: true))

        let failedState = UpdateState.failed(message: "更新包下载失败。", retryableUpdate: update, requiresCredentials: false)
        XCTAssertTrue(failedState.shouldShowBanner(dismissedTagName: nil, isFailureDismissed: false))
        XCTAssertFalse(failedState.shouldShowBanner(dismissedTagName: nil, isFailureDismissed: true))

        XCTAssertFalse(UpdateState.idle.isBusy)
        XCTAssertTrue(UpdateState.checking.isBusy)
        XCTAssertFalse(UpdateState.upToDate(checkedAt: Date()).isBusy)
        XCTAssertFalse(UpdateState.available(update).isBusy)
        XCTAssertTrue(UpdateState.preparing(version: version).isBusy)
        XCTAssertTrue(UpdateState.downloading(version: version, progress: 0.5).isBusy)
        XCTAssertTrue(UpdateState.verifying(version: version).isBusy)
        XCTAssertTrue(UpdateState.installing(version: version).isBusy)
        XCTAssertFalse(failedState.isBusy)
    }

    private func makeFixture(
        releaseTag: String = "v0.3.0",
        includeChecksumAsset: Bool = true,
        checksumText: String? = nil,
        config: AppUpdateConfig = AppUpdateConfig(),
        finishRecorder: FinishRecorder = FinishRecorder()
    ) -> UpdateServiceFixture {
        let archiveURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fake-update.zip")
        let stagingURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fake-staging")
        let stagedAppURL = stagingURL.appendingPathComponent("DeckBar.app")
        let checksumAssetIncluded = includeChecksumAsset
        let releaseData = releaseJSON(tagName: releaseTag, includeChecksumAsset: checksumAssetIncluded)
        let manifest = checksumText ?? "\(zipSHA256)  DeckBar-\(releaseTag)-arm64.zip\n"
        let network = FakeUpdateNetworkBackend(
            releaseResponse: UpdateHTTPResponse(statusCode: 200, data: releaseData),
            checksumData: Data(manifest.utf8),
            archiveURL: archiveURL
        )
        let staged = UpdateStagedInstallation(
            version: SemanticVersion(major: 0, minor: 3, patch: 0),
            archiveURL: archiveURL,
            stagingDirectoryURL: stagingURL,
            stagedAppURL: stagedAppURL
        )
        let installer = FakeUpdateInstallerBackend(stagedInstallation: staged)
        let auth = FakeUpdateAuthProvider(authentication: UpdateAuthentication(token: testToken, source: .keychainToken))
        let service = AppUpdaterService(
            config: config,
            currentVersion: SemanticVersion(major: 0, minor: 2, patch: 0),
            architecture: "arm64",
            networkBackend: network,
            installerBackend: installer,
            authProvider: auth,
            finishInstallation: {
                await finishRecorder.record()
            }
        )
        return UpdateServiceFixture(service: service, network: network, installer: installer, auth: auth)
    }

    private func releaseJSON(tagName: String, includeChecksumAsset: Bool) -> Data {
        var assetNames = ["DeckBar-\(tagName)-arm64.zip"]
        if includeChecksumAsset {
            assetNames.append("SHA256SUMS.txt")
        }
        let assets = assetNames.enumerated().map { index, name in
            [
                "id": index + 1,
                "name": name,
                "url": "https://api.github.com/repos/wangdada8208/DeckBar/releases/assets/\(index + 1)",
                "browser_download_url": "https://github.com/wangdada8208/DeckBar/releases/download/\(tagName)/\(name)",
                "size": name.hasSuffix(".zip") ? 4_000_000 : 180
            ] as [String: Any]
        }
        return jsonData([
            "tag_name": tagName,
            "html_url": "https://github.com/wangdada8208/DeckBar/releases/tag/\(tagName)",
            "body": "更新说明",
            "published_at": "2026-12-02T12:00:00Z",
            "assets": assets
        ])
    }
}

private struct UpdateServiceFixture {
    let service: AppUpdaterService
    let network: FakeUpdateNetworkBackend
    let installer: FakeUpdateInstallerBackend
    let auth: FakeUpdateAuthProvider
}

private actor FinishRecorder {
    private(set) var count = 0

    func record() {
        count += 1
    }
}

private final class StateRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var states: [UpdateState] = []

    func record(_ state: UpdateState) {
        lock.lock()
        states.append(state)
        lock.unlock()
    }

    func snapshot() -> [UpdateState] {
        lock.lock()
        defer { lock.unlock() }
        return states
    }
}

private actor FakeUpdateNetworkBackend: UpdateNetworkBackend {
    private var releaseResponse: UpdateHTTPResponse
    private var checksumData: Data
    private var archiveURL: URL
    private var fetchFailure: UpdateFailure?
    private var fetchDelayNanoseconds: UInt64 = 0
    private(set) var fetchCount = 0
    private(set) var lastFetchAuthentication: UpdateAuthentication?
    private(set) var checksumDownloadCount = 0
    private(set) var zipDownloadCount = 0
    private(set) var progressValues: [Double] = []

    init(releaseResponse: UpdateHTTPResponse, checksumData: Data, archiveURL: URL) {
        self.releaseResponse = releaseResponse
        self.checksumData = checksumData
        self.archiveURL = archiveURL
    }

    func setFetchFailure(_ failure: UpdateFailure?) {
        fetchFailure = failure
    }

    func setFetchDelay(nanoseconds: UInt64) {
        fetchDelayNanoseconds = nanoseconds
    }

    func fetchLatestRelease(config: AppUpdateConfig, authentication: UpdateAuthentication) async throws -> UpdateHTTPResponse {
        fetchCount += 1
        lastFetchAuthentication = authentication
        if fetchDelayNanoseconds > 0 {
            try? await Task.sleep(for: .nanoseconds(fetchDelayNanoseconds))
        }
        if let fetchFailure { throw fetchFailure }
        return releaseResponse
    }

    func downloadAssetData(_ asset: ReleaseAsset, authentication: UpdateAuthentication) async throws -> Data {
        checksumDownloadCount += 1
        return checksumData
    }

    func downloadAssetToFile(
        _ asset: ReleaseAsset,
        authentication: UpdateAuthentication,
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws -> URL {
        zipDownloadCount += 1
        for value in [0.25, 0.68, 1.0] {
            progressValues.append(value)
            await progress(value)
        }
        return archiveURL
    }
}

private actor FakeUpdateInstallerBackend: UpdateInstallerBackend {
    private let stagedInstallation: UpdateStagedInstallation
    private var verifyFailure: UpdateFailure?
    private var scheduleFailure: UpdateFailure?
    private var scheduleDelayNanoseconds: UInt64 = 0
    private(set) var verifyCallCount = 0
    private(set) var scheduleCallCount = 0
    private(set) var lastExpectedSHA256: String?

    init(stagedInstallation: UpdateStagedInstallation) {
        self.stagedInstallation = stagedInstallation
    }

    func setVerifyFailure(_ failure: UpdateFailure?) {
        verifyFailure = failure
    }

    func setScheduleFailure(_ failure: UpdateFailure?) {
        scheduleFailure = failure
    }

    func setScheduleDelay(nanoseconds: UInt64) {
        scheduleDelayNanoseconds = nanoseconds
    }

    func verifyAndStage(update: AvailableUpdate, archiveURL: URL, expectedSHA256: String) async throws -> UpdateStagedInstallation {
        verifyCallCount += 1
        lastExpectedSHA256 = expectedSHA256
        if let verifyFailure { throw verifyFailure }
        return stagedInstallation
    }

    func scheduleInstallation(of stagedInstallation: UpdateStagedInstallation) async throws {
        scheduleCallCount += 1
        if scheduleDelayNanoseconds > 0 {
            try? await Task.sleep(for: .nanoseconds(scheduleDelayNanoseconds))
        }
        if let scheduleFailure { throw scheduleFailure }
    }
}

private actor FakeUpdateAuthProvider: UpdateAuthProvider {
    private var authenticationValue: UpdateAuthentication
    private(set) var authenticationCallCount = 0
    private(set) var savedTokens: [String] = []
    private(set) var clearCallCount = 0

    init(authentication: UpdateAuthentication) {
        authenticationValue = authentication
    }

    func authentication() async -> UpdateAuthentication {
        authenticationCallCount += 1
        return authenticationValue
    }

    func saveToken(_ token: String) async throws {
        savedTokens.append(token)
        authenticationValue = UpdateAuthentication(token: token, source: .keychainToken)
    }

    func clearToken() async throws {
        clearCallCount += 1
        authenticationValue = .none
    }
}
