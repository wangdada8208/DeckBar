import Foundation
import XCTest
@testable import DeckBarCore

final class DiagnosticReportBuilderTests: XCTestCase {
    func testBuildsReportWithAllRequiredSections() {
        let generatedAt = Date(timeIntervalSince1970: 1_766_399_400) // 2025-12-22T10:30:00Z
        let checkedAt = Date(timeIntervalSince1970: 1_766_398_800)
        let input = DiagnosticReportInput(
            generatedAt: generatedAt,
            appVersion: "v0.12.0 (build 13)",
            macOSVersion: "Version 15.2 (Build 24C101)",
            architecture: "arm64",
            displays: [
                DiagnosticDisplaySummary(
                    name: "Built-in Display",
                    isBuiltIn: true,
                    isOnline: true,
                    controlMode: .appleNative,
                    supportsVolume: true
                ),
                DiagnosticDisplaySummary(
                    name: "LG UltraFine",
                    isBuiltIn: false,
                    isOnline: true,
                    controlMode: .ddcHardware,
                    supportsVolume: false
                )
            ],
            isAccessibilityTrusted: true,
            launchAtLogin: true,
            isProUnlocked: true,
            updateState: .upToDate(checkedAt: checkedAt),
            updateAuthSource: .none,
            activeErrors: [
                DiagnosticErrorEntry(source: "display", message: "DDC read timeout"),
                DiagnosticErrorEntry(source: "usbc", message: "IORegistry unavailable")
            ]
        )

        let report = DiagnosticReportBuilder.build(input)

        XCTAssertTrue(report.contains("# DeckBar Diagnostic Report"))
        XCTAssertTrue(report.contains("App Version: v0.12.0 (build 13)"))
        XCTAssertTrue(report.contains("macOS Version: Version 15.2 (Build 24C101)"))
        XCTAssertTrue(report.contains("Architecture: arm64"))
        XCTAssertTrue(report.contains("License Tier: Pro"))
        XCTAssertTrue(report.contains("Accessibility Trusted: Yes"))
        XCTAssertTrue(report.contains("Launch at Login: Enabled"))
        XCTAssertTrue(report.contains("## Displays (2)"))
        XCTAssertTrue(report.contains("Built-in Display [built-in, online, mode: appleNative, volume: yes]"))
        XCTAssertTrue(report.contains("LG UltraFine [external, online, mode: ddcHardware, volume: no]"))
        XCTAssertTrue(report.contains("Update State: upToDate"))
        XCTAssertTrue(report.contains("Update Auth Source: none"))
        XCTAssertTrue(report.contains("[display] DDC read timeout"))
        XCTAssertTrue(report.contains("[usbc] IORegistry unavailable"))
        XCTAssertTrue(report.contains("Excluded: license keys, GitHub tokens, clipboard history"))
    }

    func testBuildsReportWithEmptyDisplaysAndNoErrors() {
        let input = DiagnosticReportInput(
            generatedAt: Date(timeIntervalSince1970: 1_766_399_400),
            appVersion: "v0.12.0",
            macOSVersion: "Version 14.6",
            architecture: "x86_64",
            displays: [],
            isAccessibilityTrusted: false,
            launchAtLogin: false,
            isProUnlocked: false,
            updateState: .idle,
            updateAuthSource: .none,
            activeErrors: [DiagnosticErrorEntry(source: "general", message: "   ")]
        )

        let report = DiagnosticReportBuilder.build(input)

        XCTAssertTrue(report.contains("License Tier: Free"))
        XCTAssertTrue(report.contains("Accessibility Trusted: No"))
        XCTAssertTrue(report.contains("Launch at Login: Disabled"))
        XCTAssertTrue(report.contains("## Displays (0)"))
        XCTAssertTrue(report.contains("- None detected"))
        XCTAssertTrue(report.contains("## Active Errors\n- None"))
    }

