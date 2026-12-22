import Foundation

public struct TrackedApplicationsTable: Equatable, Sendable {
    public static let maxEncodedBytes = 512_000

    public let data: Data
    public let targetBundleID: String
    public let targetIndex: Int?
    public let allowed: Bool?
    public let entryCount: Int

    public init(
        data: Data,
        targetBundleID: String = ProtectionIndicatorConstants.agentBundleID
    ) throws {
        let entries = try Self.parseEntries(data)
        var foundIndex: Int?
        var foundAllowed: Bool?
        for index in stride(from: 0, to: entries.count, by: 2) {
            guard let isAllowed = Self.strictBool(entries[index + 1]["isAllowed"]) else {
                throw ProtectionIndicatorError.unrecognizedTrackedApplications
            }
            if Self.isTargetKey(entries[index], bundleID: targetBundleID) {
                if foundIndex != nil {
                    throw ProtectionIndicatorError.duplicateTrackedTarget
                }
                foundIndex = index
                foundAllowed = isAllowed
            }
        }
        self.data = data
        self.targetBundleID = targetBundleID
        self.targetIndex = foundIndex
        self.allowed = foundAllowed
        self.entryCount = entries.count / 2
    }

    /// Captures the exact original `[key, value]` pair as a binary plist, preserving
    /// every field (including fields DeckBar does not interpret). Returns an encoded
    /// empty array when the target bundle was absent.
    public func captureTargetSnapshot() throws -> Data {
        let entries = try Self.parseEntries(data)
        let pair: [[String: Any]]
        if let index = targetIndex {
            pair = [entries[index], entries[index + 1]]
        } else {
            pair = []
        }
        return try Self.encodeBinaryPlist(pair)
    }

    /// Returns a new table with the target entry's `isAllowed` set to `value`,
    /// preserving all other applications and any unknown fields on the target entry.
    public func settingAllowed(_ value: Bool) throws -> TrackedApplicationsTable {
        var entries = try Self.parseEntries(data)
        if let index = targetIndex {
            entries[index + 1]["isAllowed"] = value
        } else {
            let key = Self.makeTargetKey(bundleID: targetBundleID)
            let row: [String: Any] = [
                "location": key,
                "isAllowed": value,
                "menuItemLocations": [key]
            ]
            entries.insert(contentsOf: [key, row], at: 0)
        }
        let encoded = try Self.encodeBinaryPlist(entries)
        return try TrackedApplicationsTable(data: encoded, targetBundleID: targetBundleID)
    }

    /// Restores the target entry from a snapshot previously returned by `captureTargetSnapshot()`.
    /// All other applications' entries are left untouched in their current positions.
    public func restoring(from snapshotData: Data) throws -> TrackedApplicationsTable {
        let decoded: Any
        do {
            decoded = try PropertyListSerialization.propertyList(
                from: snapshotData,
                options: [],
                format: nil
            )
        } catch {
            throw ProtectionIndicatorError.invalidSnapshot
        }
        guard let pair = decoded as? [[String: Any]], pair.isEmpty || pair.count == 2 else {
            throw ProtectionIndicatorError.invalidSnapshot
        }
        var entries = try Self.parseEntries(data)
        if let index = targetIndex {
            if pair.isEmpty {
                entries.removeSubrange(index..<(index + 2))
            } else {
                entries.replaceSubrange(index..<(index + 2), with: pair)
            }
        } else if !pair.isEmpty {
            entries.insert(contentsOf: pair, at: 0)
        }
        let encoded = try Self.encodeBinaryPlist(entries)
        return try TrackedApplicationsTable(data: encoded, targetBundleID: targetBundleID)
    }

    /// Extracts all `(bundleID, isAllowed)` pairs for inspection and testing.
    public func allEntriesSummary() throws -> [(bundleID: String?, isAllowed: Bool)] {
        let entries = try Self.parseEntries(data)
        return stride(from: 0, to: entries.count, by: 2).compactMap { index in
            guard let isAllowed = Self.strictBool(entries[index + 1]["isAllowed"]) else {
                return nil
            }
            return (Self.bundleID(fromKey: entries[index]), isAllowed)
        }
    }

    public static func encodeBinaryPlist(_ object: Any) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: object, format: .binary, options: 0)
    }

    public static func strictBool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber else { return nil }
        #if canImport(CoreFoundation) && os(macOS)
        return CFGetTypeID(number) == CFBooleanGetTypeID() ? number.boolValue : nil
        #else
        // On Linux swift-corelibs-foundation, NSNumber wraps Bool with objCType "c" or "B".
        // Compare against NSNumber(value: true/false) object identity or CFBooleanGetTypeID.
        let trueRef = true as NSNumber
        let falseRef = false as NSNumber
        if type(of: number) == type(of: trueRef) || type(of: number) == type(of: falseRef) {
            return number.boolValue
        }
        return nil
        #endif
    }

    public static func makeTargetKey(bundleID: String) -> [String: Any] {
        ["bundle": ["_0": bundleID]]
    }

    public static func bundleID(fromKey key: [String: Any]) -> String? {
        guard let bundle = key["bundle"] as? [String: Any],
            let id = bundle["_0"] as? String
        else {
            return nil
        }
        return id
    }

    private static func isTargetKey(_ key: [String: Any], bundleID: String) -> Bool {
        guard key.count == 1,
            let bundle = key["bundle"] as? [String: Any],
            bundle.count == 1,
            let id = bundle["_0"] as? String
        else {
            return false
        }
        return id == bundleID
    }

    private static func parseEntries(_ raw: Data) throws -> [[String: Any]] {
        guard !raw.isEmpty, raw.count <= maxEncodedBytes else {
            throw ProtectionIndicatorError.unrecognizedTrackedApplications
        }
        let unpacked: Any
        do {
            unpacked = try PropertyListSerialization.propertyList(
                from: raw,
                options: [],
                format: nil
            )
        } catch {
            throw ProtectionIndicatorError.unrecognizedTrackedApplications
        }
        guard let list = unpacked as? [[String: Any]], list.count >= 2, list.count.isMultiple(of: 2) else {
            throw ProtectionIndicatorError.unrecognizedTrackedApplications
        }
        return list
    }
}
