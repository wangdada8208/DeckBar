import Foundation

public struct LiveActivityChangePlan: Equatable, Sendable {
    public let clientsToChange: [String]
    public let hide: Bool
    public let updatedManagedClients: [String]

    public init(clientsToChange: [String], hide: Bool, updatedManagedClients: [String]) {
        self.clientsToChange = clientsToChange
        self.hide = hide
        self.updatedManagedClients = updatedManagedClients
    }

    public var isEmpty: Bool {
        clientsToChange.isEmpty
    }
}

public enum LiveActivityClientsCodec {
    public static func normalizeIdentityKey(_ rawKey: String) -> String? {
        var key = rawKey
        for prefix in ["bundle:", "path:"] where key.hasPrefix(prefix) {
            key.removeFirst(prefix.count)
            break
        }
        return key.isEmpty ? nil : key
    }

    /// Reads `APIUsageLiveActivityHiddenClients` from a `com.apple.universalaccess` plist dictionary.
    /// A missing key means no clients are currently hidden (`[]`).
    public static func extractHiddenClients(fromUniversalAccessDict dict: [String: Any]) throws -> Set<String> {
        guard let raw = dict[ProtectionIndicatorConstants.hiddenClientsKey] else {
            return []
        }
        guard let ids = raw as? [String] else {
            throw ProtectionIndicatorError.malformedLiveActivityFormat
        }
        return Set(ids)
    }

    /// Reads `APIUsageLiveActivityHiddenClients` preserving original order (deduplicated).
    public static func extractOrderedHiddenClients(fromUniversalAccessDict dict: [String: Any]) throws -> [String] {
        guard let raw = dict[ProtectionIndicatorConstants.hiddenClientsKey] else {
            return []
        }
        guard let ids = raw as? [String] else {
            throw ProtectionIndicatorError.malformedLiveActivityFormat
        }
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }

    /// Parses `DisplayInUseState` binary plist blob inside `com.apple.universalaccess` and returns
    /// normalized client IDs from both `clients[*].client` and `usage[*].source`.
    public static func extractClientIDs(fromUniversalAccessDict dict: [String: Any]) throws -> Set<String> {
        guard let raw = dict[ProtectionIndicatorConstants.displayInUseStateKey] else {
            return []
        }
        guard let data = raw as? Data else {
            throw ProtectionIndicatorError.malformedLiveActivityFormat
        }
        return try extractClientIDs(fromDisplayInUseStateData: data)
    }

    public static func extractClientIDs(fromDisplayInUseStateData data: Data) throws -> Set<String> {
        let unpacked: Any
        do {
            unpacked = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            throw ProtectionIndicatorError.malformedLiveActivityFormat
        }
        guard let state = unpacked as? [String: Any] else {
            throw ProtectionIndicatorError.malformedLiveActivityFormat
        }
        var ids = Set<String>()
        if let clients = state["clients"] as? [[String: Any]] {
            for entry in clients {
                guard let client = entry["client"] as? [String: Any],
                    let identityKey = client["identityKey"] as? String
                else {
                    throw ProtectionIndicatorError.malformedLiveActivityFormat
                }
                if let normalized = normalizeIdentityKey(identityKey) {
                    ids.insert(normalized)
                }
            }
        } else if state["clients"] != nil {
            throw ProtectionIndicatorError.malformedLiveActivityFormat
        }

        if let usageList = state["usage"] as? [[String: Any]] {
            for usage in usageList {
                if let source = usage["source"] as? [String: Any],
                    let identityKey = source["identityKey"] as? String,
                    let normalized = normalizeIdentityKey(identityKey)
                {
                    ids.insert(normalized)
                }
            }
        }
        return ids
    }

    /// Plans which detected clients DeckBar should hide without claiming ownership
    /// of apps the user already hid independently.
    public static func planHide(
        detectedClients: Set<String>,
        currentlyHidden: Set<String>,
        previouslyManaged: Set<String>
    ) -> LiveActivityChangePlan {
        let toHide = detectedClients.subtracting(currentlyHidden).sorted()
        let updatedManaged = previouslyManaged.union(toHide).sorted()
        return LiveActivityChangePlan(
            clientsToChange: toHide,
            hide: true,
            updatedManagedClients: updatedManaged
        )
    }

    /// Plans which hidden clients DeckBar should restore when turned off.
    /// Only restores clients that DeckBar previously added and that are still hidden.
    public static func planRestore(
        currentlyHidden: Set<String>,
        previouslyManaged: Set<String>
    ) -> LiveActivityChangePlan {
        let toRestore = previouslyManaged.intersection(currentlyHidden).sorted()
        return LiveActivityChangePlan(
            clientsToChange: toRestore,
            hide: false,
            updatedManagedClients: []
        )
    }

    /// Reconciles managed ownership after a partial write failure so DeckBar never
    /// later claims ownership of unrelated opt-outs.
    public static func reconcileManagedClients(
        intendedManaged: Set<String>,
        persistedHidden: Set<String>
    ) -> [String] {
        intendedManaged.intersection(persistedHidden).sorted()
    }

    /// Applies additions or removals to an ordered list while preserving existing order
    /// and avoiding duplicates.
    public static func applyClientChanges(
        to current: [String],
        ids: [String],
        hidden: Bool
    ) -> [String] {
        var seen = Set<String>()
        let deduped = current.filter { seen.insert($0).inserted }
        if hidden {
            return deduped + ids.filter { seen.insert($0).inserted }
        }
        let removing = Set(ids)
        return deduped.filter { !removing.contains($0) }
    }
}
