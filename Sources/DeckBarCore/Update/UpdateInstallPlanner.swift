import Foundation
#if os(macOS)
import CoreFoundation
#endif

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

public struct UpdateInstallPlan: Equatable, Sendable {
    public let targetAppPath: String
    public let incomingAppPath: String
    public let backupAppPath: String
    public let processID: Int32
}

public enum UpdateMachServiceEntry: Equatable, Sendable {
    case boolean(Bool)
    case dictionary
    case invalid

    public var isEnabled: Bool {
        switch self {
        case .boolean(let enabled):
            return enabled
        case .dictionary:
            return true
        case .invalid:
            return false
        }
    }
}

public struct UpdatePowerHelperPlistFacts: Equatable, Sendable {
    public let label: String?
    public let bundleProgram: String?
    public let associatedBundleIdentifiers: [String]?
    public let machServices: [String: UpdateMachServiceEntry]?
    public let helperExecutableExists: Bool

    public init(
        label: String?,
        bundleProgram: String?,
        associatedBundleIdentifiers: [String]?,
        machServices: [String: UpdateMachServiceEntry]?,
        helperExecutableExists: Bool
    ) {
        self.label = label
        self.bundleProgram = bundleProgram
        self.associatedBundleIdentifiers = associatedBundleIdentifiers
        self.machServices = machServices
        self.helperExecutableExists = helperExecutableExists
    }
}

public enum UpdateInstallPlanner {
    public static let expectedBundleIdentifier = "com.wangdada8208.deckbar"
    public static let expectedHelperBundleIdentifier = "com.deckbar.power-helper"
    public static let expectedHelperMachServiceName = "com.deckbar.power-helper"
    public static let expectedHelperRelativePath = "Contents/Library/LaunchDaemons/com.deckbar.power-helper"
    public static let expectedHelperPlistRelativePath = "Contents/Library/LaunchDaemons/com.deckbar.power-helper.plist"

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
            processID: processID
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

    public static func powerHelperPlistFacts(
        plistData: Data,
        helperExecutableExists: Bool
    ) -> UpdatePowerHelperPlistFacts? {
        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil),
              let dictionary = plist as? [String: Any] else {
            return nil
        }
        let machServices = (dictionary["MachServices"] as? [String: Any])?.mapValues(parseMachServiceEntry)
        return UpdatePowerHelperPlistFacts(
            label: dictionary["Label"] as? String,
            bundleProgram: dictionary["BundleProgram"] as? String,
            associatedBundleIdentifiers: dictionary["AssociatedBundleIdentifiers"] as? [String],
            machServices: machServices,
            helperExecutableExists: helperExecutableExists
        )
    }

    public static func validatePowerHelperPlistFacts(
        _ facts: UpdatePowerHelperPlistFacts,
        expectedLabel: String = expectedHelperBundleIdentifier,
        expectedBundleProgram: String = expectedHelperRelativePath,
        expectedAssociatedBundleIdentifier: String = expectedBundleIdentifier,
        expectedMachServiceName: String = expectedHelperMachServiceName
    ) throws {
        guard facts.helperExecutableExists else {
            throw UpdateFailure.installFailed("更新包缺少合盖运行特权助手。为保护您的 Mac，已停止更新。")
        }
        guard facts.label == expectedLabel,
              facts.bundleProgram == expectedBundleProgram,
              facts.associatedBundleIdentifiers == [expectedAssociatedBundleIdentifier],
              facts.machServices?[expectedMachServiceName]?.isEnabled == true else {
            throw UpdateFailure.installFailed("更新包中的特权助手描述文件无效。为保护您的 Mac，已停止更新。")
        }
    }

    private static func parseMachServiceEntry(_ value: Any) -> UpdateMachServiceEntry {
        #if os(macOS)
        if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
            return .boolean(number.boolValue)
        }
        #else
        if type(of: value) == Bool.self, let boolValue = value as? Bool {
            return .boolean(boolValue)
        }
        #endif
        if value is [String: Any] {
            return .dictionary
        }
        return .invalid
    }

    private static func normalize(_ path: String) -> String {
        var normalized = (path as NSString).standardizingPath
        while normalized.count > 1 && normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        return normalized
    }
}
