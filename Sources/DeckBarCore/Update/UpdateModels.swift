import Foundation

public struct AppUpdateConfig: Equatable, Sendable, Codable {
    public static let defaultWebsiteManifestURL = "https://deckbar.wangdada8208.xyz/api/updates/latest.json"
    public static let manifestURLEnvironmentKey = "DECKBAR_UPDATE_MANIFEST_URL"

    public var owner: String = "wangdada8208"
    public var repo: String = "DeckBar"
    public var autoCheckEnabled: Bool = true
    public var checkIntervalSeconds: TimeInterval = 21_600
    public var manifestURL: String? = AppUpdateConfig.defaultWebsiteManifestURL

    public func resolvedManifestURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        if let override = environment[Self.manifestURLEnvironmentKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty {
            return override
        }
        guard let configured = manifestURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !configured.isEmpty else {
            return nil
        }
        return configured
    }
}

public struct WebsiteUpdateAsset: Equatable, Sendable, Codable {
    public let dmgUrl: String?
    public let zipUrl: String
    public let sha256: String
    public let size: Int64

    public init(dmgUrl: String? = nil, zipUrl: String, sha256: String, size: Int64) {
        self.dmgUrl = dmgUrl
        self.zipUrl = zipUrl
        self.sha256 = sha256
        self.size = size
    }
}

public struct WebsiteUpdateManifest: Equatable, Sendable, Codable {
    public let version: String
    public let build: Int?
    public let publishedAt: String?
    public let releaseNotes: String?
    public let arm64: WebsiteUpdateAsset?
    public let x86_64: WebsiteUpdateAsset?

    public init(
        version: String,
        build: Int? = nil,
        publishedAt: String? = nil,
        releaseNotes: String? = nil,
        arm64: WebsiteUpdateAsset? = nil,
        x86_64: WebsiteUpdateAsset? = nil
    ) {
        self.version = version
        self.build = build
        self.publishedAt = publishedAt
        self.releaseNotes = releaseNotes
        self.arm64 = arm64
        self.x86_64 = x86_64
    }

    public func asset(for architecture: String) -> WebsiteUpdateAsset? {
        switch architecture.lowercased() {
        case "arm64": arm64
        case "x86_64": x86_64
        default: nil
        }
    }
}

extension AppUpdateConfig {
    public static let `default` = AppUpdateConfig()
}

public struct ReleaseAsset: Equatable, Sendable, Codable {
    public let id: Int
    public let name: String
    public let apiURL: String
    public let browserDownloadURL: String
    public let sizeBytes: Int64

}

public struct AvailableUpdate: Equatable, Sendable, Codable {
    public let version: SemanticVersion
    public let tagName: String
    public let releaseURL: String
    public let releaseNotes: String
    public let zipAsset: ReleaseAsset
    public let checksumAsset: ReleaseAsset?
    public let publishedAt: Date?
    public let expectedSHA256: String?
    public let buildNumber: Int?

    public init(
        version: SemanticVersion,
        tagName: String,
        releaseURL: String,
        releaseNotes: String,
        zipAsset: ReleaseAsset,
        checksumAsset: ReleaseAsset?,
        publishedAt: Date?,
        expectedSHA256: String? = nil,
        buildNumber: Int? = nil
    ) {
        self.version = version
        self.tagName = tagName
        self.releaseURL = releaseURL
        self.releaseNotes = releaseNotes
        self.zipAsset = zipAsset
        self.checksumAsset = checksumAsset
        self.publishedAt = publishedAt
        self.expectedSHA256 = expectedSHA256
        self.buildNumber = buildNumber
    }
}

public enum UpdateState: Equatable, Sendable {
    case idle
    case checking
    case upToDate(checkedAt: Date)
    case available(AvailableUpdate)
    case downloading(version: SemanticVersion, progress: Double)
    case verifying(version: SemanticVersion)
    case installing(version: SemanticVersion)
    case failed(message: String)
}

public enum UpdateAuthSource: String, Equatable, Sendable, Codable {
    case none
    case ghCLI
    case keychainToken
    /// Token persisted in the 0600 local file store (the stable
    /// cross-rebuild store; keychainToken now only marks values read
    /// from / migrated out of the Keychain). W6: file reads must not be
    /// mislabelled as keychain tokens.
    case fileToken
    case environmentToken
}

public struct UpdateAuthentication: Equatable, Sendable, CustomStringConvertible {
    public let token: String?
    public let source: UpdateAuthSource

    public init(token: String?, source: UpdateAuthSource) {
        self.token = token
        self.source = source
    }

    public static let none = UpdateAuthentication(token: nil, source: .none)

    public var hasToken: Bool {
        token?.isEmpty == false
    }

