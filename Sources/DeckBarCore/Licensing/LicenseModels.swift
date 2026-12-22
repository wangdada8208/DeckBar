import Foundation

public enum LicenseTier: String, Codable, Equatable, Sendable, CaseIterable {
    case free
    case pro
}

public struct LicensePayload: Codable, Equatable, Sendable {
    public let v: Int
    public let id: String
    public let tier: String
    public let email: String
    public let issuedAt: Int64

    public init(v: Int, id: String, tier: String, email: String, issuedAt: Int64) {
        self.v = v
        self.id = id
        self.tier = tier
        self.email = email
        self.issuedAt = issuedAt
    }
}

public enum LicenseValidationError: Error, Equatable, Sendable, CustomStringConvertible {
    case invalidFormat
    case invalidPrefix
    case invalidBase64
    case invalidPayload
    case unsupportedVersion(Int)
    case unsupportedTier(String)
    case missingRequiredField(String)
    case invalidSignature
    case invalidPublicKey

    public var description: String {
        switch self {
        case .invalidFormat:
            CoreL10n.licenseErrorInvalidFormat
        case .invalidPrefix:
            CoreL10n.licenseErrorInvalidPrefix
        case .invalidBase64:
            CoreL10n.licenseErrorInvalidEncoding
        case .invalidPayload:
            CoreL10n.licenseErrorInvalidPayload
        case .unsupportedVersion(let version):
            CoreL10n.licenseErrorUnsupportedVersion(version)
        case .unsupportedTier(let tier):
            CoreL10n.licenseErrorUnsupportedTier(tier)
        case .missingRequiredField(let field):
            CoreL10n.licenseErrorMissingField(field)
        case .invalidSignature:
            CoreL10n.licenseErrorInvalidSignature
        case .invalidPublicKey:
            CoreL10n.licenseErrorInvalidPublicKey
        }
    }
}

public struct ValidatedLicense: Equatable, Sendable {
    public let rawKey: String
    public let payload: LicensePayload
    public let tier: LicenseTier

    public init(rawKey: String, payload: LicensePayload, tier: LicenseTier) {
        self.rawKey = rawKey
        self.payload = payload
        self.tier = tier
    }

    public var maskedEmail: String {
        Self.maskEmail(payload.email)
    }

    public static func maskEmail(_ email: String) -> String {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let atIndex = trimmed.firstIndex(of: "@") else {
            return "***"
        }
        let local = trimmed[..<atIndex]
        let domain = trimmed[trimmed.index(after: atIndex)...]
        guard !local.isEmpty, !domain.isEmpty else {
            return "***"
        }
        let visibleCount = local.count <= 2 ? 1 : 2
        let prefix = local.prefix(visibleCount)
        return "\(prefix)***@\(domain)"
    }
}

public enum DeckBarLicenseConstants {
    public static let keyPrefix = "DECKBAR-PRO-"
    public static let supportedVersion = 1
    public static let officialPublicKeyBase64 = "HmHrD4ARo20QjYaWbnYiEmvW1xcvuA8z1hES3j32Q4w="
    public static let purchaseURLString = "https://deckbar.wangdada8208.xyz/#pricing"
}

public enum Base64URL {
    /// Strict unpadded base64url decoder (`-` and `_`, rejecting `=`, `+`, `/`).
    public static func decode(_ input: String) -> Data? {
        guard !input.isEmpty else { return nil }
        for scalar in input.unicodeScalars {
            let v = scalar.value
            let isValid =
                (v >= 65 && v <= 90) ||  // A-Z
                (v >= 97 && v <= 122) || // a-z
                (v >= 48 && v <= 57) ||  // 0-9
                v == 45 ||               // -
                v == 95                  // _
            if !isValid {
                return nil
            }
        }
        var base64 = input
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder == 1 {
            return nil
        }
        if remainder > 0 {
            base64.append(String(repeating: "=", count: 4 - remainder))
        }
        return Data(base64Encoded: base64)
    }

    public static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
