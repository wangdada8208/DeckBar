import Foundation

public struct SemanticVersion: Comparable, Equatable, Hashable, Sendable, Codable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prereleaseIdentifiers: [String]

    public init(major: Int, minor: Int, patch: Int, prereleaseIdentifiers: [String] = []) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prereleaseIdentifiers = prereleaseIdentifiers
    }

    public init?(parsing rawValue: String) {
        var value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if value.first == "v" || value.first == "V" {
            value.removeFirst()
        }

        if let buildIndex = value.firstIndex(of: "+") {
            let metadata = String(value[value.index(after: buildIndex)...])
            guard Self.isValidDotSeparatedIdentifiers(metadata, allowNumericLeadingZero: true) else { return nil }
            value = String(value[..<buildIndex])
        }

        var prereleasePart: String?
        if let prereleaseIndex = value.firstIndex(of: "-") {
            prereleasePart = String(value[value.index(after: prereleaseIndex)...])
            value = String(value[..<prereleaseIndex])
        }

        let coreParts = value.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard coreParts.count == 3 else { return nil }
        guard coreParts.allSatisfy(Self.isValidNumericComponent) else { return nil }
        guard let major = Int(coreParts[0]), let minor = Int(coreParts[1]), let patch = Int(coreParts[2]) else {
            return nil
        }

        var identifiers: [String] = []
        if let prereleasePart {
            guard !prereleasePart.isEmpty,
                Self.isValidDotSeparatedIdentifiers(prereleasePart, allowNumericLeadingZero: false)
            else {
                return nil
            }
            identifiers = prereleasePart.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        }

        self.init(major: major, minor: minor, patch: patch, prereleaseIdentifiers: identifiers)
    }

    public var description: String {
        var value = "\(major).\(minor).\(patch)"
        if !prereleaseIdentifiers.isEmpty {
            value += "-" + prereleaseIdentifiers.joined(separator: ".")
        }
        return value
    }

    public var isPrerelease: Bool {
        !prereleaseIdentifiers.isEmpty
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        if lhs.prereleaseIdentifiers.isEmpty != rhs.prereleaseIdentifiers.isEmpty {
            return !lhs.prereleaseIdentifiers.isEmpty
        }
        if lhs.prereleaseIdentifiers.isEmpty && rhs.prereleaseIdentifiers.isEmpty {
            return false
        }

        let sharedCount = min(lhs.prereleaseIdentifiers.count, rhs.prereleaseIdentifiers.count)
        for index in 0..<sharedCount {
            let left = lhs.prereleaseIdentifiers[index]
            let right = rhs.prereleaseIdentifiers[index]
            if left == right { continue }

            let leftIsNumeric = left.utf8.allSatisfy(Self.isDigit)
            let rightIsNumeric = right.utf8.allSatisfy(Self.isDigit)
            if leftIsNumeric && rightIsNumeric {
                return compareNumericIdentifiers(left, right)
            }
            if leftIsNumeric != rightIsNumeric {
                return leftIsNumeric
            }
            return left < right
        }
        return lhs.prereleaseIdentifiers.count < rhs.prereleaseIdentifiers.count
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        guard let parsed = SemanticVersion(parsing: value) else {
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "Invalid semantic version: \(value)")
        }
        self = parsed
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }

    private static func compareNumericIdentifiers(_ left: String, _ right: String) -> Bool {
        if left.count != right.count {
            return left.count < right.count
        }
        return left < right
    }

    private static func isValidNumericComponent(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.allSatisfy(isDigit) else { return false }
        return value == "0" || !value.hasPrefix("0")
    }

    private static func isDigit(_ byte: UInt8) -> Bool {
        (48...57).contains(byte)
    }

    private static func isValidDotSeparatedIdentifiers(_ value: String, allowNumericLeadingZero: Bool) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return false }
        return parts.allSatisfy { part in
            guard !part.isEmpty,
                part.utf8.allSatisfy({ byte in
                    isDigit(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 45
                })
            else { return false }
            if !allowNumericLeadingZero, part.utf8.allSatisfy(isDigit) {
                return part == "0" || !part.hasPrefix("0")
            }
            return true
        }
    }
}