    public var description: String {
        hasToken ? "UpdateAuthentication(source: \(source.rawValue), token: 〈已隐藏〉)" : "UpdateAuthentication(source: \(source.rawValue), token: none)"
    }
}

public struct UpdateHTTPResponse: Equatable, Sendable {
    public let statusCode: Int
    public let data: Data

    public init(statusCode: Int, data: Data) {
        self.statusCode = statusCode
        self.data = data
    }
}

public struct UpdateStagedInstallation: Equatable, Sendable {
    public let version: SemanticVersion
    public let archiveURL: URL
    public let stagingDirectoryURL: URL
    public let stagedAppURL: URL

    public init(version: SemanticVersion, archiveURL: URL, stagingDirectoryURL: URL, stagedAppURL: URL) {
        self.version = version
        self.archiveURL = archiveURL
        self.stagingDirectoryURL = stagingDirectoryURL
        self.stagedAppURL = stagedAppURL
    }
}

public enum UpdateFailure: Error, Equatable, Sendable, CustomStringConvertible {
    case invalidReleasePayload
    case invalidReleaseVersion(String)
    case noCompatibleAsset(architecture: String)
    case checksumManifestMissing
    case checksumMissing(fileName: String)
    case invalidChecksumManifest
    case checksumMismatch
    case unauthorizedPrivateRepository
    case releaseNotFound
    case apiRateLimited
    case unexpectedHTTPStatus(Int)
    case networkUnavailable
    case downloadFailed
    case invalidToken
    case keychainSaveFailed
    case keychainClearFailed
    case tokenFileSaveFailed
    case runningFromReadOnlyVolume
    case invalidInstallPath
    case invalidBundleIdentifier(expected: String, actual: String?)
    case missingMainExecutable
    case codeSignatureInvalid
    case extractionFailed
    case installFailed(String)

    public var description: String {
        switch self {
        case .invalidReleasePayload:
            CoreL10n.updateErrorInvalidReleasePayload
        case .invalidReleaseVersion(let tagName):
            CoreL10n.updateErrorUnsupportedTag(tagName)
        case .noCompatibleAsset(let architecture):
            CoreL10n.updateErrorMissingAsset(architecture)
        case .checksumManifestMissing:
            CoreL10n.updateErrorMissingChecksumAsset
        case .checksumMissing(let fileName):
            CoreL10n.updateErrorMissingChecksumEntry(fileName)
        case .invalidChecksumManifest:
            CoreL10n.updateErrorMalformedChecksumFile
        case .checksumMismatch:
            CoreL10n.updateErrorChecksumMismatch
        case .unauthorizedPrivateRepository:
            CoreL10n.updateErrorUnauthorized
        case .releaseNotFound:
            CoreL10n.updateErrorReleaseNotFound
        case .apiRateLimited:
            CoreL10n.updateErrorRateLimited
        case .unexpectedHTTPStatus(let statusCode):
            CoreL10n.updateErrorUnexpectedHTTPStatus(statusCode)
        case .networkUnavailable:
            CoreL10n.updateErrorNetworkFailure
        case .downloadFailed:
            CoreL10n.updateErrorDownloadFailed
        case .invalidToken:
            CoreL10n.updateErrorInvalidToken
        case .keychainSaveFailed:
            CoreL10n.updateErrorKeychainSaveFailed
        case .keychainClearFailed:
            CoreL10n.updateErrorKeychainDeleteFailed
        case .tokenFileSaveFailed:
            CoreL10n.updateErrorLocalFileSaveFailed
        case .runningFromReadOnlyVolume:
            CoreL10n.updateErrorReadOnlyVolume
        case .invalidInstallPath:
            CoreL10n.updateErrorUnsafeInstallLocation
        case .invalidBundleIdentifier(let expected, let actual):
            CoreL10n.updateErrorBundleIDMismatch(expected, actual ?? CoreL10n.updateErrorUnknownBundleID)
        case .missingMainExecutable:
            CoreL10n.updateErrorMissingExecutable
        case .codeSignatureInvalid:
            CoreL10n.updateErrorInvalidCodeSignature
        case .extractionFailed:
            CoreL10n.updateErrorExtractionFailed
        case .installFailed(let message):
            message
        }
    }
}

public enum UpdateUserMessage {
    public static func message(for error: Error, secrets: [String] = []) -> String {
        let base: String
        if let failure = error as? UpdateFailure {
            base = failure.description
        } else {
            let raw = String(describing: error)
            base = raw.isEmpty ? CoreL10n.updateErrorInstallFailedGeneric : CoreL10n.updateErrorInstallFailedDetail(raw)
        }
        return QuotaSecretRedactor.redact(base, secrets: secrets)
    }
}
