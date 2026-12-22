import DeckBarCore
import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct MacQuotaHTTPClient: QuotaHTTPClient {
    private let session: URLSession
    private let defaultTimeout: TimeInterval

    public init(timeout: TimeInterval = QuotaHTTPTimeout.request) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        self.session = URLSession(configuration: configuration)
        self.defaultTimeout = timeout
    }

    public func send(_ request: QuotaHTTPRequest) async -> Result<QuotaHTTPResponse, QuotaHTTPFailure> {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method.rawValue
        urlRequest.timeoutInterval = min(max(request.timeout, 1), max(defaultTimeout, 1))
        urlRequest.httpBody = request.body
        for (name, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }

        do {
            let (data, response) = try await session.data(for: urlRequest)
            guard let httpResponse = response as? HTTPURLResponse else {
                return .failure(.invalidResponse)
            }
            return .success(QuotaHTTPResponse(statusCode: httpResponse.statusCode, data: data))
        } catch let error as URLError {
            switch error.code {
            case .timedOut:
                return .failure(.timeout)
            case .cancelled:
                return .failure(.cancelled)
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
                .dnsLookupFailed:
                return .failure(.unreachable)
            default:
                return .failure(.transportFailure)
            }
        } catch {
            return .failure(.transportFailure)
        }
    }
}
