import Foundation
import XCTest

final class ThemeTokenHygieneTests: XCTestCase {
    private var uiDirectoryURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/DeckBarMacOS/UI", isDirectory: true)
    }

    private func uiSwiftFiles() throws -> [URL] {
        let urls = try FileManager.default.contentsOfDirectory(
            at: uiDirectoryURL,
            includingPropertiesForKeys: nil
        )
        return urls
            .filter { $0.pathExtension == "swift" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func testNoHardcodedRoundedRectangleRadiiAndAlwaysContinuous() throws {
        let files = try uiSwiftFiles()
        XCTAssertFalse(files.isEmpty)

        for file in files {
            let content = try String(contentsOf: file, encoding: .utf8)
            for (index, line) in content.components(separatedBy: .newlines).enumerated() {
                guard line.contains("RoundedRectangle(cornerRadius:") else { continue }
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                let lineNumber = index + 1

                XCTAssertTrue(
                    trimmed.contains("style: .continuous"),
                    "\(file.lastPathComponent):\(lineNumber) omits style: .continuous: \(trimmed)"
                )

                if file.lastPathComponent == "DeckBarTheme.swift",
                   trimmed == "RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)" {
                    continue
                }

                let usesTokenOrProportionalFormula =
                    trimmed.contains("cornerRadius: DeckBarTheme.")
                    || trimmed.contains("cornerRadius: size *")
                XCTAssertTrue(
                    usesTokenOrProportionalFormula,
                    "\(file.lastPathComponent):\(lineNumber) hardcodes corner radius: \(trimmed)"
                )
            }
        }
    }

    func testNoInlineRGBColorsOutsideDeckBarThemePaletteAndLogoMark() throws {
        let files = try uiSwiftFiles()

        for file in files {
            let content = try String(contentsOf: file, encoding: .utf8)
            for (index, line) in content.components(separatedBy: .newlines).enumerated() {
                guard line.contains("Color(red:") else { continue }
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                let lineNumber = index + 1

                XCTAssertEqual(
                    file.lastPathComponent,
                    "DeckBarTheme.swift",
                    "\(file.lastPathComponent):\(lineNumber) uses inline RGB Color outside DeckBarTheme: \(trimmed)"
                )

                let isAllowedDeclaration =
                    trimmed.hasPrefix("static let ")
                    || trimmed.hasPrefix("colors: [Color(red:")
                XCTAssertTrue(
                    isAllowedDeclaration,
                    "DeckBarTheme.swift:\(lineNumber) uses inline RGB Color outside palette/logo mark: \(trimmed)"
                )
            }
        }
    }

    func testAllSectionDividersUseSharedDeckBarDivider() throws {
        let files = try uiSwiftFiles()
        let rawDividerPattern = try NSRegularExpression(pattern: #"\bDivider\s*\("#)

        for file in files {
            let content = try String(contentsOf: file, encoding: .utf8)
            if file.lastPathComponent != "DeckBarTheme.swift" {
                let range = NSRange(content.startIndex..<content.endIndex, in: content)
                XCTAssertNil(
                    rawDividerPattern.firstMatch(in: content, range: range),
                    "\(file.lastPathComponent) should use DeckBarDivider() instead of raw Divider()"
                )
            }
        }

        for expectedFile in ["PeripheralsTabView.swift", "SettingsView.swift", "OnboardingView.swift"] {
            let url = uiDirectoryURL.appendingPathComponent(expectedFile)
            let content = try String(contentsOf: url, encoding: .utf8)
            XCTAssertTrue(
                content.contains("DeckBarDivider()"),
                "\(expectedFile) should reference DeckBarDivider()"
            )
        }
    }

    func testGlassSurfacesRouteThroughUnifiedDeckBarSurfaceModifier() throws {
        let files = try uiSwiftFiles()

        for file in files {
            guard file.lastPathComponent != "DeckBarTheme.swift" else { continue }
            let content = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(
                content.contains(".deckBarGlass("),
                "\(file.lastPathComponent) should use .deckBarSurface(...) instead of .deckBarGlass(...)"
            )
            XCTAssertFalse(
                content.contains(".deckBarNativeGlass("),
                "\(file.lastPathComponent) should use .deckBarSurface(...) instead of .deckBarNativeGlass(...)"
            )
        }

        let popoverURL = uiDirectoryURL.appendingPathComponent("DeckBarPopoverView.swift")
        let popoverContent = try String(contentsOf: popoverURL, encoding: .utf8)
        XCTAssertTrue(popoverContent.contains("DeckBarTheme.tileCornerRadius"))
        XCTAssertTrue(popoverContent.contains(".deckBarSurface("))
    }

    func testDeckBarThemePreservesMacOS26CompileAndRuntimeGuards() throws {
        let themeURL = uiDirectoryURL.appendingPathComponent("DeckBarTheme.swift")
        let content = try String(contentsOf: themeURL, encoding: .utf8)
        XCTAssertTrue(content.contains("#if compiler(>=6.2)"))
        XCTAssertTrue(content.contains("#available(macOS 26.0, *)"))
        XCTAssertTrue(content.contains("static let dividerOpacity: Double = 0.35"))
    }
}
