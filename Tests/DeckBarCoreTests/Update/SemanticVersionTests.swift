import XCTest

@testable import DeckBarCore

final class SemanticVersionTests: XCTestCase {
    func testParsesVersionWithLeadingV() {
        let version = SemanticVersion(parsing: "v0.3.0")
        XCTAssertEqual(version?.major, 0)
        XCTAssertEqual(version?.minor, 3)
        XCTAssertEqual(version?.patch, 0)
        XCTAssertEqual(version?.prereleaseIdentifiers, [])
    }

    func testParsesVersionWithoutLeadingV() {
        XCTAssertEqual(SemanticVersion(parsing: "1.2.3")?.description, "1.2.3")
    }

    func testParsesPrereleaseIdentifiers() {
        let version = SemanticVersion(parsing: "1.0.0-beta.1")
        XCTAssertEqual(version?.prereleaseIdentifiers, ["beta", "1"])
        XCTAssertEqual(version?.description, "1.0.0-beta.1")
        XCTAssertTrue(version?.isPrerelease == true)
    }

    func testBuildMetadataIsAcceptedButIgnoredForOrdering() {
        let plain = SemanticVersion(parsing: "1.0.0")
        let withBuild = SemanticVersion(parsing: "1.0.0+build.42")
        XCTAssertNotNil(withBuild)
        XCTAssertEqual(plain, withBuild)
        XCTAssertFalse(plain! < withBuild!)
        XCTAssertFalse(withBuild! < plain!)
    }

    func testRejectsMalformedCoreVersions() {
        XCTAssertNil(SemanticVersion(parsing: "1.2"))
        XCTAssertNil(SemanticVersion(parsing: "1.2.3.4"))
        XCTAssertNil(SemanticVersion(parsing: "1.02.3"))
        XCTAssertNil(SemanticVersion(parsing: "a.b.c"))
    }

    func testRejectsMalformedPrerelease() {
        XCTAssertNil(SemanticVersion(parsing: "1.0.0-"))
        XCTAssertNil(SemanticVersion(parsing: "1.0.0-beta..1"))
        XCTAssertNil(SemanticVersion(parsing: "1.0.0-01"))
    }

    func testMajorMinorPatchOrdering() {
        XCTAssertTrue(SemanticVersion(parsing: "0.2.9")! < SemanticVersion(parsing: "0.3.0")!)
        XCTAssertTrue(SemanticVersion(parsing: "0.3.0")! < SemanticVersion(parsing: "1.0.0")!)
        XCTAssertTrue(SemanticVersion(parsing: "1.0.1")! > SemanticVersion(parsing: "1.0.0")!)
    }

    func testReleaseIsGreaterThanPrerelease() {
        XCTAssertTrue(SemanticVersion(parsing: "1.0.0-beta.1")! < SemanticVersion(parsing: "1.0.0")!)
        XCTAssertTrue(SemanticVersion(parsing: "1.0.0")! > SemanticVersion(parsing: "1.0.0-rc.1")!)
    }

    func testNumericPrereleaseOrdering() {
        XCTAssertTrue(SemanticVersion(parsing: "1.0.0-beta.2")! < SemanticVersion(parsing: "1.0.0-beta.10")!)
    }

    func testNumericPrereleaseIsLessThanAlphanumeric() {
        XCTAssertTrue(SemanticVersion(parsing: "1.0.0-1")! < SemanticVersion(parsing: "1.0.0-alpha")!)
    }

    func testShorterPrereleaseListIsLessWhenPrefixMatches() {
        XCTAssertTrue(SemanticVersion(parsing: "1.0.0-beta")! < SemanticVersion(parsing: "1.0.0-beta.1")!)
    }

    func testCodableRoundTripUsesCanonicalString() throws {
        let version = try XCTUnwrap(SemanticVersion(parsing: "v1.2.3-beta.1"))
        let encoded = try JSONEncoder().encode(version)
        XCTAssertEqual(String(data: encoded, encoding: .utf8), "\"1.2.3-beta.1\"")
        let decoded = try JSONDecoder().decode(SemanticVersion.self, from: encoded)
        XCTAssertEqual(decoded, version)
    }
}
