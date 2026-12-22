import XCTest

@testable import DeckBarCore

final class GitHubReleaseParserTests: XCTestCase {
    func testParsesLatestReleaseAndChoosesArm64Zip() throws {
        let update = try GitHubReleaseParser.parseLatestRelease(data: releaseJSON(), architecture: "arm64")

        XCTAssertEqual(update.version, SemanticVersion(parsing: "0.3.0"))
        XCTAssertEqual(update.tagName, "v0.3.0")
        XCTAssertEqual(update.zipAsset.name, "DeckBar-v0.3.0-arm64.zip")
        XCTAssertEqual(update.checksumAsset?.name, "SHA256SUMS.txt")
        XCTAssertEqual(update.releaseURL, "https://github.com/wangdada8208/DeckBar/releases/tag/v0.3.0")
        XCTAssertEqual(update.releaseNotes, "更稳定的更新")
        XCTAssertNotNil(update.publishedAt)
    }

    func testChoosesX86ZipWhenRunningOnX86() throws {
        let json = releaseJSON(assetNames: [
            "DeckBar-v0.3.0-arm64.zip",
            "DeckBar-v0.3.0-x86_64.zip",
            "SHA256SUMS.txt"
        ])
        let update = try GitHubReleaseParser.parseLatestRelease(data: json, architecture: "x86_64")
        XCTAssertEqual(update.zipAsset.name, "DeckBar-v0.3.0-x86_64.zip")
    }

    func testIgnoresDMGWhenChoosingInstallAsset() throws {
        let json = releaseJSON(assetNames: [
            "DeckBar-v0.3.0-arm64.dmg",
            "DeckBar-v0.3.0-arm64.zip",
            "SHA256SUMS.txt"
        ])
        let update = try GitHubReleaseParser.parseLatestRelease(data: json, architecture: "arm64")
        XCTAssertEqual(update.zipAsset.name, "DeckBar-v0.3.0-arm64.zip")
    }

    func testMissingCompatibleZipThrowsArchitectureError() {
        let json = releaseJSON(assetNames: ["DeckBar-v0.3.0-x86_64.zip", "SHA256SUMS.txt"])
        XCTAssertThrowsError(try GitHubReleaseParser.parseLatestRelease(data: json, architecture: "arm64")) { error in
            XCTAssertEqual(error as? UpdateFailure, .noCompatibleAsset(architecture: "arm64"))
        }
    }

    func testMalformedReleasePayloadThrowsClearError() {
        XCTAssertThrowsError(try GitHubReleaseParser.parseLatestRelease(data: Data("[]".utf8))) { error in
            XCTAssertEqual(error as? UpdateFailure, .invalidReleasePayload)
        }
    }

    func testInvalidTagThrowsVersionError() {
        XCTAssertThrowsError(
            try GitHubReleaseParser.parseLatestRelease(data: releaseJSON(tagName: "next"), architecture: "arm64")
        ) { error in
            XCTAssertEqual(error as? UpdateFailure, .invalidReleaseVersion("next"))
        }
    }

    func testParsesChecksumForExactFileName() throws {
        let hash = String(repeating: "a", count: 64)
        let text = "\(hash)  DeckBar-v0.3.0-arm64.zip\n\(String(repeating: "b", count: 64))  DeckBar-v0.3.0-arm64.dmg\n"
        let parsed = try GitHubReleaseParser.parseSHA256Sums(text, fileName: "DeckBar-v0.3.0-arm64.zip")
        XCTAssertEqual(parsed, hash)
    }

    func testParsesChecksumWithBinaryMarkerAndUppercaseHex() throws {
        let uppercase = String(repeating: "A", count: 64)
        let parsed = try GitHubReleaseParser.parseSHA256Sums(
            "\(uppercase) *DeckBar-v0.3.0-arm64.zip", fileName: "DeckBar-v0.3.0-arm64.zip")
        XCTAssertEqual(parsed, uppercase.lowercased())
    }

    func testMissingChecksumEntryThrows() {
        let text = "\(String(repeating: "a", count: 64))  other.zip\n"
        XCTAssertThrowsError(try GitHubReleaseParser.parseSHA256Sums(text, fileName: "DeckBar-v0.3.0-arm64.zip")) {
            error in
            XCTAssertEqual(error as? UpdateFailure, .checksumMissing(fileName: "DeckBar-v0.3.0-arm64.zip"))
        }
    }

    func testMalformedChecksumForTargetThrows() {
        XCTAssertThrowsError(
            try GitHubReleaseParser.parseSHA256Sums(
                "not-a-hash  DeckBar-v0.3.0-arm64.zip", fileName: "DeckBar-v0.3.0-arm64.zip")
        ) { error in
            XCTAssertEqual(error as? UpdateFailure, .invalidChecksumManifest)
        }
    }

    func testHTTPStatusMappingForPrivateRepositoryFailures() {
        XCTAssertEqual(GitHubReleaseParser.failure(forHTTPStatus: 401), .unauthorizedPrivateRepository)
        XCTAssertEqual(GitHubReleaseParser.failure(forHTTPStatus: 403), .unauthorizedPrivateRepository)
        XCTAssertEqual(GitHubReleaseParser.failure(forHTTPStatus: 404), .releaseNotFound)
        XCTAssertNil(GitHubReleaseParser.failure(forHTTPStatus: 200))
    }

    func testRateLimitBodyIsRecognized() {
        let body = Data("{\"message\":\"API rate limit exceeded\"}".utf8)
        XCTAssertEqual(GitHubReleaseParser.failure(forHTTPStatus: 403, responseBody: body), .apiRateLimited)
    }

    private func releaseJSON(
        tagName: String = "v0.3.0",
        assetNames: [String] = ["DeckBar-v0.3.0-arm64.zip", "SHA256SUMS.txt"]
    ) -> Data {
        let assets = assetNames.enumerated().map { index, name in
            [
                "id": index + 1,
                "name": name,
                "url": "https://api.github.com/repos/wangdada8208/DeckBar/releases/assets/\(index + 1)",
                "browser_download_url": "https://github.com/wangdada8208/DeckBar/releases/download/v0.3.0/\(name)",
                "size": name.hasSuffix(".zip") ? 4_000_000 : 180
            ] as [String: Any]
        }
        return jsonData([
            "tag_name": tagName,
            "html_url": "https://github.com/wangdada8208/DeckBar/releases/tag/v0.3.0",
            "body": "更稳定的更新",
            "published_at": "2026-12-02T12:00:00Z",
            "assets": assets
        ])
    }
}
