import Foundation

struct DeckBarSRGBColor: Equatable, Sendable {
    let red: Double
    let green: Double
    let blue: Double

    static let pureWhite = DeckBarSRGBColor(red: 1.0, green: 1.0, blue: 1.0)
    static let lightCardSurface = DeckBarSRGBColor(
        red: 240.0 / 255.0,
        green: 240.0 / 255.0,
        blue: 242.0 / 255.0
    )
    static let darkCardSurface = DeckBarSRGBColor(
        red: 30.0 / 255.0,
        green: 30.0 / 255.0,
        blue: 33.0 / 255.0
    )

    /// Relative luminance per WCAG 2.2 §1.4.3 / G18.
    var relativeLuminance: Double {
        let r = Self.linearize(red)
        let g = Self.linearize(green)
        let b = Self.linearize(blue)
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    /// Contrast ratio in [1, 21] per WCAG 2.2.
    func contrastRatio(against other: DeckBarSRGBColor) -> Double {
        let lhs = relativeLuminance
        let rhs = other.relativeLuminance
        let lighter = max(lhs, rhs)
        let darker = min(lhs, rhs)
        return (lighter + 0.05) / (darker + 0.05)
    }

    private static func linearize(_ channel: Double) -> Double {
        let clamped = min(1.0, max(0.0, channel))
        if clamped <= 0.04045 {
            return clamped / 12.92
        }
        return pow((clamped + 0.055) / 1.055, 2.4)
    }
}

enum DeckBarColorAppearance: String, CaseIterable, Equatable, Sendable {
    case light
    case dark
    case highContrastLight
    case highContrastDark
}

enum DeckBarSemanticColorToken: String, CaseIterable, Equatable, Sendable {
    case accent
    case cyan
    case violet
    case green
    case amber
    case red

    func srgbColor(for appearance: DeckBarColorAppearance) -> DeckBarSRGBColor {
        switch (self, appearance) {
        // Standard Aqua light mode: WCAG 2.2 AA (>= 4.5:1 on #FFFFFF and #F0F0F2)
        case (.accent, .light):
            return DeckBarSRGBColor(red: 0.04, green: 0.37, blue: 0.80)
        case (.cyan, .light):
            return DeckBarSRGBColor(red: 0.00, green: 0.44, blue: 0.54)
        case (.violet, .light):
            return DeckBarSRGBColor(red: 0.37, green: 0.24, blue: 0.82)
        case (.green, .light):
            return DeckBarSRGBColor(red: 0.08, green: 0.47, blue: 0.22)
        case (.amber, .light):
            return DeckBarSRGBColor(red: 0.60, green: 0.34, blue: 0.00)
        case (.red, .light):
            return DeckBarSRGBColor(red: 0.75, green: 0.12, blue: 0.14)

        // High-contrast Aqua light mode: WCAG 2.2 AAA (>= 7.0:1 on #FFFFFF and #F0F0F2)
        case (.accent, .highContrastLight):
            return DeckBarSRGBColor(red: 0.02, green: 0.27, blue: 0.62)
        case (.cyan, .highContrastLight):
            return DeckBarSRGBColor(red: 0.00, green: 0.33, blue: 0.41)
        case (.violet, .highContrastLight):
            return DeckBarSRGBColor(red: 0.28, green: 0.16, blue: 0.66)
        case (.green, .highContrastLight):
            return DeckBarSRGBColor(red: 0.04, green: 0.36, blue: 0.16)
        case (.amber, .highContrastLight):
            return DeckBarSRGBColor(red: 0.46, green: 0.25, blue: 0.00)
        case (.red, .highContrastLight):
            return DeckBarSRGBColor(red: 0.58, green: 0.07, blue: 0.09)

        // Standard Dark Aqua mode: preserves brand palette with lifted violet and red (>= 4.5:1 on #1E1E21)
        case (.accent, .dark):
            return DeckBarSRGBColor(red: 0.36, green: 0.61, blue: 1.00)
        case (.cyan, .dark):
            return DeckBarSRGBColor(red: 0.26, green: 0.78, blue: 0.88)
        case (.violet, .dark):
            return DeckBarSRGBColor(red: 0.64, green: 0.54, blue: 1.00)
        case (.green, .dark):
            return DeckBarSRGBColor(red: 0.27, green: 0.82, blue: 0.48)
        case (.amber, .dark):
            return DeckBarSRGBColor(red: 1.00, green: 0.68, blue: 0.24)
        case (.red, .dark):
            return DeckBarSRGBColor(red: 1.00, green: 0.42, blue: 0.40)

        // High-contrast Dark Aqua mode: WCAG 2.2 AAA (>= 7.0:1 on #1E1E21)
        case (.accent, .highContrastDark):
            return DeckBarSRGBColor(red: 0.55, green: 0.76, blue: 1.00)
        case (.cyan, .highContrastDark):
            return DeckBarSRGBColor(red: 0.42, green: 0.88, blue: 0.96)
        case (.violet, .highContrastDark):
            return DeckBarSRGBColor(red: 0.76, green: 0.68, blue: 1.00)
        case (.green, .highContrastDark):
            return DeckBarSRGBColor(red: 0.45, green: 0.92, blue: 0.62)
        case (.amber, .highContrastDark):
            return DeckBarSRGBColor(red: 1.00, green: 0.78, blue: 0.38)
        case (.red, .highContrastDark):
            return DeckBarSRGBColor(red: 1.00, green: 0.58, blue: 0.56)
        }
    }
}

enum DeckBarSurfaceFillKind: Equatable, Sendable {
    case translucentGlass
    case opaqueControlBackground
}

enum DeckBarSurfaceBorderKind: Equatable, Sendable {
    case translucentHighlight
    case separator
    case highContrastPrimary
}

struct DeckBarSurfaceResolution: Equatable, Sendable {
    let usesOpaqueWindowBackground: Bool
    let usesNativeGlassEffect: Bool
    let fill: DeckBarSurfaceFillKind
    let border: DeckBarSurfaceBorderKind

    static func resolve(
        reduceTransparency: Bool,
        increasedContrast: Bool
    ) -> DeckBarSurfaceResolution {
        let usesOpaqueSurface = reduceTransparency || increasedContrast
        let border: DeckBarSurfaceBorderKind
        if increasedContrast {
            border = .highContrastPrimary
        } else if reduceTransparency {
            border = .separator
        } else {
            border = .translucentHighlight
        }
        return DeckBarSurfaceResolution(
            usesOpaqueWindowBackground: usesOpaqueSurface,
            usesNativeGlassEffect: !usesOpaqueSurface,
            fill: usesOpaqueSurface ? .opaqueControlBackground : .translucentGlass,
            border: border
        )
    }
}
