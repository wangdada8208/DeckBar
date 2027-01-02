import Foundation

public struct PmsetCommand: Equatable, Sendable, Codable {
    public var executablePath: String
    public var arguments: [String]

    public init(executablePath: String, arguments: [String]) {
        self.executablePath = executablePath
        self.arguments = arguments
    }
}

public enum PmsetCommandPolicyError: Error, Equatable, Sendable {
    case disallowedExecutable(String)
    case disallowedArguments([String])
}

// MARK: - Lease policy

/// Bounds for a helper-granted "disable sleep" lease, in seconds.
///
/// The privileged helper is reachable by any local process over its Mach
/// service, so the lease it accepts from *any* caller must be short and
/// finite: the app heartbeats every safety pass, and a caller that dies
/// (or a helper that restarts) can never leave `disablesleep` set forever.
public enum ClamshellLeasePolicy {
    public static let minimumLeaseSeconds = 1
    public static let maximumLeaseSeconds = 120

    public static func isValidLeaseSeconds(_ leaseSeconds: Int) -> Bool {
        leaseSeconds >= minimumLeaseSeconds && leaseSeconds <= maximumLeaseSeconds
    }
}

public enum PmsetCommandPolicy {
    public static let executablePath = "/usr/bin/pmset"
    /// `disablesleep` is set for **all** power profiles (`-a`), not only the
    /// battery profile (`-b`): the primary closed-lid use case is a plugged-in
    /// desk setup, so arming only `-b` would silently do nothing on AC power.
    public static let armArguments = ["-a", "disablesleep", "1"]
    public static let disarmArguments = ["-a", "disablesleep", "0"]
    /// Read-only probe used by the helper at startup to detect an orphaned
    /// `disablesleep 1` left behind by a previous helper instance.
    public static let readArguments = ["-g"]

    public static func arguments(enabled: Bool) -> [String] {
        enabled ? armArguments : disarmArguments
    }

    public static func command(enabled: Bool) -> PmsetCommand {
        PmsetCommand(executablePath: executablePath, arguments: arguments(enabled: enabled))
    }

    public static func readCommand() -> PmsetCommand {
        PmsetCommand(executablePath: executablePath, arguments: readArguments)
    }

    public static func isAllowed(executablePath: String, arguments: [String]) -> Bool {
        executablePath == self.executablePath
            && (arguments == armArguments || arguments == disarmArguments || arguments == readArguments)
    }

    public static func validatedCommand(executablePath: String, arguments: [String]) throws -> PmsetCommand {
        guard executablePath == self.executablePath else {
            throw PmsetCommandPolicyError.disallowedExecutable(executablePath)
        }
        guard arguments == armArguments || arguments == disarmArguments || arguments == readArguments else {
            throw PmsetCommandPolicyError.disallowedArguments(arguments)
        }
        return PmsetCommand(executablePath: executablePath, arguments: arguments)
    }

    /// Parses `pmset -g` output for the `disablesleep` setting.
    ///
    /// `pmset -g` prints one `key<spaces>value` pair per line, e.g.
    /// `disablesleep 1`. Lines may be missing on unsupported hardware.
    /// Returns `nil` when no usable value is present.
    public static func disableSleepValue(fromPmsetOutput output: String) -> Bool? {
        for line in output.components(separatedBy: .newlines) {
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard fields.count >= 2,
                  fields[0] == "disablesleep" || fields[0] == "SleepDisabled"
            else { continue }
            switch fields[1] {
            case "1": return true
            case "0": return false
            default: return nil
            }
        }
        return nil
    }
}
