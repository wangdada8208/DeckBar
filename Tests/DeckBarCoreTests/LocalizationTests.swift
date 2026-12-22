import Foundation
import XCTest
@testable import DeckBarCore
@testable import DeckBarMacOS

final class LocalizationTests: XCTestCase {
    private static let cjkRegex = try! NSRegularExpression(pattern: "[\\u4E00-\\u9FFF]")
    private static let formatSpecifierRegex = try! NSRegularExpression(
        pattern: "%(?:\\d+\\$)?[-+#0]*(?:\\d+|\\*)?(?:\\.(?:\\d+|\\*))?(?:hh|h|ll|l|q|L|z|t|j)?[@dDuUxXoOfeEgGcCsSpaAF]"
    )

    func testDeckBarCoreLocalizationParity() throws {
        try assertLocalizationParity(in: DeckBarCoreResources.bundle, targetName: "DeckBarCore")
    }

    func testDeckBarMacOSLocalizationParity() throws {
        try assertLocalizationParity(in: DeckBarMacOSResources.bundle, targetName: "DeckBarMacOS")
    }

    func testSystemMetricCategoryLocalization() {
        DeckBarLocalization.withLanguage(.english) {
            for category in SystemMetricCategory.allCases {
                let strings = [
                    category.shortTitle,
                    category.detailTitle,
                    category.samplingMessage,
                    category.emptyStateTitle,
                    category.emptyStateMessage
                ]
                for value in strings {
                    XCTAssertFalse(value.isEmpty, "Empty English string for \(category)")
                    XCTAssertFalse(containsCJK(value), "Unexpected CJK in English \(category): \(value)")
                }
            }
        }

        DeckBarLocalization.withLanguage(.simplifiedChinese) {
            for category in SystemMetricCategory.allCases {
                XCTAssertFalse(category.shortTitle.isEmpty)
                XCTAssertFalse(category.detailTitle.isEmpty)
                XCTAssertFalse(category.samplingMessage.isEmpty)
                XCTAssertFalse(category.emptyStateTitle.isEmpty)
                XCTAssertFalse(category.emptyStateMessage.isEmpty)
            }
            XCTAssertEqual(SystemMetricCategory.memory.shortTitle, "内存")
            XCTAssertEqual(SystemMetricCategory.disk.shortTitle, "磁盘")
            XCTAssertEqual(SystemMetricCategory.network.shortTitle, "网速")
        }
    }

    func testDeckBarFeatureDisplayNamesAreLocalized() {
        DeckBarLocalization.withLanguage(.english) {
            for feature in DeckBarFeature.allCases {
                XCTAssertFalse(feature.displayName.isEmpty)
                XCTAssertFalse(containsCJK(feature.displayName), "Unexpected CJK in English feature name: \(feature.displayName)")
            }
        }

        DeckBarLocalization.withLanguage(.simplifiedChinese) {
            for feature in DeckBarFeature.allCases {
                XCTAssertFalse(feature.displayName.isEmpty)
            }
            XCTAssertEqual(DeckBarFeature.agentQuota.displayName, "AI 编程额度聚合与提醒")
        }
    }

    func testRuntimeLanguageSwitchingForCoreAndMacOS() {
        DeckBarLocalization.withLanguage(.english) {
            XCTAssertEqual(ExternalVolumeSummary(volumes: []).subtitle, "0 External Drives")
            XCTAssertEqual(CoreL10n.volumeCountDrives(1), "1 External Drive")
            XCTAssertEqual(CoreL10n.volumeCountDrives(3), "3 External Drives")
            XCTAssertEqual(CoreL10n.volumeCountImages(1), "1 Disk Image")
            XCTAssertEqual(CoreL10n.volumeCountImages(2), "2 Disk Images")
            XCTAssertEqual(L10n.tabDisplay, "Display")
            XCTAssertEqual(L10n.settingsSectionLanguage, "Language")
            XCTAssertEqual(L10n.usbcPowerProfile("20V / 3A"), "PD Profile 20V / 3A")
        }

        DeckBarLocalization.withLanguage(.simplifiedChinese) {
            XCTAssertEqual(ExternalVolumeSummary(volumes: []).subtitle, "0 个外接存储")
            XCTAssertEqual(CoreL10n.volumeCountDrives(1), "1 个外接存储")
            XCTAssertEqual(CoreL10n.volumeCountDrives(3), "3 个外接存储")
            XCTAssertEqual(CoreL10n.volumeCountImages(1), "1 个安装包镜像")
            XCTAssertEqual(CoreL10n.volumeCountImages(2), "2 个安装包镜像")
            XCTAssertEqual(L10n.tabDisplay, "显示")
            XCTAssertEqual(L10n.settingsSectionLanguage, "语言")
            XCTAssertEqual(L10n.usbcPowerProfile("20V / 3A"), "供电档位 20V / 3A")
        }
    }

