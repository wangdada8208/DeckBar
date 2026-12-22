import Foundation

#if canImport(CryptoKit)
import CryptoKit
#endif

public struct LicenseVerifier: Sendable {
    public let publicKey: Data

    public init(publicKey: Data) throws {
        guard publicKey.count == 32 else {
            throw LicenseValidationError.invalidPublicKey
        }
        self.publicKey = publicKey
    }

    public static func official() -> LicenseVerifier {
        guard let key = Data(base64Encoded: DeckBarLicenseConstants.officialPublicKeyBase64),
            key.count == 32
        else {
            preconditionFailure("Invalid embedded DeckBar Ed25519 public key")
        }
        return (try? LicenseVerifier(publicKey: key))
            ?? {
                preconditionFailure("Invalid embedded DeckBar Ed25519 public key")
            }()
    }

    public func verify(_ rawKey: String) throws -> ValidatedLicense {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(DeckBarLicenseConstants.keyPrefix) else {
            throw LicenseValidationError.invalidPrefix
        }

        let body = String(trimmed.dropFirst(DeckBarLicenseConstants.keyPrefix.count))
        let parts = body.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else {
            throw LicenseValidationError.invalidFormat
        }

        let payloadSegment = String(parts[0])
        let signatureSegment = String(parts[1])

        guard let payloadData = Base64URL.decode(payloadSegment),
            let signatureData = Base64URL.decode(signatureSegment)
        else {
            throw LicenseValidationError.invalidBase64
        }
        guard signatureData.count == 64 else {
            throw LicenseValidationError.invalidFormat
        }

        let messageData = Data(payloadSegment.utf8)
        guard verifySignature(signatureData, for: messageData) else {
            throw LicenseValidationError.invalidSignature
        }

        let payload: LicensePayload
        do {
            payload = try JSONDecoder().decode(LicensePayload.self, from: payloadData)
        } catch {
            throw LicenseValidationError.invalidPayload
        }

        guard payload.v == DeckBarLicenseConstants.supportedVersion else {
            throw LicenseValidationError.unsupportedVersion(payload.v)
        }
        guard let tier = LicenseTier(rawValue: payload.tier.lowercased()), tier == .pro else {
            throw LicenseValidationError.unsupportedTier(payload.tier)
        }
        guard !payload.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LicenseValidationError.missingRequiredField("id")
        }
        let email = payload.email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !email.isEmpty, email.contains("@") else {
            throw LicenseValidationError.missingRequiredField("email")
        }
        guard payload.issuedAt > 0 else {
            throw LicenseValidationError.missingRequiredField("issuedAt")
        }

        return ValidatedLicense(rawKey: trimmed, payload: payload, tier: tier)
    }

    func verifySignature(_ signature: Data, for message: Data) -> Bool {
        #if canImport(CryptoKit)
        if let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey) {
            return key.isValidSignature(signature, for: message)
        }
        return false
        #else
        return Ed25519PureSwift.verify(signature: signature, message: message, publicKey: publicKey)
        #endif
    }
}
