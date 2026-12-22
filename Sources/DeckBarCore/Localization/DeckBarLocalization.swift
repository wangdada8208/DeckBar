import Foundation

/// User-selectable interface language for DeckBar.
public enum DeckBarLanguage: String, CaseIterable, Equatable, Hashable, Sendable, Codable, Identifiable {
    case system = "system"
    case english = "en"
    case simplifiedChinese = "zh-Hans"

    public var id: String { rawValue }

    /// The `.lproj` folder name for explicit overrides, or `nil` when following the system language.
    public var lprojName: String? {
        switch self {
        case .system: nil
        case .english: "en"
        case .simplifiedChinese: "zh-Hans"
        }
    }

    /// Locale matching the selected language.
    public var locale: Locale {
        switch self {
        case .system: Locale.autoupdatingCurrent
        case .english: Locale(identifier: "en")
        case .simplifiedChinese: Locale(identifier: "zh-Hans")
        }
    }

    /// Display name for the language picker.
    public var displayName: String {
        switch self {
        case .system:
            DeckBarLocalization.string("language.system", in: DeckBarCoreResources.bundle)
        case .english:
            "English"
        case .simplifiedChinese:
            "简体中文"
        }
    }
}

/// Exposes `DeckBarCore`'s SwiftPM resource bundle for lookups and parity tests.
public enum DeckBarCoreResources {
    public static var bundle: Bundle { .module }
}

/// Thread-safe localization resolver supporting SwiftPM `.lproj` bundles and runtime language overrides.
public enum DeckBarLocalization {
    public static let userDefaultsKey = "app.languageOverride"

    private static let lock = NSLock()
    private nonisolated(unsafe) static var _overrideLanguage: DeckBarLanguage = .system

    /// Currently active runtime language override. Defaults to `.system`.
    public static var overrideLanguage: DeckBarLanguage {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _overrideLanguage
        }
        set {
            lock.lock()
            _overrideLanguage = newValue
            lock.unlock()
        }
    }

    /// Executes `body` with a temporary language override and restores the previous value afterward.
    public static func withLanguage<T>(_ language: DeckBarLanguage, _ body: () throws -> T) rethrows -> T {
        let previous = overrideLanguage
        overrideLanguage = language
        defer { overrideLanguage = previous }
        return try body()
    }

    /// Resolves the effective `.lproj` name (`"en"` or `"zh-Hans"`) for a given language setting.
    public static func resolvedLocalization(
        for baseBundle: Bundle,
        language: DeckBarLanguage? = nil
    ) -> String {
        let active = language ?? overrideLanguage
        if let explicit = active.lprojName {
            return explicit
        }

        let preferredLanguages = Locale.preferredLanguages.filter {
            let lowered = $0.lowercased()
            return !lowered.isEmpty && lowered != "c" && lowered != "posix"
        }

        let rawAvailable = baseBundle.localizations.filter { $0 != "Base" }
        let orderedAvailable: [String]
        if rawAvailable.isEmpty {
            orderedAvailable = ["en", "zh-Hans"]
        } else {
            let nonEnglish = rawAvailable.filter { $0.lowercased() != "en" }.sorted()
            orderedAvailable = ["en"] + nonEnglish
        }

        if !preferredLanguages.isEmpty {
            let preferred = Bundle.preferredLocalizations(from: orderedAvailable, forPreferences: preferredLanguages)
            if let first = preferred.first {
                return first
            }
            for lang in preferredLanguages {
                let lowered = lang.lowercased()
                if lowered.hasPrefix("zh") {
                    return "zh-Hans"
                }
                if lowered.hasPrefix("en") {
                    return "en"
                }
            }
        }
        return "en"
    }

    /// Resolves the `.lproj` sub-bundle for `baseBundle` according to `language` (or `overrideLanguage`).
    public static func bundle(
        for baseBundle: Bundle,
        language: DeckBarLanguage? = nil
    ) -> Bundle {
        let lproj = resolvedLocalization(for: baseBundle, language: language)
        if let localizedBundle = lprojBundle(named: lproj, in: baseBundle) {
            return localizedBundle
        }
        if lproj.lowercased() != "en",
           let fallbackBundle = lprojBundle(named: "en", in: baseBundle) {
            return fallbackBundle
        }
        return baseBundle
    }

    private static func lprojBundle(named name: String, in baseBundle: Bundle) -> Bundle? {
        for candidate in [name, name.lowercased()] {
            if let path = baseBundle.path(forResource: candidate, ofType: "lproj"),
               let localizedBundle = Bundle(path: path) {
                return localizedBundle
            }
        }
        return nil
    }

    /// Looks up a localized string for `key` from `baseBundle`.
    public static func string(
        _ key: String,
        in baseBundle: Bundle,
        language: DeckBarLanguage? = nil
    ) -> String {
        let targetBundle = bundle(for: baseBundle, language: language)
        let sentinel = "\u{0000}__DECKBAR_MISSING__\u{0000}"
        let value = targetBundle.localizedString(forKey: key, value: sentinel, table: "Localizable")
        if value != sentinel {
            return value
        }
        if let fallbackPath = baseBundle.path(forResource: "en", ofType: "lproj"),
           let fallbackBundle = Bundle(path: fallbackPath) {
            let fallback = fallbackBundle.localizedString(forKey: key, value: sentinel, table: "Localizable")
            if fallback != sentinel {
                return fallback
            }
        }
        return baseBundle.localizedString(forKey: key, value: key, table: "Localizable")
    }

    /// Formats a localized string template with arguments.
    public static func format(
        _ key: String,
        in baseBundle: Bundle,
        language: DeckBarLanguage? = nil,
        _ arguments: CVarArg...
    ) -> String {
        let template = string(key, in: baseBundle, language: language)
        return String(format: template, locale: Locale(identifier: "en_US_POSIX"), arguments: arguments)
    }

    /// Formats a localized string template with an explicit array of arguments.
    public static func formatArray(
        _ key: String,
        in baseBundle: Bundle,
        language: DeckBarLanguage? = nil,
        arguments: [CVarArg]
    ) -> String {
        let template = string(key, in: baseBundle, language: language)
        return String(format: template, locale: Locale(identifier: "en_US_POSIX"), arguments: arguments)
    }
}
