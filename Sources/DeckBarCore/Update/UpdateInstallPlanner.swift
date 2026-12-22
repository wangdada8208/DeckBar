import Foundation

public struct UpdateBundleFacts: Equatable, Sendable {
    public let bundleIdentifier: String?
    public let executableName: String?
    public let mainExecutableExists: Bool

    public init(bundleIdentifier: String?, executableName: String?, mainExecutableExists: Bool) {
        self.bundleIdentifier = bundleIdentifier
        self.executableName = executableName
        self.mainExecutableExists = mainExecutableExists
    }
}

public enum UpdateReplacementStep: Equatable, Sendable {
    case copyNewVersionBesideCurrentApp
    case exchangeCurrentAndIncomingApps
    case removeTemporaryFiles
    case relaunchApp
}

public struct UpdateInstallPlan: Equatable, Sendable {
    public let targetAppPath: String
    public let incomingAppPath: String
    public let backupAppPath: String
    public let processID: Int32
    public let steps: [UpdateReplacementStep]

}

public enum UpdateInstallPlanner {
    public static let expectedBundleIdentifier = "com.wangdada8208.deckbar"

    public static func isReadOnlyVolumePath(_ path: String) -> Bool {
        let normalized = normalize(path)
        return normalized == "/Volumes" || normalized.hasPrefix("/Volumes/")
    }

    public static func makeReplacementPlan(currentAppPath: String, processID: Int32) throws -> UpdateInstallPlan {
        let normalized = normalize(currentAppPath)
        if isReadOnlyVolumePath(normalized) {
            throw UpdateFailure.runningFromReadOnlyVolume
        }
        guard normalized.hasSuffix(".app"), normalized != "/.app" else {
            throw UpdateFailure.invalidInstallPath
        }
        let parentPath = (normalized as NSString).deletingLastPathComponent
        guard !parentPath.isEmpty, parentPath != normalized else {
            throw UpdateFailure.invalidInstallPath
        }

        return UpdateInstallPlan(
            targetAppPath: normalized,
            incomingAppPath: (parentPath as NSString).appendingPathComponent(".DeckBar.app.incoming.\(processID)"),
            backupAppPath: (parentPath as NSString).appendingPathComponent(".DeckBar.app.backup.\(processID)"),
            processID: processID,
            steps: [
                .copyNewVersionBesideCurrentApp,
                .exchangeCurrentAndIncomingApps,
                .removeTemporaryFiles,
                .relaunchApp
            ]
        )
    }

    public static func isDeckBarAppBundleName(_ name: String) -> Bool {
        name == "DeckBar.app"
    }

    /// `.DeckBar.app.incoming.<pid>` staging pattern (pid decimal, no leading zeroes except single 0).
    public static func isIncomingAppName(_ name: String) -> Bool {
        let prefix = ".DeckBar.app.incoming."
        guard name.hasPrefix(prefix) else { return false }
        let pid = String(name.dropFirst(prefix.count))
        guard !pid.isEmpty, pid.allSatisfy({ $0.isNumber }) else { return false }
        if pid.count > 1 && pid.hasPrefix("0") { return false }
        return Int32(pid) != nil
    }

    public static func isBackupAppName(_ name: String) -> Bool {
        let prefix = ".DeckBar.app.backup."
        guard name.hasPrefix(prefix) else { return false }
        let pid = String(name.dropFirst(prefix.count))
        guard !pid.isEmpty, pid.allSatisfy({ $0.isNumber }) else { return false }
        if pid.count > 1 && pid.hasPrefix("0") { return false }
        return Int32(pid) != nil
    }

    public static func bundleFacts(infoPlistData: Data, mainExecutableExists: Bool) -> UpdateBundleFacts? {
        guard let plist = try? PropertyListSerialization.propertyList(from: infoPlistData, options: [], format: nil),
              let dictionary = plist as? [String: Any] else {
            return nil
        }
        return UpdateBundleFacts(
            bundleIdentifier: dictionary["CFBundleIdentifier"] as? String,
            executableName: dictionary["CFBundleExecutable"] as? String,
            mainExecutableExists: mainExecutableExists
        )
    }

    public static func isValidExecutableName(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != ".." else { return false }
        if name.contains("/") || name.contains("\\") || name.contains("..") || name.contains("\0") {
            return false
        }
        return true
    }

    public static func validateBundleFacts(
        _ facts: UpdateBundleFacts,
        expectedBundleIdentifier: String = expectedBundleIdentifier
    ) throws {
        guard facts.bundleIdentifier == expectedBundleIdentifier else {
            throw UpdateFailure.invalidBundleIdentifier(expected: expectedBundleIdentifier, actual: facts.bundleIdentifier)
        }
        guard let executableName = facts.executableName,
              isValidExecutableName(executableName),
              facts.mainExecutableExists else {
            throw UpdateFailure.missingMainExecutable
        }
    }

    private static func normalize(_ path: String) -> String {
        var normalized = (path as NSString).standardizingPath
        while normalized.count > 1 && normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        return normalized
    }
}
