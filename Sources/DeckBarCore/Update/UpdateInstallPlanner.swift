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
    case moveCurrentAppToBackup
    case moveNewVersionIntoPlace
    case restoreBackupIfNeeded
    case removeTemporaryFiles
    case relaunchApp
}

public struct UpdateInstallPlan: Equatable, Sendable {
    public let targetAppPath: String
    public let incomingAppPath: String
    public let backupAppPath: String
    public let processID: Int32
    public let steps: [UpdateReplacementStep]

    public init(targetAppPath: String, incomingAppPath: String, backupAppPath: String, processID: Int32, steps: [UpdateReplacementStep]) {
        self.targetAppPath = targetAppPath
        self.incomingAppPath = incomingAppPath
        self.backupAppPath = backupAppPath
        self.processID = processID
        self.steps = steps
    }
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
                .moveCurrentAppToBackup,
                .moveNewVersionIntoPlace,
                .restoreBackupIfNeeded,
                .removeTemporaryFiles,
                .relaunchApp
            ]
        )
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

    public static func validateBundleFacts(
        _ facts: UpdateBundleFacts,
        expectedBundleIdentifier: String = expectedBundleIdentifier
    ) throws {
        guard facts.bundleIdentifier == expectedBundleIdentifier else {
            throw UpdateFailure.invalidBundleIdentifier(expected: expectedBundleIdentifier, actual: facts.bundleIdentifier)
        }
        guard let executableName = facts.executableName, !executableName.isEmpty, facts.mainExecutableExists else {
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
