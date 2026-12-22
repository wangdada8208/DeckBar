import XCTest
@testable import DeckBarCore

final class WebsiteUpdateManifestTests: XCTestCase, @unchecked Sendable {
    private let validSHA = String(repeating: "a", count: 64)

    func testParsesWebsiteManifestAndAutoDetectsFormat() throws {
        let data = manifestJSON(version: "0.12.0", build: 13, sha256: validSHA, size: 123_456)
        let update = try GitHubReleaseParser.parseLatestRelease(data: data, architecture: "arm64")

        XCTAssertEqual(update.version, SemanticVersion(major: 0, minor: 12, patch: 0))
        XCTAssertEqual(update.tagName, "v0.12.0")
        XCTAssertEqual(update.buildNumber, 13)
        XCTAssertEqual(update.expectedSHA256, validSHA)
        XCTAssertNil(update.checksumAsset)
        XCTAssertEqual(update.zipAsset.name, "DeckBar-v0.12.0-arm64.zip")
        XCTAssertEqual(update.zipAsset.sizeBytes, 123_456)
        XCTAssertEqual(update.releaseURL, "https://deckbar.wangdada8208.xyz/downloads/DeckBar-v0.12.0-arm64.dmg")
        XCTAssertNotNil(update.publishedAt)
    }

    func testRejectsInvalidSHA256InWebsiteManifest() {
        let data = manifestJSON(version: "0.12.0", build: 13, sha256: "not-a-valid-hash", size: 123_456)
        XCTAssertThrowsError(try GitHubReleaseParser.parseWebsiteManifest(data: data, architecture: "arm64")) { error in
            XCTAssertEqual(error as? UpdateFailure, .invalidChecksumManifest)
        }
    }

    func testRejectsMissingArchitectureInWebsiteManifest() {
        let data = manifestJSON(version: "0.12.0", build: 13, sha256: validSHA, size: 123_456)
        XCTAssertThrowsError(try GitHubReleaseParser.parseWebsiteManifest(data: data, architecture: "x86_64")) { error in
            XCTAssertEqual(error as? UpdateFailure, .noCompatibleAsset(architecture: "x86_64"))
        }
    }

    func testRejectsPlaintextHTTPZipURLInWebsiteManifest() {
        let data = jsonData([
            "version": "0.12.0",
            "build": 13,
            "publishedAt": "2026-12-19T00:00:00Z",
            "releaseNotes": "Insecure HTTP update",
            "arm64": [
                "dmgUrl": "https://deckbar.wangdada8208.xyz/downloads/DeckBar-v0.12.0-arm64.dmg",
                "zipUrl": "http://deckbar.wangdada8208.xyz/downloads/DeckBar-v0.12.0-arm64.zip",
                "sha256": validSHA,
                "size": 123_456
            ] as [String: Any]
        ])
        XCTAssertThrowsError(try GitHubReleaseParser.parseWebsiteManifest(data: data, architecture: "arm64")) { error in
            XCTAssertEqual(error as? UpdateFailure, .invalidReleasePayload)
        }
    }

    func testAppUpdateConfigResolvesEnvironmentOverride() {
        let config = AppUpdateConfig.default
        XCTAssertEqual(config.resolvedManifestURL(environment: [:]), AppUpdateConfig.defaultWebsiteManifestURL)
        XCTAssertEqual(
            config.resolvedManifestURL(environment: ["DECKBAR_UPDATE_MANIFEST_URL": "http://localhost:8787/api/updates/latest.json"]),
            "http://localhost:8787/api/updates/latest.json"
        )
    }

