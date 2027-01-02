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
    private struct PendingStagedUpdate {
        let update: AvailableUpdate
        let staged: UpdateStagedInstallation
    }

    private enum FetchOutcome {
        case skipped
        case available(AvailableUpdate)
        case upToDate(Date)
        case failed(String)
    }

    public private(set) var state: UpdateState = .idle
    public private(set) var authenticationSource: UpdateAuthSource = .none
    public private(set) var failedSilentInstallVersion: SemanticVersion?
    public var hasPendingStagedUpdate: Bool { pendingStagedUpdate != nil }

    private var config: AppUpdateConfig
    private let currentVersion: SemanticVersion
    private let architecture: String
    private let networkBackend: any UpdateNetworkBackend
    private let installerBackend: any UpdateInstallerBackend
    private let authProvider: any UpdateAuthProvider
    private let clock: any Clock
    private let failedSilentVersionStore: (any SilentUpdateFailureStore)?
    private var finishInstallation: @Sendable () async -> Void
    private var stateObserver: (@Sendable (UpdateState) -> Void)?
    private var lastAutomaticCheckAt: Date?
    private var pendingStagedUpdate: PendingStagedUpdate?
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
        failedSilentVersionStore: (any SilentUpdateFailureStore)? = nil,
        finishInstallation: (@Sendable () async -> Void)? = nil
    ) {
        self.config = config
        self.currentVersion = currentVersion
        self.architecture = architecture
        self.networkBackend = networkBackend
        self.installerBackend = installerBackend
        self.authProvider = authProvider
        self.clock = clock
        self.failedSilentVersionStore = failedSilentVersionStore
        if let stored = failedSilentVersionStore?.loadFailedVersion() {
            if stored > currentVersion {
                self.failedSilentInstallVersion = stored
            } else {
                failedSilentVersionStore?.saveFailedVersion(nil)
            }
        }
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
        switch await fetchLatestReleaseOutcome(manual: manual) {
        case .skipped:
            return false
        case .available(let update):
            if let pending = pendingStagedUpdate, pending.update.version == update.version {
                pendingStagedUpdate = PendingStagedUpdate(update: update, staged: pending.staged)
                transition(to: .readyToInstall(update))
                return true
            }
            discardPendingStagedUpdate()
            transition(to: .available(update))
            return true
        case .upToDate(let checkedAt):
            discardPendingStagedUpdate()
            transition(to: .upToDate(checkedAt: checkedAt))
            return false
        case .failed(let message):
            if !manual, let pending = pendingStagedUpdate {
                transition(to: .readyToInstall(pending.update))
                return false
            }
            transition(to: .failed(message: message))
            return false
        }
    }

    @discardableResult
    public func performAutomaticUpdate(
        isSafeToInstall: @escaping @Sendable () async -> Bool
    ) async -> Bool {
        guard config.autoCheckEnabled, !isChecking, !isInstalling else { return false }
        let priorFailedMessage: String? = {
            if case .failed(let message) = state { return message }
            return nil
        }()
        switch await fetchLatestReleaseOutcome(manual: false) {
        case .skipped:
            return false
        case .upToDate(let checkedAt):
            discardPendingStagedUpdate()
            transition(to: .upToDate(checkedAt: checkedAt))
            return false
        case .failed(let message):
            if let pending = pendingStagedUpdate {
                transition(to: .readyToInstall(pending.update))
                return false
            }
            transition(to: .failed(message: message))
            return false
        case .available(let update):
            if let failedVersion = failedSilentInstallVersion {
                if update.version <= failedVersion {
                    transition(
                        to: .failed(
                            message: priorFailedMessage ?? "版本 v\(update.version) 自动更新曾失败，已暂停自动重试；可在设置中手动更新。"
                        )
                    )
                    return false
                }
                clearFailedSilentInstallVersion()
            }
            if let pending = pendingStagedUpdate, pending.update.version == update.version {
                pendingStagedUpdate = PendingStagedUpdate(update: update, staged: pending.staged)
                transition(to: .readyToInstall(update))
                return await commitPendingSilentUpdateIfSafe(isSafeToInstall: isSafeToInstall)
            }
            discardPendingStagedUpdate()
            return await downloadStageAndInstall(
                update: update,
                isSilentAutomatic: true,
                isSafeToInstall: isSafeToInstall
            )
        }
    }

    @discardableResult
    public func commitPendingSilentUpdateIfSafe(
        isSafeToInstall: @escaping @Sendable () async -> Bool
    ) async -> Bool {
        guard !isInstalling, !isChecking, config.autoCheckEnabled, let pending = pendingStagedUpdate else {
            return false
        }
        isInstalling = true
        operationGeneration &+= 1
        let generation = operationGeneration
        let safeNow = await isSafeToInstall()
        guard generation == operationGeneration, config.autoCheckEnabled, safeNow else {
            isInstalling = false
            return false
        }
        pendingStagedUpdate = nil
        do {
            transition(to: .installing(version: pending.update.version))
            try await installerBackend.scheduleInstallation(of: pending.staged)
            await finishInstallation()
            isInstalling = false
            return true
        } catch {
            isInstalling = false
            cleanupTemporaryItem(pending.staged.stagingDirectoryURL)
            cleanupTemporaryItem(pending.staged.archiveURL)
            recordFailedSilentInstallVersion(pending.update.version)
            guard generation == operationGeneration else { return false }
            transition(to: .failed(message: UpdateUserMessage.message(for: error)))
            return false
        }
    }

    @discardableResult
    public func installAvailableUpdate() async -> Bool {
        guard !isInstalling, !isChecking else { return false }
        switch state {
        case .available(let update):
            clearFailedSilentInstallVersion()
            return await downloadStageAndInstall(
                update: update,
                isSilentAutomatic: false,
                isSafeToInstall: nil
            )
        case .readyToInstall(let update):
            clearFailedSilentInstallVersion()
            guard let pending = pendingStagedUpdate else {
                return await downloadStageAndInstall(
                    update: update,
                    isSilentAutomatic: false,
                    isSafeToInstall: nil
                )
            }
            isInstalling = true
            operationGeneration &+= 1
            let generation = operationGeneration
            pendingStagedUpdate = nil
            do {
                transition(to: .installing(version: pending.update.version))
                try await installerBackend.scheduleInstallation(of: pending.staged)
                await finishInstallation()
                isInstalling = false
                return true
            } catch {
                isInstalling = false
                cleanupTemporaryItem(pending.staged.stagingDirectoryURL)
                cleanupTemporaryItem(pending.staged.archiveURL)
                guard generation == operationGeneration else { return false }
                transition(to: .failed(message: UpdateUserMessage.message(for: error)))
                return false
            }
        case .idle, .checking, .upToDate, .downloading, .verifying, .installing, .failed:
            return false
        }
    }

    private func fetchLatestReleaseOutcome(manual: Bool) async -> FetchOutcome {
        guard !isChecking, !isInstalling else { return .skipped }
        if !manual {
            guard config.autoCheckEnabled else { return .skipped }
            if let lastAutomaticCheckAt,
               clock.now().timeIntervalSince(lastAutomaticCheckAt) < config.checkIntervalSeconds {
                return .skipped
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
                    return .skipped
                }
            }
            let response = try await networkBackend.fetchLatestRelease(config: config, authentication: authentication)
            guard generation == operationGeneration else {
                isChecking = false
                return .skipped
            }
            if let failure = GitHubReleaseParser.failure(forHTTPStatus: response.statusCode, responseBody: response.data) {
                throw failure
            }
            let update = try GitHubReleaseParser.parseLatestRelease(data: response.data, architecture: architecture)
            let checkedAt = clock.now()
            lastAutomaticCheckAt = checkedAt
            isChecking = false
            guard generation == operationGeneration else { return .skipped }

            if update.version > currentVersion {
                return .available(update)
            }
            return .upToDate(checkedAt)
        } catch {
            isChecking = false
            // A failed attempt still counts for throttling, otherwise a
            // private repo without a token (401) or a rate-limited client
            // would retry on every launch / scheduler tick.
            lastAutomaticCheckAt = clock.now()
            guard generation == operationGeneration else { return .skipped }
            let secrets = authentication.token.map { [$0] } ?? []
            return .failed(UpdateUserMessage.message(for: error, secrets: secrets))
        }
    }

    private func downloadStageAndInstall(
        update: AvailableUpdate,
        isSilentAutomatic: Bool,
        isSafeToInstall: (@Sendable () async -> Bool)?
    ) async -> Bool {
        isInstalling = true
        operationGeneration &+= 1
        let generation = operationGeneration
        var authentication = UpdateAuthentication.none
        var downloadedArchiveURL: URL?
        var stagedInstallation: UpdateStagedInstallation?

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
                cleanupTemporaryItem(archiveURL)
                downloadedArchiveURL = nil
                isInstalling = false
                return false
            }

            transition(to: .verifying(version: update.version))
            let staged = try await installerBackend.verifyAndStage(
                update: update,
                archiveURL: archiveURL,
                expectedSHA256: expectedSHA256
            )
            stagedInstallation = staged

            if isSilentAutomatic {
                guard generation == operationGeneration else {
                    cleanupTemporaryItem(staged.stagingDirectoryURL)
                    cleanupTemporaryItem(staged.archiveURL)
                    cleanupTemporaryItem(archiveURL)
                    isInstalling = false
                    return false
                }
                let safeToInstallNow: Bool
                if config.autoCheckEnabled {
                    let guardAllows = await (isSafeToInstall?() ?? true)
                    safeToInstallNow = config.autoCheckEnabled && guardAllows
                } else {
                    safeToInstallNow = false
                }
                guard generation == operationGeneration else {
                    cleanupTemporaryItem(staged.stagingDirectoryURL)
                    cleanupTemporaryItem(staged.archiveURL)
                    cleanupTemporaryItem(archiveURL)
                    isInstalling = false
                    return false
                }
                if !safeToInstallNow {
                    pendingStagedUpdate = PendingStagedUpdate(update: update, staged: staged)
                    isInstalling = false
                    transition(to: .readyToInstall(update))
                    return false
                }
            }

            transition(to: .installing(version: update.version))
            try await installerBackend.scheduleInstallation(of: staged)
            await finishInstallation()
            isInstalling = false
            return true
        } catch {
            isInstalling = false
            if let staged = stagedInstallation {
                cleanupTemporaryItem(staged.stagingDirectoryURL)
                cleanupTemporaryItem(staged.archiveURL)
            }
            if let archiveToRemove = downloadedArchiveURL {
                cleanupTemporaryItem(archiveToRemove)
                downloadedArchiveURL = nil
            }
            if isSilentAutomatic {
                recordFailedSilentInstallVersion(update.version)
            }
            guard generation == operationGeneration else { return false }
            let secrets = authentication.token.map { [$0] } ?? []
            transition(to: .failed(message: UpdateUserMessage.message(for: error, secrets: secrets)))
            return false
        }
    }

    private func recordFailedSilentInstallVersion(_ version: SemanticVersion) {
        failedSilentInstallVersion = version
        failedSilentVersionStore?.saveFailedVersion(version)
    }

    private func clearFailedSilentInstallVersion() {
        guard failedSilentInstallVersion != nil else { return }
        failedSilentInstallVersion = nil
        failedSilentVersionStore?.saveFailedVersion(nil)
    }

    private func discardPendingStagedUpdate() {
        guard let pending = pendingStagedUpdate else { return }
        pendingStagedUpdate = nil
        cleanupTemporaryItem(pending.staged.stagingDirectoryURL)
        cleanupTemporaryItem(pending.staged.archiveURL)
    }

    private func cleanupTemporaryItem(_ url: URL) {
        let tempRoot = FileManager.default.temporaryDirectory.standardizedFileURL.resolvingSymlinksInPath().path
        let prefix = tempRoot.hasSuffix("/") ? tempRoot : tempRoot + "/"
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        guard resolved.path.hasPrefix(prefix), resolved.path.count > prefix.count else { return }
        try? FileManager.default.removeItem(at: resolved)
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
