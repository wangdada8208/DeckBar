#if os(macOS)
import DeckBarCore
import Foundation

public enum MacAppVersionInfo {
    public static var shortVersion: String {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              !value.isEmpty else {
            return "0.3.0"
        }
        return value
    }

    public static var buildNumber: String {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              !value.isEmpty else {
            return "3"
        }
        return value
    }

    public static var semanticVersion: SemanticVersion {
        SemanticVersion(parsing: shortVersion) ?? SemanticVersion(major: 0, minor: 3, patch: 0)
    }

    public static var displayVersion: String {
        "v\(shortVersion)（build \(buildNumber)）"
    }
}
#endif
