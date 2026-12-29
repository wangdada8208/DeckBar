import XCTest
@testable import DeckBarCore

/// Version decisions exercised against the exact manifest currently served by
/// the production update feed and against the local 0.13.4 candidate manifest.
final class VersionDecisionTests: XCTestCase, @unchecked Sendable {
    // Captured from GET https://deckbar.wangdada8208.xyz/api/updates/latest.json
    // on 2026-12-29 (production feed still serves 0.13.3 build 17).
    private let productionManifest = """
    {
      "version": "0.13.3",
      "build": 17,
      "publishedAt": "2026-12-25T06:16:21Z",
      "releaseNotes": "DeckBar v0.13.3",
      "arm64": {
        "dmgUrl": "https://deckbar.wangdada8208.xyz/downloads/DeckBar-v0.13.3-arm64.dmg",
        "zipUrl": "https://deckbar.wangdada8208.xyz/downloads/DeckBar-v0.13.3-arm64.zip",
        "sha256": "81706763c528fc82e850b6318a259548fe8a7a1f68b2943f74405d3169ccee74",
        "size": 6769007
      }
    }
    """

    private let candidateManifest = """
    {
      "version": "0.13.4",
      "build": 18,
      "publishedAt": "2026-12-29T00:00:00Z",
      "releaseNotes": "DeckBar v0.13.4 (build 18): 修复面板点按外部区域不关闭及面板交互问题。",
      "arm64": {
        "dmgUrl": "https://deckbar.wangdada8208.xyz/downloads/DeckBar-v0.13.4-arm64.dmg",
        "zipUrl": "https://deckbar.wangdada8208.xyz/downloads/DeckBar-v0.13.4-arm64.zip",
        "sha256": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
        "size": 6769007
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
        let service = service(currentVersion: "0.13.3", manifest: productionManifest)
        let found = await service.checkForUpdates(manual: true)

        XCTAssertFalse(found)
        let state = await service.state
        guard case .upToDate = state else {
            XCTFail("Expected upToDate, got \(state)")
            return
        }
    }

    func testBuildOnlyBumpIsNotOfferedForSameVersion() async {
        let higherBuild = productionManifest.replacingOccurrences(of: "\"build\": 17", with: "\"build\": 18")
        let service = service(currentVersion: "0.13.3", manifest: higherBuild)
        let found = await service.checkForUpdates(manual: true)

        XCTAssertFalse(found, "Updater compares semantic version only; 0.13.3 build 18 is not offered to 0.13.3")
        let state = await service.state
        guard case .upToDate = state else {
            XCTFail("Expected upToDate, got \(state)")
            return
        }
    }

    func testHigherCandidateVersionIsDiscoverable() async {
        let service = service(currentVersion: "0.13.3", manifest: candidateManifest)
        let found = await service.checkForUpdates(manual: true)

        XCTAssertTrue(found)
        guard case .available(let update) = await service.state else {
            XCTFail("Expected available state")
            return
        }
        XCTAssertEqual(update.version, SemanticVersion(major: 0, minor: 13, patch: 4))
        XCTAssertEqual(update.buildNumber, 18)
        XCTAssertEqual(update.tagName, "v0.13.4")
        XCTAssertEqual(update.expectedSHA256, String(repeating: "b", count: 64))
        XCTAssertEqual(update.zipAsset.name, "DeckBar-v0.13.4-arm64.zip")
        XCTAssertEqual(update.releaseURL, "https://deckbar.wangdada8208.xyz/downloads/DeckBar-v0.13.4-arm64.dmg")
        XCTAssertTrue(update.releaseNotes.contains("0.13.4"))
    }

    func testCandidateClientTreatsCandidateReleaseAsUpToDate() async {
        let service = service(currentVersion: "0.13.4", manifest: candidateManifest)
        let found = await service.checkForUpdates(manual: true)

        XCTAssertFalse(found)
        guard case .upToDate = await service.state else {
            XCTFail("Expected upToDate for candidate client")
            return
        }
    }

    func testCandidateClientTreatsProductionManifestAsOlder() async {
        let service = service(currentVersion: "0.13.4", manifest: productionManifest)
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
