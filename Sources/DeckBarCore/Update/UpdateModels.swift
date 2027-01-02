import Foundation

public struct AppUpdateConfig: Equatable, Sendable, Codable {
    public static let defaultWebsiteManifestURL = "https://deckbar.wangdada8208.xyz/api/updates/latest.json"
    public static let manifestURLEnvironmentKey = "DECKBAR_UPDATE_MANIFEST_URL"
    public static let defaultCheckIntervalSeconds: TimeInterval = 86_400

    public var autoCheckEnabled: Bool = true
    public var checkIntervalSeconds: TimeInterval = AppUpdateConfig.defaultCheckIntervalSeconds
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

    public static func isGitHubHost(_ host: String?) -> Bool {
        guard let lower = host?.lowercased() else { return false }
        return lower == "api.github.com" || lower == "github.com"
    }

    public static func isGitHubURL(_ urlString: String?) -> Bool {
        guard let urlString, let url = URL(string: urlString) else { return false }
        return isGitHubHost(url.host)
    }

    public func requiresAuthentication(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        guard let manifestURLString = resolvedManifestURL(environment: environment),
              let manifestURL = URL(string: manifestURLString) else {
            return true
        }
        return Self.isGitHubHost(manifestURL.host)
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
    case readyToInstall(AvailableUpdate)
    case installing(version: SemanticVersion)
    case failed(message: String)
}

public struct SilentUpdateGuardState: Equatable, Sendable {
    public var isPopoverOpen: Bool
    public var isBuiltInBlackoutActive: Bool
    public var isClamshellActive: Bool

    public init(
        isPopoverOpen: Bool = false,
        isBuiltInBlackoutActive: Bool = false,
        isClamshellActive: Bool = false
    ) {
        self.isPopoverOpen = isPopoverOpen
        self.isBuiltInBlackoutActive = isBuiltInBlackoutActive
        self.isClamshellActive = isClamshellActive
    }

    public var isSafeToInstallAndRestart: Bool {
        !isPopoverOpen && !isBuiltInBlackoutActive && !isClamshellActive
    }
}

public protocol SilentUpdateFailureStore: Sendable {
    func loadFailedVersion() -> SemanticVersion?
    func saveFailedVersion(_ version: SemanticVersion?)
}

public struct UserDefaultsSilentUpdateFailureStore: SilentUpdateFailureStore {
    public static let defaultKey = "updates.failedSilentInstallVersion"
    private let suiteName: String?
    private let key: String

    public init(suiteName: String? = nil, key: String = defaultKey) {
        self.suiteName = suiteName
        self.key = key
    }

    private var defaults: UserDefaults {
        suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    public func loadFailedVersion() -> SemanticVersion? {
        defaults.string(forKey: key).flatMap(SemanticVersion.init(parsing:))
    }

    public func saveFailedVersion(_ version: SemanticVersion?) {
        if let version {
            defaults.set(version.description, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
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
            "发布信息格式不正确。请稍后重试，或到项目发布页手动下载。"
        case .invalidReleaseVersion(let tagName):
            "发布版本号 \(tagName) 无法识别。请到项目发布页手动下载。"
        case .noCompatibleAsset(let architecture):
            "新版本没有适配当前 \(architecture) 芯片的安装包。请到项目发布页手动下载。"
        case .checksumManifestMissing:
            "新版本缺少完整性校验文件。为保护您的 Mac，已停止更新。"
        case .checksumMissing(let fileName):
            "完整性校验文件中没有 \(fileName) 的指纹。为保护您的 Mac，已停止更新。"
        case .invalidChecksumManifest:
            "完整性校验文件已损坏。为保护您的 Mac，已停止更新。"
        case .checksumMismatch:
            "下载文件没有通过完整性校验。为保护您的 Mac，已删除下载文件并停止更新。"
        case .unauthorizedPrivateRepository:
            "无权访问私有仓库的更新。请先运行 gh auth login，或在设置中保存个人访问令牌。"
        case .releaseNotFound:
            "没有找到可用的发布信息。若仓库是私有的，请先运行 gh auth login，或在设置中保存个人访问令牌。"
        case .apiRateLimited:
            "GitHub 暂时限制了检查次数。请稍后再试。"
        case .unexpectedHTTPStatus(let statusCode):
            "GitHub 返回了异常状态（\(statusCode)）。请稍后再试。"
        case .networkUnavailable:
            "当前无法连接 GitHub。请检查网络后重试。"
        case .downloadFailed:
            "更新包下载失败。请检查网络后重试。"
        case .invalidToken:
            "个人访问令牌为空或格式无效。请重新输入。"
        case .keychainClearFailed:
            "无法从钥匙串清除令牌。请稍后再试。"
        case .tokenFileSaveFailed:
            "无法把令牌保存到本地文件。请稍后再试。"
        case .runningFromReadOnlyVolume:
            "DeckBar 正在只读安装映像中运行，不能原地替换。请先将 DeckBar.app 拖入“应用程序”文件夹，再使用一键更新。"
        case .invalidInstallPath:
            "当前安装位置不安全，不能执行一键更新。"
        case .invalidBundleIdentifier(let expected, let actual):
            "更新包身份不正确。期望为 \(expected)，实际为 \(actual ?? "未知")。为保护您的 Mac，已停止更新。"
        case .missingMainExecutable:
            "更新包缺少主程序。为保护您的 Mac，已停止更新。"
        case .codeSignatureInvalid:
            "更新包的代码签名无效。为保护您的 Mac，已停止更新。"
        case .extractionFailed:
            "更新包解压失败。请重新下载后再试。"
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
            base = raw.isEmpty ? "更新失败。请稍后重试。" : "更新失败。\(raw)"
        }
        return QuotaSecretRedactor.redact(base, secrets: secrets)
    }
}
