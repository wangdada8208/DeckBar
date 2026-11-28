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

public enum PmsetCommandPolicy {
    public static let executablePath = "/usr/bin/pmset"
    public static let armArguments = ["-b", "disablesleep", "1"]
    public static let disarmArguments = ["-b", "disablesleep", "0"]

    public static func arguments(enabled: Bool) -> [String] {
        enabled ? armArguments : disarmArguments
    }

    public static func command(enabled: Bool) -> PmsetCommand {
        PmsetCommand(executablePath: executablePath, arguments: arguments(enabled: enabled))
    }

    public static func isAllowed(executablePath: String, arguments: [String]) -> Bool {
        executablePath == self.executablePath && (arguments == armArguments || arguments == disarmArguments)
    }

    public static func validatedCommand(executablePath: String, arguments: [String]) throws -> PmsetCommand {
        guard executablePath == self.executablePath else {
            throw PmsetCommandPolicyError.disallowedExecutable(executablePath)
        }
        guard arguments == armArguments || arguments == disarmArguments else {
            throw PmsetCommandPolicyError.disallowedArguments(arguments)
        }
        return PmsetCommand(executablePath: executablePath, arguments: arguments)
    }
}
