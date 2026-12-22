import XCTest
@testable import DeckBarMacOS
#if os(macOS)
import AppKit
import SwiftUI
#endif

final class DeckBarThemePaletteContrastTests: XCTestCase {
    func testStandardLightTokensMeetWCAGAAAgainstWhiteAndLightCardSurface() {
        for token in DeckBarSemanticColorToken.allCases {
            let color = token.srgbColor(for: .light)
            let whiteRatio = color.contrastRatio(against: .pureWhite)
            let cardRatio = color.contrastRatio(against: .lightCardSurface)

            XCTAssertGreaterThanOrEqual(
                whiteRatio,
                4.5,
                "\(token.rawValue) light contrast against #FFFFFF was \(whiteRatio), expected >= 4.5"
            )
            XCTAssertGreaterThanOrEqual(
                cardRatio,
                4.5,
                "\(token.rawValue) light contrast against #F0F0F2 was \(cardRatio), expected >= 4.5"
            )
        }
    }

    func testHighContrastLightTokensMeetWCAGAAAAgainstWhiteAndLightCardSurface() {
        for token in DeckBarSemanticColorToken.allCases {
            let color = token.srgbColor(for: .highContrastLight)
            let whiteRatio = color.contrastRatio(against: .pureWhite)
            let cardRatio = color.contrastRatio(against: .lightCardSurface)

            XCTAssertGreaterThanOrEqual(
                whiteRatio,
                7.0,
                "\(token.rawValue) high-contrast light contrast against #FFFFFF was \(whiteRatio), expected >= 7.0"
            )
            XCTAssertGreaterThanOrEqual(
                cardRatio,
                7.0,
                "\(token.rawValue) high-contrast light contrast against #F0F0F2 was \(cardRatio), expected >= 7.0"
            )
        }
    }

    func testStandardDarkTokensMeetWCAGAAAgainstDarkCardSurface() {
        for token in DeckBarSemanticColorToken.allCases {
            let color = token.srgbColor(for: .dark)
            let cardRatio = color.contrastRatio(against: .darkCardSurface)

            XCTAssertGreaterThanOrEqual(
                cardRatio,
                4.5,
                "\(token.rawValue) dark contrast against #1E1E21 was \(cardRatio), expected >= 4.5"
            )
        }
    }

    func testHighContrastDarkTokensMeetWCAGAAAAgainstDarkCardSurface() {
        for token in DeckBarSemanticColorToken.allCases {
            let color = token.srgbColor(for: .highContrastDark)
            let cardRatio = color.contrastRatio(against: .darkCardSurface)

            XCTAssertGreaterThanOrEqual(
                cardRatio,
                7.0,
                "\(token.rawValue) high-contrast dark contrast against #1E1E21 was \(cardRatio), expected >= 7.0"
            )
        }
    }

    func testSurfaceResolutionAdaptsToReduceTransparencyAndIncreaseContrast() {
        let standard = DeckBarSurfaceResolution.resolve(reduceTransparency: false, increasedContrast: false)
        XCTAssertFalse(standard.usesOpaqueWindowBackground)
        XCTAssertTrue(standard.usesNativeGlassEffect)
        XCTAssertEqual(standard.fill, .translucentGlass)
        XCTAssertEqual(standard.border, .translucentHighlight)

        let reducedTransparency = DeckBarSurfaceResolution.resolve(reduceTransparency: true, increasedContrast: false)
        XCTAssertTrue(reducedTransparency.usesOpaqueWindowBackground)
        XCTAssertFalse(reducedTransparency.usesNativeGlassEffect)
        XCTAssertEqual(reducedTransparency.fill, .opaqueControlBackground)
        XCTAssertEqual(reducedTransparency.border, .separator)

        let increasedContrast = DeckBarSurfaceResolution.resolve(reduceTransparency: false, increasedContrast: true)
        XCTAssertTrue(increasedContrast.usesOpaqueWindowBackground)
        XCTAssertFalse(increasedContrast.usesNativeGlassEffect)
        XCTAssertEqual(increasedContrast.fill, .opaqueControlBackground)
        XCTAssertEqual(increasedContrast.border, .highContrastPrimary)

        let both = DeckBarSurfaceResolution.resolve(reduceTransparency: true, increasedContrast: true)
        XCTAssertTrue(both.usesOpaqueWindowBackground)
        XCTAssertFalse(both.usesNativeGlassEffect)
        XCTAssertEqual(both.fill, .opaqueControlBackground)
        XCTAssertEqual(both.border, .highContrastPrimary)
    }
}

