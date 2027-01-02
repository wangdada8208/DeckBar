/// Builds the macOS XPC connection code-signing requirement string enforced by
/// `DeckBarPowerHelper` on incoming Mach service connections.
///
/// In release builds, callers must match both DeckBar's bundle identifier and
/// an Apple-anchored Developer ID certificate belonging to the helper's own
/// Team ID. When no Team ID is available, release builds fail closed (`nil`)
/// while debug builds may fall back to the bundle identifier alone so local
/// ad-hoc development continues to work.
public enum PowerHelperCodeSigningPolicy {
    public static let deckBarBundleIdentifier = "com.wangdada8208.deckbar"

    /// Validates an Apple Developer Team ID (`^[A-Z0-9]{10}$`, ASCII only).
    public static func isValidTeamIdentifier(_ teamIdentifier: String) -> Bool {
        let scalars = teamIdentifier.unicodeScalars
        guard scalars.count == 10 else { return false }
        return scalars.allSatisfy { scalar in
            (scalar.value >= 0x30 && scalar.value <= 0x39)
                || (scalar.value >= 0x41 && scalar.value <= 0x5A)
        }
    }

    /// Validates a reverse-DNS bundle identifier (`^[A-Za-z0-9._-]+$`, ASCII only)
    /// so interpolated values cannot alter code-signing requirement syntax.
    public static func isValidBundleIdentifier(_ bundleIdentifier: String) -> Bool {
        let scalars = bundleIdentifier.unicodeScalars
        guard !scalars.isEmpty else { return false }
        return scalars.allSatisfy { scalar in
            (scalar.value >= 0x30 && scalar.value <= 0x39)
                || (scalar.value >= 0x41 && scalar.value <= 0x5A)
                || (scalar.value >= 0x61 && scalar.value <= 0x7A)
                || scalar.value == 0x2E
                || scalar.value == 0x2D
                || scalar.value == 0x5F
        }
    }

    /// Returns the code-signing requirement string for `NSXPCListener.setConnectionCodeSigningRequirement`,
    /// or `nil` when the helper should refuse to start (fail closed).
    public static func connectionCodeSigningRequirement(
        bundleIdentifier: String = deckBarBundleIdentifier,
        teamIdentifier: String?,
        isDebugBuild: Bool
    ) -> String? {
        guard isValidBundleIdentifier(bundleIdentifier) else {
            return nil
        }

        guard let teamIdentifier, !teamIdentifier.isEmpty else {
            return isDebugBuild ? "identifier \"\(bundleIdentifier)\"" : nil
        }

        guard isValidTeamIdentifier(teamIdentifier) else {
            return nil
        }

        return "anchor apple generic"
            + " and identifier \"\(bundleIdentifier)\""
            + " and certificate leaf[subject.OU] = \"\(teamIdentifier)\""
            + " and certificate 1[field.1.2.840.113635.100.6.2.6] /* exists */"
            + " and certificate leaf[field.1.2.840.113635.100.6.1.13] /* exists */"
    }
}