    func testAppUpdateConfigGitHubHostAndAuthenticationRequirement() {
        XCTAssertTrue(AppUpdateConfig.isGitHubHost("api.github.com"))
        XCTAssertTrue(AppUpdateConfig.isGitHubHost("API.GITHUB.COM"))
        XCTAssertTrue(AppUpdateConfig.isGitHubHost("github.com"))
        XCTAssertTrue(AppUpdateConfig.isGitHubHost("GitHub.com"))
        XCTAssertFalse(AppUpdateConfig.isGitHubHost("deckbar.wangdada8208.xyz"))
        XCTAssertFalse(AppUpdateConfig.isGitHubHost("evil-github.com"))
        XCTAssertFalse(AppUpdateConfig.isGitHubHost(nil))

        let config = AppUpdateConfig.default
        XCTAssertFalse(config.requiresAuthentication(environment: [:]))
        XCTAssertFalse(
            config.requiresAuthentication(environment: ["DECKBAR_UPDATE_MANIFEST_URL": "http://localhost:8787/api/updates/latest.json"])
        )
        XCTAssertTrue(
            config.requiresAuthentication(environment: ["DECKBAR_UPDATE_MANIFEST_URL": "https://api.github.com/repos/wangdada8208/DeckBar/releases/latest"])
        )
        XCTAssertTrue(
            config.requiresAuthentication(environment: ["DECKBAR_UPDATE_MANIFEST_URL": "https://GITHUB.COM/wangdada8208/DeckBar/releases/latest"])
        )
        XCTAssertTrue(AppUpdateConfig(manifestURL: nil).requiresAuthentication(environment: [:]))
        XCTAssertTrue(AppUpdateConfig(manifestURL: "https://example.com:notaport/latest.json").requiresAuthentication(environment: [:]))
    }

    func testUpdaterInstallsFromWebsiteManifestWithoutChecksumAssetDownload() async {
        let data = manifestJSON(version: "0.12.0", build: 13, sha256: validSHA, size: 42_000)
        let network = MockManifestNetwork(response: UpdateHTTPResponse(statusCode: 200, data: data))
        let installer = MockManifestInstaller()
        let auth = MockManifestAuth()
        let service = AppUpdaterService(
            currentVersion: SemanticVersion(major: 0, minor: 11, patch: 0),
            architecture: "arm64",
            networkBackend: network,
            installerBackend: installer,
            authProvider: auth
        )

        let found = await service.checkForUpdates(manual: true)
        XCTAssertTrue(found)
        let installed = await service.installAvailableUpdate()
        XCTAssertTrue(installed)

        let assetDataCalls = await network.assetDataCalls
        let lastSHA = await installer.lastSHA
        let authCalls = await auth.authenticationCallCount
        let lastFetchAuth = await network.lastFetchAuthentication
        let lastDownloadAuth = await network.lastDownloadAuthentication
        XCTAssertEqual(assetDataCalls, 0)
        XCTAssertEqual(lastSHA, validSHA)
        XCTAssertEqual(authCalls, 0)
        XCTAssertEqual(lastFetchAuth, UpdateAuthentication.none)
        XCTAssertEqual(lastDownloadAuth, UpdateAuthentication.none)
    }

    func testUpdaterPreventsDowngradeFromWebsiteManifest() async {
        let data = manifestJSON(version: "0.10.0", build: 10, sha256: validSHA, size: 42_000)
        let network = MockManifestNetwork(response: UpdateHTTPResponse(statusCode: 200, data: data))
        let service = AppUpdaterService(
            currentVersion: SemanticVersion(major: 0, minor: 11, patch: 0),
            architecture: "arm64",
            networkBackend: network,
            installerBackend: MockManifestInstaller(),
            authProvider: MockManifestAuth()
        )

        let found = await service.checkForUpdates(manual: true)
        XCTAssertFalse(found)
        guard case .upToDate = await service.state else {
            XCTFail("Expected upToDate for older manifest version")
            return
        }
    }