    func testRedactsLicenseKeysGitHubTokensAndBearerSecrets() {
        let fakeLicense = "DECKBAR-PRO-eyJ2IjoxfQ.signature1234567890"
        let fakeClassicPAT = "ghp_1234567890abcdefghijklmnopqrstuvwxyz"
        let fakeFineGrainedPAT = "github_pat_11ABCDEFG_1234567890abcdefghijklmnopqrstuvwxyz"
        let fakeBearer = "Bearer super-secret-bearer-token-9999"
        let customSecret = "my-custom-secret-value"

        let input = DiagnosticReportInput(
            generatedAt: Date(timeIntervalSince1970: 1_766_399_400),
            appVersion: "v0.12.0",
            macOSVersion: "Version 15.2",
            architecture: "arm64",
            displays: [],
            isAccessibilityTrusted: false,
            launchAtLogin: false,
            isProUnlocked: false,
            updateState: .failed(message: "Auth failed with \(fakeClassicPAT) and \(fakeFineGrainedPAT)"),
            updateAuthSource: .fileToken,
            activeErrors: [
                DiagnosticErrorEntry(source: "license", message: "Invalid key \(fakeLicense)"),
                DiagnosticErrorEntry(source: "quota", message: "Header \(fakeBearer) and \(customSecret)")
            ],
            redactedSecrets: [customSecret]
        )

        let report = DiagnosticReportBuilder.build(input)

        XCTAssertFalse(report.contains(fakeLicense))
        XCTAssertFalse(report.contains(fakeClassicPAT))
        XCTAssertFalse(report.contains(fakeFineGrainedPAT))
        XCTAssertFalse(report.contains("super-secret-bearer-token-9999"))
        XCTAssertFalse(report.contains(customSecret))
        XCTAssertTrue(report.contains(QuotaSecretRedactor.redactionPlaceholder))
    }

    func testSuggestedFileNameHasNoColonsAndEndsWithTxt() {
        let date = Date(timeIntervalSince1970: 1_766_399_400)
        let fileName = DiagnosticReportBuilder.suggestedFileName(for: date)
        XCTAssertTrue(fileName.hasPrefix("DeckBar-Diagnostics-"))
        XCTAssertTrue(fileName.hasSuffix(".txt"))
        XCTAssertFalse(fileName.contains(":"))
    }

    func testSupportLinksAreValidHTTPSURLs() {
        for raw in [
            DeckBarSupportLinks.docsURLString,
            DeckBarSupportLinks.issuesURLString,
            DeckBarSupportLinks.changelogURLString
        ] {
            let url = URL(string: raw)
            XCTAssertNotNil(url, "Invalid support URL: \(raw)")
            XCTAssertEqual(url?.scheme, "https")
        }
    }

    func testLegacyGitHubTokenUIVisibilityGating() {
        let defaultConfig = AppUpdateConfig.default

        // Default website feed with no saved token hides legacy GitHub token UI.
        XCTAssertFalse(
            defaultConfig.shouldShowLegacyGitHubTokenUI(authSource: .none, environment: [:])
        )

        // Explicit env override matching default website feed with no token also hides it.
        XCTAssertFalse(
            defaultConfig.shouldShowLegacyGitHubTokenUI(
                authSource: .none,
                environment: [AppUpdateConfig.manifestURLEnvironmentKey: AppUpdateConfig.defaultWebsiteManifestURL]
            )
        )

        // Any active/saved auth source keeps the UI visible so users can inspect or clear tokens.
        for source: UpdateAuthSource in [.ghCLI, .keychainToken, .fileToken, .environmentToken] {
            XCTAssertTrue(
                defaultConfig.shouldShowLegacyGitHubTokenUI(authSource: source, environment: [:]),
                "Expected token UI visible for authSource \(source)"
            )
        }

        // Custom GitHub API feed via env override shows the token UI even when authSource is .none.
        XCTAssertTrue(
            defaultConfig.shouldShowLegacyGitHubTokenUI(
                authSource: .none,
                environment: [AppUpdateConfig.manifestURLEnvironmentKey: "https://api.github.com/repos/wangdada8208/DeckBar/releases/latest"]
            )
        )

        // Nil manifestURL (direct GitHub API fallback) shows the token UI even when authSource is .none.
        var gitHubOnlyConfig = AppUpdateConfig.default
        gitHubOnlyConfig.manifestURL = nil
        XCTAssertTrue(
            gitHubOnlyConfig.shouldShowLegacyGitHubTokenUI(authSource: .none, environment: [:])
        )
    }
}
