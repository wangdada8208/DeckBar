#if os(macOS)
import DeckBarCore
import Foundation

public enum MacAppVersionInfo {
    private static let bundleIdentifier = "com.wangdada8208.deckbar"

    private static func bundleValue(_ key: String) -> String? {
        let bundle = Bundle.main
        guard bundle.bundleIdentifier == bundleIdentifier,
            let value = bundle.object(forInfoDictionaryKey: key) as? String,
            !value.isEmpty
        else { return nil }
        return value
    }

    public static var shortVersion: String {
        bundleValue("CFBundleShortVersionString") ?? "0.12.0"
    }

    public static var buildNumber: String {
        bundleValue("CFBundleVersion") ?? "13"
    }

    public static var semanticVersion: SemanticVersion {
        SemanticVersion(parsing: shortVersion) ?? SemanticVersion(major: 0, minor: 9, patch: 0)
    }

    public static var displayVersion: String {
        "v\(shortVersion)（build \(buildNumber)）"
    }
}
#endif
