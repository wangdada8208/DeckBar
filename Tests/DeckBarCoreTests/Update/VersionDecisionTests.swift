import XCTest
@testable import DeckBarCore

/// Version decisions exercised against the exact manifest currently served by
/// the production update feed and against the local 0.13.5 candidate manifest.
final class VersionDecisionTests: XCTestCase, @unchecked Sendable {
    // Captured from GET https://deckbar.wangdada8208.xyz/api/updates/latest.json
    // on 2026-12-30 (production feed serves 0.13.4 build 18).
    private let productionManifest = """
    {
      "version": "0.13.4",
      "build": 18,
      "publishedAt": "2026-12-29T22:06:24Z",
      "releaseNotes": "DeckBar v0.13.4（build 18）：修复面板无法通过点击外部区域关闭的问题，并调整面板交互以适配非激活窗口表面；保持免费版与 Pro 版共用同一安装包、Developer ID 签名与官网统一更新源。",
      "arm64": {
        "dmgUrl": "https://deckbar.wangdada8208.xyz/downloads/DeckBar-v0.13.4-arm64.dmg",
        "zipUrl": "https://deckbar.wangdada8208.xyz/downloads/DeckBar-v0.13.4-arm64.zip",
        "sha256": "560ad1a2d32662295111956ba56b864210a95d901c3a6a8a7af8bb6ad7839610",
        "size": 6825014
      }
    }
    """

    private let candidateManifest = """
    {
      "version": "0.13.5",
      "build": 19,
      "publishedAt": "2026-12-30T00:00:00Z",
      "releaseNotes": "DeckBar v0.13.5 (build 19): 扩展三档麦克风调度至蓝牙、有线 3.5mm 及 USB-C/USB 耳机。",
      "arm64": {
        "dmgUrl": "https://deckbar.wangdada8208.xyz/downloads/DeckBar-v0.13.5-arm64.dmg",
        "zipUrl": "https://deckbar.wangdada8208.xyz/downloads/DeckBar-v0.13.5-arm64.zip",
        "sha256": "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc",
        "size": 6825014
      }
    }
    """

    private func service(
        currentVersion: String,
        manifest: String,
        config: AppUpdateConfig = .default
    ) -> AppUpdaterService {
        AppUpdaterService(
            config: config,
            currentVersion: SemanticVersion(parsing: currentVersion)!,
            architecture: "arm64",
            networkBackend: ManifestStubNetwork(manifest: Data(manifest.utf8)),
            installerBackend: NeverCalledInstaller(),
            authProvider: NoAuthProvider()
        )
    }

    func testProductionManifestDoesNotOfferUpdateToCurrentRelease() async {
        let service = service(currentVersion: "0.13.4", manifest: productionManifest)
        let found = await service.checkForUpdates(manual: true)

        XCTAssertFalse(found)
        let state = await service.state
        guard case .upToDate = state else {
            XCTFail("Expected upToDate, got \(state)")
            return
        }
    }

    func testBuildOnlyBumpIsNotOfferedForSameVersion() async {
        let higherBuild = productionManifest.replacingOccurrences(of: "\"build\": 18", with: "\"build\": 19")
        let service = service(currentVersion: "0.13.4", manifest: higherBuild)
        let found = await service.checkForUpdates(manual: true)

        XCTAssertFalse(found, "Updater compares semantic version only; 0.13.4 build 19 is not offered to 0.13.4")
        let state = await service.state
        guard case .upToDate = state else {
            XCTFail("Expected upToDate, got \(state)")
            return
        }
    }

    func testHigherCandidateVersionIsDiscoverable() async {
        let service = service(currentVersion: "0.13.4", manifest: candidateManifest)
        let found = await service.checkForUpdates(manual: true)

        XCTAssertTrue(found)
        guard case .available(let update) = await service.state else {
            XCTFail("Expected available state")
            return
        }
        XCTAssertEqual(update.version, SemanticVersion(major: 0, minor: 13, patch: 5))
        XCTAssertEqual(update.buildNumber, 19)
        XCTAssertEqual(update.tagName, "v0.13.5")
        XCTAssertEqual(update.expectedSHA256, String(repeating: "c", count: 64))
        XCTAssertEqual(update.zipAsset.name, "DeckBar-v0.13.5-arm64.zip")
        XCTAssertEqual(update.releaseURL, "https://deckbar.wangdada8208.xyz/downloads/DeckBar-v0.13.5-arm64.dmg")
        XCTAssertTrue(update.releaseNotes.contains("0.13.5"))
    }

    func testCandidateClientTreatsCandidateReleaseAsUpToDate() async {
        let service = service(currentVersion: "0.13.5", manifest: candidateManifest)
        let found = await service.checkForUpdates(manual: true)

        XCTAssertFalse(found)
        guard case .upToDate = await service.state else {
            XCTFail("Expected upToDate for candidate client")
            return
        }
    }

    func testCandidateClientTreatsProductionManifestAsOlder() async {
        let service = service(currentVersion: "0.13.5", manifest: productionManifest)
        let found = await service.checkForUpdates(manual: true)

        XCTAssertFalse(found)
        guard case .upToDate = await service.state else {
            XCTFail("Expected upToDate for older production manifest")
            return
        }
    }

    func testWebsiteFeedDoesNotRequireAuthentication() {
        let config = AppUpdateConfig.default
        XCTAssertEqual(
            config.resolvedManifestURL(environment: [:]),
            "https://deckbar.wangdada8208.xyz/api/updates/latest.json"
        )
        XCTAssertFalse(config.requiresAuthentication(environment: [:]))
    }
}

private actor ManifestStubNetwork: UpdateNetworkBackend {
    let response: UpdateHTTPResponse

    init(manifest: Data) {
        response = UpdateHTTPResponse(statusCode: 200, data: manifest)
    }

    func fetchLatestRelease(config: AppUpdateConfig, authentication: UpdateAuthentication) async throws -> UpdateHTTPResponse {
        response
    }

    func downloadAssetData(_ asset: ReleaseAsset, authentication: UpdateAuthentication) async throws -> Data {
        throw UpdateFailure.downloadFailed
    }

    func downloadAssetToFile(
        _ asset: ReleaseAsset,
        authentication: UpdateAuthentication,
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws -> URL {
        throw UpdateFailure.downloadFailed
    }
}

private struct NeverCalledInstaller: UpdateInstallerBackend {
    func verifyAndStage(update: AvailableUpdate, archiveURL: URL, expectedSHA256: String) async throws -> UpdateStagedInstallation {
        throw UpdateFailure.installFailed("not used in version decision tests")
    }

    func scheduleInstallation(of stagedInstallation: UpdateStagedInstallation) async throws {
        throw UpdateFailure.installFailed("not used in version decision tests")
    }
}

private struct NoAuthProvider: UpdateAuthProvider {
    func authentication() async -> UpdateAuthentication { .none }
    func saveToken(_ token: String) async throws {}
    func clearToken() async throws {}
}
