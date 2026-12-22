import XCTest
@testable import DeckBarCore

final class PowerHelperCodeSigningPolicyTests: XCTestCase {
    func testValidTeamIDProducesAnchoredDeveloperIDRequirementInReleaseBuild() {
        let requirement = PowerHelperCodeSigningPolicy.connectionCodeSigningRequirement(
            bundleIdentifier: PowerHelperCodeSigningPolicy.deckBarBundleIdentifier,
            teamIdentifier: "AB12CD34EF",
            isDebugBuild: false
        )

        XCTAssertEqual(
            requirement,
            "anchor apple generic and identifier \"com.wangdada8208.deckbar\" and certificate leaf[subject.OU] = \"AB12CD34EF\" and certificate 1[field.1.2.840.113635.100.6.2.6] /* exists */ and certificate leaf[field.1.2.840.113635.100.6.1.13] /* exists */"
        )
    }

    func testValidTeamIDProducesAnchoredDeveloperIDRequirementInDebugBuild() {
        let requirement = PowerHelperCodeSigningPolicy.connectionCodeSigningRequirement(
            bundleIdentifier: PowerHelperCodeSigningPolicy.deckBarBundleIdentifier,
            teamIdentifier: "9876543210",
            isDebugBuild: true
        )

        XCTAssertEqual(
            requirement,
            "anchor apple generic and identifier \"com.wangdada8208.deckbar\" and certificate leaf[subject.OU] = \"9876543210\" and certificate 1[field.1.2.840.113635.100.6.2.6] /* exists */ and certificate leaf[field.1.2.840.113635.100.6.1.13] /* exists */"
        )
    }

    func testMissingOrEmptyTeamIDFailsClosedInReleaseBuild() {
        XCTAssertNil(
            PowerHelperCodeSigningPolicy.connectionCodeSigningRequirement(
                teamIdentifier: nil,
                isDebugBuild: false
            )
        )
        XCTAssertNil(
            PowerHelperCodeSigningPolicy.connectionCodeSigningRequirement(
                teamIdentifier: "",
                isDebugBuild: false
            )
        )
    }

    func testMissingOrEmptyTeamIDAllowsIdentifierOnlyFallbackInDebugBuild() {
        XCTAssertEqual(
            PowerHelperCodeSigningPolicy.connectionCodeSigningRequirement(
                teamIdentifier: nil,
                isDebugBuild: true
            ),
            "identifier \"com.wangdada8208.deckbar\""
        )
        XCTAssertEqual(
            PowerHelperCodeSigningPolicy.connectionCodeSigningRequirement(
                teamIdentifier: "",
                isDebugBuild: true
            ),
            "identifier \"com.wangdada8208.deckbar\""
        )
    }

    func testInvalidTeamIDsFailClosedInReleaseAndDebugBuilds() {
        let invalidTeamIDs = [
            "ab12cd34ef",          // lowercase
            "AB12CD34E",           // too short (9 chars)
            "AB12CD34EFG",         // too long (11 chars)
            "AB12CD-4EF",          // hyphen
            "AB12CD 4EF",          // whitespace
            "AB12\" or true",      // syntax injection attempt
            "AB12CD34E\n",         // newline
            "AB12CD34E５"          // non-ASCII fullwidth digit
        ]

        for teamID in invalidTeamIDs {
            XCTAssertFalse(
                PowerHelperCodeSigningPolicy.isValidTeamIdentifier(teamID),
                "Expected team ID '\(teamID)' to be rejected"
            )
            XCTAssertNil(
                PowerHelperCodeSigningPolicy.connectionCodeSigningRequirement(
                    teamIdentifier: teamID,
                    isDebugBuild: false
                ),
                "Expected release build to fail closed for invalid team ID '\(teamID)'"
            )
            XCTAssertNil(
                PowerHelperCodeSigningPolicy.connectionCodeSigningRequirement(
                    teamIdentifier: teamID,
                    isDebugBuild: true
                ),
                "Expected debug build to fail closed for malformed team ID '\(teamID)'"
            )
        }
    }

    func testInvalidBundleIdentifierFailsClosed() {
        let invalidBundleIDs = [
            "",
            "com.wangdada8208.deckbar\" or true",
            "com.wangdada8208 deckbar",
            "com.wangdada8208.deckbar\n"
        ]

        for bundleID in invalidBundleIDs {
            XCTAssertNil(
                PowerHelperCodeSigningPolicy.connectionCodeSigningRequirement(
                    bundleIdentifier: bundleID,
                    teamIdentifier: "AB12CD34EF",
                    isDebugBuild: false
                )
            )
            XCTAssertNil(
                PowerHelperCodeSigningPolicy.connectionCodeSigningRequirement(
                    bundleIdentifier: bundleID,
                    teamIdentifier: nil,
                    isDebugBuild: true
                )
            )
        }
    }
}
