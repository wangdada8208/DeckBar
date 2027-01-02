import Foundation

public protocol LaunchAtLoginControlling: Sendable {
    var isEnabled: Bool { get }
    func register() throws
    func unregister() throws
}

public enum LaunchAtLoginFirstLaunchDecision: Equatable, Sendable {
    case skip
    case markAppliedOnly
    case registerAndMarkApplied
}

public enum LaunchAtLoginPolicy {
    public static let defaultAppliedKey = "launchAtLogin.defaultApplied"

    public static func isPackagedAppEnvironment(
        bundlePath: String,
        bundleIdentifier: String?,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        if environment["XCTestConfigurationFilePath"] != nil
            || environment["XCTestBundlePath"] != nil
            || environment["XCTestSessionIdentifier"] != nil {
            return false
        }
        if environment["DECKBAR_SOURCE_BUILD"] == "1" {
            return false
        }
        guard bundleIdentifier == UpdateInstallPlanner.expectedBundleIdentifier else {
            return false
        }
        let normalized = (bundlePath as NSString).standardizingPath
        return normalized.hasSuffix(".app") && !UpdateInstallPlanner.isReadOnlyVolumePath(normalized)
    }

    public static func firstLaunchDecision(
        isPackagedAppEnvironment: Bool,
        defaultAlreadyApplied: Bool,
        hasCompletedOnboarding: Bool,
        isCurrentlyEnabled: Bool
    ) -> LaunchAtLoginFirstLaunchDecision {
        guard isPackagedAppEnvironment, !defaultAlreadyApplied else {
            return .skip
        }
        return (isCurrentlyEnabled || hasCompletedOnboarding) ? .markAppliedOnly : .registerAndMarkApplied
    }
}
