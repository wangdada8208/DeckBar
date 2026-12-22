#if os(macOS)
import DeckBarCore
import Foundation

public final class MacUpdateNetworkBackend: UpdateNetworkBackend, @unchecked Sendable {
    private let session: URLSession
    private let sessionDelegate: UpdateNetworkSessionDelegate

    public init() {
        let sessionDelegate = UpdateNetworkSessionDelegate()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 1_800
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.waitsForConnectivity = true
        self.sessionDelegate = sessionDelegate
        self.session = URLSession(configuration: configuration, delegate: sessionDelegate, delegateQueue: nil)
    }

    public func fetchLatestRelease(config: AppUpdateConfig, authentication: UpdateAuthentication) async throws -> UpdateHTTPResponse {
        if let manifestURLString = config.resolvedManifestURL(),
           let manifestURL = URL(string: manifestURLString) {
            var request = URLRequest(url: manifestURL)
            request.httpMethod = "GET"
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("DeckBar-Updater", forHTTPHeaderField: "User-Agent")
            // Website unified update feed never requires a GitHub token;
            // only attach Authorization if explicitly pointed at api.github.com.
            if Self.isGitHubAPIHost(manifestURL.host) {
                applyAuthentication(authentication, to: &request)
            }
            let (data, response) = try await dataForRequest(request)
            return UpdateHTTPResponse(statusCode: response.statusCode, data: data)
        }

        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.github.com"
        components.path = "/repos/\(config.owner)/\(config.repo)/releases/latest"
        guard let url = components.url else {
            throw UpdateFailure.invalidReleasePayload
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("DeckBar-Updater", forHTTPHeaderField: "User-Agent")
        applyAuthentication(authentication, to: &request)

        let (data, response) = try await dataForRequest(request)
        return UpdateHTTPResponse(statusCode: response.statusCode, data: data)
    }

    public func downloadAssetData(_ asset: ReleaseAsset, authentication: UpdateAuthentication) async throws -> Data {
        let request = try makeAssetRequest(asset: asset, authentication: authentication)
        let (data, response) = try await dataForRequest(request)
        if let failure = Self.failure(forHTTPStatus: response.statusCode) {
            throw failure
        }
        return data
    }

    public func downloadAssetToFile(
        _ asset: ReleaseAsset,
        authentication: UpdateAuthentication,
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws -> URL {
        let request = try makeAssetRequest(asset: asset, authentication: authentication)
        let fileManager = FileManager.default
        let directoryURL = fileManager.temporaryDirectory
            .appendingPathComponent("DeckBarUpdateDownload-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let destinationURL: URL
        do {
            destinationURL = try Self.validatedDestinationURL(forAssetNamed: asset.name, in: directoryURL)
        } catch {
            try? fileManager.removeItem(at: directoryURL)
            throw error
        }

        return try await withCheckedThrowingContinuation { continuation in
            let task = session.downloadTask(with: request)
            sessionDelegate.registerDownload(
                taskIdentifier: task.taskIdentifier,
                destinationURL: destinationURL,
                expectedBytes: asset.sizeBytes,
                progress: progress,
                completion: continuation
            )
            task.resume()
        }
    }

    private func applyAuthentication(_ authentication: UpdateAuthentication, to request: inout URLRequest) {
        guard let token = authentication.token, !token.isEmpty else { return }
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    }

    private func makeAssetRequest(asset: ReleaseAsset, authentication: UpdateAuthentication) throws -> URLRequest {
        guard let url = URL(string: asset.apiURL) else {
            throw UpdateFailure.invalidReleasePayload
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        request.setValue("DeckBar-Updater", forHTTPHeaderField: "User-Agent")
        if Self.isGitHubAPIHost(url.host) {
            applyAuthentication(authentication, to: &request)
        }
        return request
    }

    private static func isGitHubAPIHost(_ host: String?) -> Bool {
        guard let lower = host?.lowercased() else { return false }
        return lower == "api.github.com" || lower == "github.com"
    }

    private func dataForRequest(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw UpdateFailure.networkUnavailable
            }
            return (data, httpResponse)
        } catch let error as UpdateFailure {
            throw error
        } catch let error as URLError {
            switch error.code {
            case .cancelled:
                throw UpdateFailure.downloadFailed
            default:
                throw UpdateFailure.networkUnavailable
            }
        } catch {
            throw UpdateFailure.networkUnavailable
        }
    }

    static func safeFileName(_ name: String) -> String {
        guard !name.isEmpty,
              name != ".",
              name != "..",
              !name.contains("/"),
              !name.contains("\\"),
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return "DeckBar-update.zip"
        }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed != ".", trimmed != ".." else {
            return "DeckBar-update.zip"
        }
        return trimmed
    }

    static func validatedDestinationURL(forAssetNamed name: String, in directoryURL: URL) throws -> URL {
        let resolvedDirectory = directoryURL.standardizedFileURL.resolvingSymlinksInPath()
        let destinationURL = resolvedDirectory.appendingPathComponent(safeFileName(name), isDirectory: false)
        let resolvedDestination = destinationURL.standardizedFileURL.resolvingSymlinksInPath()
        guard resolvedDestination.deletingLastPathComponent().path == resolvedDirectory.path,
              resolvedDestination.path != resolvedDirectory.path else {
            throw UpdateFailure.downloadFailed
        }
        return resolvedDestination
    }

    static func failure(forHTTPStatus statusCode: Int) -> UpdateFailure? {
        GitHubReleaseParser.failure(forHTTPStatus: statusCode)
    }
}

private final class UpdateNetworkSessionDelegate: NSObject, URLSessionTaskDelegate, URLSessionDownloadDelegate, @unchecked Sendable {
    private struct DownloadState {
        let destinationURL: URL
        let expectedBytes: Int64
        let progress: @Sendable (Double) async -> Void
        let completion: CheckedContinuation<URL, any Error>
    }

