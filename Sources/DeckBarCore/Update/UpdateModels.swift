import Foundation

public struct AppUpdateConfig: Equatable, Sendable, Codable {
    public var owner: String
    public var repo: String
    public var autoCheckEnabled: Bool
    public var checkIntervalSeconds: TimeInterval

    public init(
        owner: String = "wangdada8208",
        repo: String = "DeckBar",
        autoCheckEnabled: Bool = true,
        checkIntervalSeconds: TimeInterval = 21_600
    ) {
        self.owner = owner
        self.repo = repo
        self.autoCheckEnabled = autoCheckEnabled
        self.checkIntervalSeconds = checkIntervalSeconds
    }
}

public struct ReleaseAsset: Equatable, Sendable, Codable {
    public let id: Int
    public let name: String
    public let apiURL: String
    public let browserDownloadURL: String
    public let sizeBytes: Int64

    public init(id: Int, name: String, apiURL: String, browserDownloadURL: String, sizeBytes: Int64) {
        self.id = id
        self.name = name
        self.apiURL = apiURL
        self.browserDownloadURL = browserDownloadURL
        self.sizeBytes = sizeBytes
    }
}

public struct AvailableUpdate: Equatable, Sendable, Codable {
    public let version: SemanticVersion
    public let tagName: String
    public let releaseURL: String
    public let releaseNotes: String
    public let zipAsset: ReleaseAsset
    public let checksumAsset: ReleaseAsset?
    public let publishedAt: Date?

    public init(
        version: SemanticVersion,
        tagName: String,
        releaseURL: String,
        releaseNotes: String,
        zipAsset: ReleaseAsset,
        checksumAsset: ReleaseAsset?,
        publishedAt: Date?
    ) {
        self.version = version
        self.tagName = tagName
        self.releaseURL = releaseURL
        self.releaseNotes = releaseNotes
        self.zipAsset = zipAsset
        self.checksumAsset = checksumAsset
        self.publishedAt = publishedAt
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
        case .keychainSaveFailed:
            "无法把令牌保存到钥匙串。请稍后再试。"
        case .keychainClearFailed:
            "无法从钥匙串清除令牌。请稍后再试。"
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
