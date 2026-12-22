import Foundation

public protocol UpdateNetworkBackend: Sendable {
    func fetchLatestRelease(config: AppUpdateConfig, authentication: UpdateAuthentication) async throws -> UpdateHTTPResponse
    func downloadAssetData(_ asset: ReleaseAsset, authentication: UpdateAuthentication) async throws -> Data
    func downloadAssetToFile(
        _ asset: ReleaseAsset,
        authentication: UpdateAuthentication,
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws -> URL
}

public protocol UpdateInstallerBackend: Sendable {
    func verifyAndStage(update: AvailableUpdate, archiveURL: URL, expectedSHA256: String) async throws -> UpdateStagedInstallation
    func scheduleInstallation(of stagedInstallation: UpdateStagedInstallation) async throws
}

public protocol UpdateAuthProvider: Sendable {
    func authentication() async -> UpdateAuthentication
    func saveToken(_ token: String) async throws
    func clearToken() async throws
}

public actor AppUpdaterService {
    public private(set) var state: UpdateState = .idle
    public private(set) var authenticationSource: UpdateAuthSource = .none

    private var config: AppUpdateConfig
    private let currentVersion: SemanticVersion
    private let architecture: String
    private let networkBackend: any UpdateNetworkBackend
    private let installerBackend: any UpdateInstallerBackend
    private let authProvider: any UpdateAuthProvider
    private let clock: any Clock
    private var finishInstallation: @Sendable () async -> Void
    private var stateObserver: (@Sendable (UpdateState) -> Void)?
    private var lastAutomaticCheckAt: Date?
    private var isChecking = false
    private var isInstalling = false
    private var operationGeneration: UInt64 = 0

    public init(
        config: AppUpdateConfig = .default,
        currentVersion: SemanticVersion,
        architecture: String = GitHubReleaseParser.currentArchitecture,
        networkBackend: any UpdateNetworkBackend,
        installerBackend: any UpdateInstallerBackend,
        authProvider: any UpdateAuthProvider,
        clock: any Clock = SystemClock(),
        finishInstallation: (@Sendable () async -> Void)? = nil
    ) {
        self.config = config
        self.currentVersion = currentVersion
        self.architecture = architecture
        self.networkBackend = networkBackend
        self.installerBackend = installerBackend
        self.authProvider = authProvider
        self.clock = clock
        self.finishInstallation = finishInstallation ?? {}
    }

    public func setStateObserver(_ observer: (@Sendable (UpdateState) -> Void)?) {
        stateObserver = observer
        observer?(state)
    }

    public func setFinishInstallationHandler(_ handler: @escaping @Sendable () async -> Void) {
        finishInstallation = handler
    }

    public func setAutoCheckEnabled(_ enabled: Bool) {
        config.autoCheckEnabled = enabled
    }

    @discardableResult
    public func refreshAuthentication() async -> UpdateAuthentication {
        let authentication = await authProvider.authentication()
        authenticationSource = authentication.source
        return authentication
    }

    public func saveToken(_ token: String) async throws {
        try await authProvider.saveToken(token)
        _ = await refreshAuthentication()
    }

    public func clearToken() async throws {
        try await authProvider.clearToken()
        let authentication = await authProvider.authentication()
        authenticationSource = authentication.source
    }

    @discardableResult
    public func checkForUpdates(manual: Bool = false) async -> Bool {
        guard !isChecking, !isInstalling else { return false }
        if !manual {
            guard config.autoCheckEnabled else { return false }
            if let lastAutomaticCheckAt,
               clock.now().timeIntervalSince(lastAutomaticCheckAt) < config.checkIntervalSeconds {
                return false
            }
        }

        isChecking = true
        operationGeneration &+= 1
        let generation = operationGeneration
        transition(to: .checking)
        var authentication = UpdateAuthentication.none

        do {
            if config.requiresAuthentication() {
                authentication = await refreshAuthentication()
                guard generation == operationGeneration else {
                    isChecking = false
                    return false
                }
            }
            let response = try await networkBackend.fetchLatestRelease(config: config, authentication: authentication)
            guard generation == operationGeneration else {
                isChecking = false
                return false
            }
            if let failure = GitHubReleaseParser.failure(forHTTPStatus: response.statusCode, responseBody: response.data) {
                throw failure
            }
            let update = try GitHubReleaseParser.parseLatestRelease(data: response.data, architecture: architecture)
            let checkedAt = clock.now()
            lastAutomaticCheckAt = checkedAt
            isChecking = false
            guard generation == operationGeneration else { return false }

            if update.version > currentVersion {
                transition(to: .available(update))
                return true
            }
            transition(to: .upToDate(checkedAt: checkedAt))
            return false
        } catch {
            isChecking = false
            // A failed attempt still counts for throttling, otherwise a
            // private repo without a token (401) or a rate-limited client
            // would retry on every launch / scheduler tick.
            lastAutomaticCheckAt = clock.now()
            guard generation == operationGeneration else { return false }
            let secrets = authentication.token.map { [$0] } ?? []
            transition(to: .failed(
                message: UpdateUserMessage.message(for: error, secrets: secrets),
                retryableUpdate: nil,
                requiresCredentials: Self.requiresCredentials(for: error)
            ))
            return false
        }
    }

    @discardableResult
    public func installAvailableUpdate() async -> Bool {
        guard !isInstalling, !isChecking, case .available(let update) = state else { return false }
        return await performInstall(of: update)
    }

    @discardableResult
    public func retryLastUpdate() async -> Bool {
        guard !isInstalling, !isChecking else { return false }
        guard case .failed(_, let retryableUpdate, _) = state else { return false }
        if let update = retryableUpdate {
            return await performInstall(of: update)
        }
        return await checkForUpdates(manual: true)
    }

    private func performInstall(of update: AvailableUpdate) async -> Bool {
        isInstalling = true
        operationGeneration &+= 1
        let generation = operationGeneration
        transition(to: .preparing(version: update.version))
        var authentication = UpdateAuthentication.none
        // Hoisted so generation-invalidated / failed installs can clean up
        // the downloaded archive instead of leaking it in tmp (P2-7).
        var downloadedArchiveURL: URL?

        do {
            if Self.requiresAuthentication(for: update) {
                authentication = await refreshAuthentication()
                guard generation == operationGeneration else {
                    isInstalling = false
                    return false
                }
            }
            let expectedSHA256: String
            if let manifestSHA = update.expectedSHA256 {
                let normalized = manifestSHA.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard GitHubReleaseParser.isValidSHA256Hex(normalized) else {
                    throw UpdateFailure.invalidChecksumManifest
                }
                expectedSHA256 = normalized
            } else {
                guard let checksumAsset = update.checksumAsset else {
                    throw UpdateFailure.checksumManifestMissing
                }
                let checksumData = try await networkBackend.downloadAssetData(checksumAsset, authentication: authentication)
                guard generation == operationGeneration else {
                    isInstalling = false
                    return false
                }
                guard let checksumText = String(data: checksumData, encoding: .utf8) else {
                    throw UpdateFailure.invalidChecksumManifest
                }
                expectedSHA256 = try GitHubReleaseParser.parseSHA256Sums(checksumText, fileName: update.zipAsset.name)
            }

            transition(to: .downloading(version: update.version, progress: 0))
            let progressHandler: @Sendable (Double) async -> Void = { [weak self] progress in
                await self?.updateDownloadProgress(version: update.version, progress: progress, generation: generation)
            }
            let archiveURL = try await networkBackend.downloadAssetToFile(
                update.zipAsset,
                authentication: authentication,
                progress: progressHandler
            )
            downloadedArchiveURL = archiveURL
            guard generation == operationGeneration else {
                if let archiveToRemove = downloadedArchiveURL {
                    try? FileManager.default.removeItem(at: archiveToRemove)
                    downloadedArchiveURL = nil
                }
                isInstalling = false
                return false
            }

            transition(to: .verifying(version: update.version))
            let stagedInstallation = try await installerBackend.verifyAndStage(
                update: update,
                archiveURL: archiveURL,
                expectedSHA256: expectedSHA256
            )

            transition(to: .installing(version: update.version))
            try await installerBackend.scheduleInstallation(of: stagedInstallation)
            await finishInstallation()
            isInstalling = false
            return true
        } catch {
            isInstalling = false
            if let archiveToRemove = downloadedArchiveURL {
                try? FileManager.default.removeItem(at: archiveToRemove)
                downloadedArchiveURL = nil
            }
            guard generation == operationGeneration else { return false }
            let secrets = authentication.token.map { [$0] } ?? []
            transition(to: .failed(
                message: UpdateUserMessage.message(for: error, secrets: secrets),
                retryableUpdate: update,
                requiresCredentials: Self.requiresCredentials(for: error)
            ))
            return false
        }
    }

    private static func requiresCredentials(for error: Error) -> Bool {
        (error as? UpdateFailure)?.requiresCredentials ?? false
    }

    private static func requiresAuthentication(for update: AvailableUpdate) -> Bool {
        if AppUpdateConfig.isGitHubURL(update.zipAsset.apiURL) {
            return true
        }
        if update.expectedSHA256 == nil,
           let checksumURL = update.checksumAsset?.apiURL,
           AppUpdateConfig.isGitHubURL(checksumURL) {
            return true
        }
        return false
    }

    private func updateDownloadProgress(version: SemanticVersion, progress: Double, generation: UInt64) {
        guard generation == operationGeneration else { return }
        guard case .downloading(let currentVersion, _) = state, currentVersion == version else { return }
        transition(to: .downloading(version: version, progress: min(1, max(0, progress))))
    }

    private func transition(to newState: UpdateState) {
        state = newState
        stateObserver?(newState)
    }
}