#if os(macOS)
final class DeckBarThemeMacOSContrastTests: XCTestCase {
    func testAppearanceNameMappingCoversStandardAndAccessibilityAppearances() {
        XCTAssertEqual(DeckBarTheme.colorAppearance(for: .aqua, increasedContrast: false), .light)
        XCTAssertEqual(DeckBarTheme.colorAppearance(for: .vibrantLight, increasedContrast: false), .light)
        XCTAssertEqual(DeckBarTheme.colorAppearance(for: .aqua, increasedContrast: true), .highContrastLight)
        XCTAssertEqual(DeckBarTheme.colorAppearance(for: .accessibilityHighContrastAqua, increasedContrast: false), .highContrastLight)
        XCTAssertEqual(DeckBarTheme.colorAppearance(for: .accessibilityHighContrastVibrantLight, increasedContrast: false), .highContrastLight)

        XCTAssertEqual(DeckBarTheme.colorAppearance(for: .darkAqua, increasedContrast: false), .dark)
        XCTAssertEqual(DeckBarTheme.colorAppearance(for: .vibrantDark, increasedContrast: false), .dark)
        XCTAssertEqual(DeckBarTheme.colorAppearance(for: .darkAqua, increasedContrast: true), .highContrastDark)
        XCTAssertEqual(DeckBarTheme.colorAppearance(for: .accessibilityHighContrastDarkAqua, increasedContrast: false), .highContrastDark)
        XCTAssertEqual(DeckBarTheme.colorAppearance(for: .accessibilityHighContrastVibrantDark, increasedContrast: false), .highContrastDark)
    }

    @MainActor
    func testDynamicNSColorTokensResolveAndMeetWCAGContrastForAllAppearances() throws {
        // On headless macOS runners where system Increase Contrast is disabled,
        // NSAppearance(named: .accessibilityHighContrastAqua/.accessibilityHighContrastDarkAqua)
        // resolves as standard Aqua/DarkAqua unless Increase Contrast is active.
        // Pass increasedContrast explicitly to verify both standard (AA) and high-contrast (AAA)
        // dynamic NSColor resolution deterministically.
        let cases: [(NSAppearance.Name, Bool, DeckBarColorAppearance, [DeckBarSRGBColor], Double)] = [
            (.aqua, false, .light, [.pureWhite, .lightCardSurface], 4.5),
            (.aqua, true, .highContrastLight, [.pureWhite, .lightCardSurface], 7.0),
            (.accessibilityHighContrastAqua, true, .highContrastLight, [.pureWhite, .lightCardSurface], 7.0),
            (.darkAqua, false, .dark, [.darkCardSurface], 4.5),
            (.darkAqua, true, .highContrastDark, [.darkCardSurface], 7.0),
            (.accessibilityHighContrastDarkAqua, true, .highContrastDark, [.darkCardSurface], 7.0)
        ]

        for (appearanceName, increasedContrast, expectedVariant, surfaces, minimumRatio) in cases {
            let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
            for token in DeckBarSemanticColorToken.allCases {
                let dynamicColor = DeckBarTheme.adaptiveNSColor(
                    for: token,
                    increasedContrast: increasedContrast
                )
                let resolvedSRGB = try resolveSRGB(dynamicColor, under: appearance)
                let expected = token.srgbColor(for: expectedVariant)

                XCTAssertEqual(resolvedSRGB.red, expected.red, accuracy: 0.005, "\(token.rawValue) \(appearanceName.rawValue) increasedContrast=\(increasedContrast) red")
                XCTAssertEqual(resolvedSRGB.green, expected.green, accuracy: 0.005, "\(token.rawValue) \(appearanceName.rawValue) increasedContrast=\(increasedContrast) green")
                XCTAssertEqual(resolvedSRGB.blue, expected.blue, accuracy: 0.005, "\(token.rawValue) \(appearanceName.rawValue) increasedContrast=\(increasedContrast) blue")

                for surface in surfaces {
                    let ratio = resolvedSRGB.contrastRatio(against: surface)
                    XCTAssertGreaterThanOrEqual(
                        ratio,
                        minimumRatio,
                        "\(token.rawValue) under \(appearanceName.rawValue) (increasedContrast=\(increasedContrast)) had contrast \(ratio), expected >= \(minimumRatio)"
                    )
                }
            }
        }
    }