    private let lock = NSLock()
    private var downloads: [Int: DownloadState] = [:]

    func registerDownload(
        taskIdentifier: Int,
        destinationURL: URL,
        expectedBytes: Int64,
        progress: @escaping @Sendable (Double) async -> Void,
        completion: CheckedContinuation<URL, any Error>
    ) {
        lock.lock()
        downloads[taskIdentifier] = DownloadState(
            destinationURL: destinationURL,
            expectedBytes: expectedBytes,
            progress: progress,
            completion: completion
        )
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        var redirectedRequest = request
        let originalHost = task.originalRequest?.url?.host?.lowercased()
        let redirectedHost = request.url?.host?.lowercased()
        if originalHost != redirectedHost {
            redirectedRequest.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        completionHandler(redirectedRequest)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let state = downloadState(for: downloadTask.taskIdentifier) else { return }
        let expectedBytes = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : state.expectedBytes
        guard expectedBytes > 0 else { return }
        let progress = min(1, max(0, Double(totalBytesWritten) / Double(expectedBytes)))
        reportProgress(state.progress, value: progress)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let state = downloadState(for: downloadTask.taskIdentifier) else { return }
        if let httpResponse = downloadTask.response as? HTTPURLResponse,
           let failure = MacUpdateNetworkBackend.failure(forHTTPStatus: httpResponse.statusCode) {
            finishDownload(taskIdentifier: downloadTask.taskIdentifier, result: .failure(failure))
            return
        }

        do {
            let fileManager = FileManager.default
            if fileManager.fileExists(atPath: state.destinationURL.path) {
                try fileManager.removeItem(at: state.destinationURL)
            }
            try fileManager.moveItem(at: location, to: state.destinationURL)
            if state.expectedBytes > 0 {
                let attributes = try fileManager.attributesOfItem(atPath: state.destinationURL.path)
                let actualBytes = (attributes[.size] as? NSNumber)?.int64Value ?? 0
                guard actualBytes == state.expectedBytes else {
                    throw UpdateFailure.downloadFailed
                }
            }
            reportProgress(state.progress, value: 1)
            finishDownload(taskIdentifier: downloadTask.taskIdentifier, result: .success(state.destinationURL))
        } catch let error as UpdateFailure {
            finishDownload(taskIdentifier: downloadTask.taskIdentifier, result: .failure(error))
        } catch {
            finishDownload(taskIdentifier: downloadTask.taskIdentifier, result: .failure(UpdateFailure.downloadFailed))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard error != nil else { return }
        finishDownload(taskIdentifier: task.taskIdentifier, result: .failure(UpdateFailure.downloadFailed))
    }

    private func downloadState(for taskIdentifier: Int) -> DownloadState? {
        lock.lock()
        let state = downloads[taskIdentifier]
        lock.unlock()
        return state
    }

    private func finishDownload(taskIdentifier: Int, result: Result<URL, any Error>) {
        lock.lock()
        let state = downloads.removeValue(forKey: taskIdentifier)
        lock.unlock()
        state?.completion.resume(with: result)
    }

    private func reportProgress(_ progress: @escaping @Sendable (Double) async -> Void, value: Double) {
        Task {
            await progress(value)
        }
    }
}
#endif