    func testDeckBarLanguageMetadata() {
        XCTAssertEqual(DeckBarLanguage.allCases, [.system, .english, .simplifiedChinese])
        XCTAssertNil(DeckBarLanguage.system.lprojName)
        XCTAssertEqual(DeckBarLanguage.english.lprojName, "en")
        XCTAssertEqual(DeckBarLanguage.simplifiedChinese.lprojName, "zh-Hans")
        XCTAssertEqual(DeckBarLanguage.english.locale.identifier, "en")
        XCTAssertEqual(DeckBarLanguage.simplifiedChinese.locale.identifier, "zh-Hans")
        XCTAssertEqual(DeckBarLanguage.simplifiedChinese.displayName, "简体中文")
    }

    // MARK: - Helpers

    private static let allowedCJKKeysInEnglish: Set<String> = [
        "settings.language.simplified_chinese"
    ]

    private func assertLocalizationParity(in bundle: Bundle, targetName: String) throws {
        let enTable = try loadStringsTable(lprojName: "en", in: bundle, targetName: targetName)
        let zhTable = try loadStringsTable(lprojName: "zh-Hans", in: bundle, targetName: targetName)

        XCTAssertFalse(enTable.isEmpty, "\(targetName) en.lproj/Localizable.strings must not be empty")
        XCTAssertFalse(zhTable.isEmpty, "\(targetName) zh-Hans.lproj/Localizable.strings must not be empty")

        let enKeys = Set(enTable.keys)
        let zhKeys = Set(zhTable.keys)

        let missingInZh = enKeys.subtracting(zhKeys).sorted()
        let missingInEn = zhKeys.subtracting(enKeys).sorted()
        XCTAssertTrue(missingInZh.isEmpty, "\(targetName) keys missing in zh-Hans: \(missingInZh)")
        XCTAssertTrue(missingInEn.isEmpty, "\(targetName) keys missing in en: \(missingInEn)")

        for key in enKeys.intersection(zhKeys).sorted() {
            let enValue = try XCTUnwrap(enTable[key])
            let zhValue = try XCTUnwrap(zhTable[key])
            XCTAssertFalse(enValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(targetName) empty en value for key \(key)")
            XCTAssertFalse(zhValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(targetName) empty zh-Hans value for key \(key)")
            if !Self.allowedCJKKeysInEnglish.contains(key) {
                XCTAssertFalse(containsCJK(enValue), "\(targetName) English value for '\(key)' contains CJK: \(enValue)")
            }

            let enSpecifiers = extractFormatSpecifiers(from: enValue).sorted()
            let zhSpecifiers = extractFormatSpecifiers(from: zhValue).sorted()
            XCTAssertEqual(
                enSpecifiers,
                zhSpecifiers,
                "\(targetName) format specifier mismatch for key '\(key)': en=\(enSpecifiers) vs zh-Hans=\(zhSpecifiers)"
            )
        }
    }

    private func loadStringsTable(lprojName: String, in bundle: Bundle, targetName: String) throws -> [String: String] {
        let lprojPath = [lprojName, lprojName.lowercased()]
            .compactMap { bundle.path(forResource: $0, ofType: "lproj") }
            .first
        let unwrappedLprojPath = try XCTUnwrap(lprojPath, "\(targetName) missing \(lprojName).lproj directory in bundle")
        let stringsURL = URL(fileURLWithPath: unwrappedLprojPath).appendingPathComponent("Localizable.strings")
        XCTAssertTrue(FileManager.default.fileExists(atPath: stringsURL.path), "\(targetName) missing Localizable.strings at \(stringsURL.path)")

        let data = try Data(contentsOf: stringsURL)
        let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        return try XCTUnwrap(plist as? [String: String], "\(targetName) \(lprojName) Localizable.strings did not parse as [String: String]")
    }

    private func containsCJK(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return Self.cjkRegex.firstMatch(in: text, options: [], range: range) != nil
    }

    private func extractFormatSpecifiers(from text: String) -> [String] {
        // Strip escaped literal %% first so they aren't confused with specifiers.
        let unescaped = text.replacingOccurrences(of: "%%", with: "")
        let range = NSRange(unescaped.startIndex..<unescaped.endIndex, in: unescaped)
        return Self.formatSpecifierRegex.matches(in: unescaped, options: [], range: range).compactMap { match in
            guard let swiftRange = Range(match.range, in: unescaped) else { return nil }
            // Strip optional positional prefix like "1$" so reordered arguments still match.
            let token = String(unescaped[swiftRange])
            return token.replacingOccurrences(of: #"%\d+\$"#, with: "%", options: .regularExpression)
        }
    }
}