    @MainActor
    func testSwiftUIColorTokensResolveForLightAndDarkEnvironments() throws {
        let systemIncreasedContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let cases: [(NSAppearance.Name, ColorScheme, DeckBarColorAppearance, [DeckBarSRGBColor], Double)] = [
            (
                .aqua,
                .light,
                systemIncreasedContrast ? .highContrastLight : .light,
                [.pureWhite, .lightCardSurface],
                systemIncreasedContrast ? 7.0 : 4.5
            ),
            (
                .darkAqua,
                .dark,
                systemIncreasedContrast ? .highContrastDark : .dark,
                [.darkCardSurface],
                systemIncreasedContrast ? 7.0 : 4.5
            )
        ]

        for (appearanceName, scheme, expectedVariant, surfaces, minimumRatio) in cases {
            let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
            var environment = EnvironmentValues()
            environment.colorScheme = scheme

            for token in DeckBarSemanticColorToken.allCases {
                var resolvedValue: Color.Resolved?
                appearance.performAsCurrentDrawingAppearance {
                    resolvedValue = DeckBarTheme.color(for: token).resolve(in: environment)
                }
                let resolved = try XCTUnwrap(resolvedValue)
                XCTAssertEqual(
                    Double(resolved.opacity),
                    1.0,
                    accuracy: 0.005,
                    "SwiftUI \(token.rawValue) under \(scheme) should be opaque"
                )

                let srgb = DeckBarSRGBColor(
                    red: Double(resolved.red),
                    green: Double(resolved.green),
                    blue: Double(resolved.blue)
                )
                let expected = token.srgbColor(for: expectedVariant)
                XCTAssertEqual(srgb.red, expected.red, accuracy: 0.01, "SwiftUI \(token.rawValue) \(scheme) red")
                XCTAssertEqual(srgb.green, expected.green, accuracy: 0.01, "SwiftUI \(token.rawValue) \(scheme) green")
                XCTAssertEqual(srgb.blue, expected.blue, accuracy: 0.01, "SwiftUI \(token.rawValue) \(scheme) blue")

                for surface in surfaces {
                    let ratio = srgb.contrastRatio(against: surface)
                    XCTAssertGreaterThanOrEqual(
                        ratio,
                        minimumRatio,
                        "SwiftUI \(token.rawValue) under \(scheme) had contrast \(ratio), expected >= \(minimumRatio)"
                    )
                }
            }
        }
    }

    @MainActor
    func testAccessibleSurfacesRenderAcrossStandardAndHighContrastAppearances() throws {
        _ = NSApplication.shared
        let appearances: [(NSAppearance.Name, ColorScheme)] = [
            (.aqua, .light),
            (.accessibilityHighContrastAqua, .light),
            (.darkAqua, .dark),
            (.accessibilityHighContrastDarkAqua, .dark)
        ]

        for (appearanceName, scheme) in appearances {
            let root = ZStack {
                VisualEffectBackground()
                DeckBarGlassEffectContainer(spacing: 8) {
                    VStack(spacing: 8) {
                        DeckBarCard {
                            Text("DeckBar")
                                .foregroundStyle(DeckBarTheme.accent)
                        }
                        Text("Action")
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .deckBarNativeGlass(in: Capsule(), tint: DeckBarTheme.amber, interactive: true)
                    }
                    .padding(12)
                }
            }
            .frame(width: 220, height: 140)
            .environment(\.colorScheme, scheme)

            let hosting = NSHostingView(rootView: root)
            hosting.frame = NSRect(x: 0, y: 0, width: 220, height: 140)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 220, height: 140),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
            window.contentView = hosting
            defer { window.close() }

            hosting.layoutSubtreeIfNeeded()
            let size = hosting.fittingSize
            XCTAssertGreaterThan(size.width, 0, appearanceName.rawValue)
            XCTAssertGreaterThan(size.height, 0, appearanceName.rawValue)
        }
    }

    @MainActor
    private func resolveSRGB(_ color: NSColor, under appearance: NSAppearance) throws -> DeckBarSRGBColor {
        var resolved: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB)
        }
        let srgb = try XCTUnwrap(resolved)
        return DeckBarSRGBColor(
            red: Double(srgb.redComponent),
            green: Double(srgb.greenComponent),
            blue: Double(srgb.blueComponent)
        )
    }
}
#endif