    func testFallsBackToSafeZipNameForDotSegmentsAndNonZipURLs() throws {
        let unsafeURLs = [
            "https://deckbar.wangdada8208.xyz/downloads/..",
            "https://deckbar.wangdada8208.xyz/downloads/.",
            "https://deckbar.wangdada8208.xyz/",
            "https://deckbar.wangdada8208.xyz/downloads/",
            "https://deckbar.wangdada8208.xyz/download?channel=stable",
            "https://deckbar.wangdada8208.xyz/downloads/DeckBar-v0.12.0-arm64.zip/"
        ]

        for unsafeURL in unsafeURLs {
            let data = manifestJSON(version: "0.12.0", build: 13, sha256: validSHA, size: 123_456, zipUrl: unsafeURL)
            let update = try GitHubReleaseParser.parseWebsiteManifest(data: data, architecture: "arm64")
            XCTAssertEqual(update.zipAsset.name, "DeckBar-v0.12.0-arm64.zip", "Failed for zipUrl: \(unsafeURL)")
        }
    }

    func testPreservesSafeZipNameWithQueryString() throws {
        let url = "https://deckbar.wangdada8208.xyz/downloads/DeckBar-custom-arm64.zip?token=abc"
        let data = manifestJSON(version: "0.12.0", build: 13, sha256: validSHA, size: 123_456, zipUrl: url)
        let update = try GitHubReleaseParser.parseWebsiteManifest(data: data, architecture: "arm64")
        XCTAssertEqual(update.zipAsset.name, "DeckBar-custom-arm64.zip")
    }

    private func manifestJSON(
        version: String,
        build: Int,
        sha256: String,
        size: Int64,
        zipUrl: String? = nil
    ) -> Data {
        jsonData([
            "version": version,
            "build": build,
            "publishedAt": "2026-12-19T00:00:00Z",
            "releaseNotes": "Unified website update",
            "arm64": [
                "dmgUrl": "https://deckbar.wangdada8208.xyz/downloads/DeckBar-v\(version)-arm64.dmg",
                "zipUrl": zipUrl ?? "https://deckbar.wangdada8208.xyz/downloads/DeckBar-v\(version)-arm64.zip",
                "sha256": sha256,
                "size": size
            ] as [String: Any]
        ])
    }
}

private actor MockManifestNetwork: UpdateNetworkBackend {
    let response: UpdateHTTPResponse
    private(set) var assetDataCalls = 0
    private(set) var lastFetchAuthentication: UpdateAuthentication?
    private(set) var lastDownloadAuthentication: UpdateAuthentication?

    init(response: UpdateHTTPResponse) {
        self.response = response
    }

    func fetchLatestRelease(config: AppUpdateConfig, authentication: UpdateAuthentication) async throws -> UpdateHTTPResponse {
        lastFetchAuthentication = authentication
        return response
    }

    func downloadAssetData(_ asset: ReleaseAsset, authentication: UpdateAuthentication) async throws -> Data {
        assetDataCalls += 1
        throw UpdateFailure.checksumManifestMissing
    }

    func downloadAssetToFile(
        _ asset: ReleaseAsset,
        authentication: UpdateAuthentication,
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws -> URL {
        lastDownloadAuthentication = authentication
        await progress(1.0)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("manifest-test-\(UUID().uuidString).zip")
        try Data("zip".utf8).write(to: url)
        return url
    }
}

private actor MockManifestInstaller: UpdateInstallerBackend {
    private(set) var lastSHA: String?

    func verifyAndStage(update: AvailableUpdate, archiveURL: URL, expectedSHA256: String) async throws -> UpdateStagedInstallation {
        lastSHA = expectedSHA256
        return UpdateStagedInstallation(
            version: update.version,
            archiveURL: archiveURL,
            stagingDirectoryURL: archiveURL.deletingLastPathComponent(),
            stagedAppURL: archiveURL
        )
    }

    func scheduleInstallation(of stagedInstallation: UpdateStagedInstallation) async throws {}
}

private actor MockManifestAuth: UpdateAuthProvider {
    private(set) var authenticationCallCount = 0

    func authentication() async -> UpdateAuthentication {
        authenticationCallCount += 1
        return .none
    }

    func saveToken(_ token: String) async throws {}
    func clearToken() async throws {}
}
