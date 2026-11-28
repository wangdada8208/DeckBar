import Foundation

public protocol QuotaFileSystem: Sendable {
    var homeDirectoryPath: String { get }

    func fileExists(atPath path: String) -> Bool
    func directoryExists(atPath path: String) -> Bool
    func readFile(atPath path: String, maxBytes: Int) -> Data?
    func readTail(atPath path: String, maxBytes: Int) -> Data?
    func modificationDate(atPath path: String) -> Date?
    func filesRecursively(inDirectoryAtPath path: String, withExtension pathExtension: String?) -> [String]
}

public extension QuotaFileSystem {
    func pathExists(atPath path: String) -> Bool {
        fileExists(atPath: path) || directoryExists(atPath: path)
    }

    func readText(atPath path: String, maxBytes: Int = 256 * 1024) -> String? {
        guard let data = readFile(atPath: path, maxBytes: maxBytes) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func readTail(atPath path: String, maxBytes: Int) -> Data? {
        guard let data = readFile(atPath: path, maxBytes: maxBytes) else { return nil }
        return data.count > maxBytes ? data.suffix(maxBytes) : data
    }

    func modificationDate(atPath path: String) -> Date? {
        nil
    }

    func filesRecursively(inDirectoryAtPath path: String, withExtension pathExtension: String?) -> [String] {
        []
    }
}

public enum QuotaHTTPMethod: String, Equatable, Sendable, Codable {
    case get = "GET"
    case post = "POST"
}

public struct QuotaHTTPRequest: Equatable, Sendable {
    public let url: URL
    public let method: QuotaHTTPMethod
    public let headers: [String: String]
    public let body: Data?
    public let timeout: TimeInterval

    public init(
        url: URL,
        method: QuotaHTTPMethod = .get,
        headers: [String: String] = [:],
        body: Data? = nil,
        timeout: TimeInterval = 8
    ) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
        self.timeout = timeout
    }
}

public struct QuotaHTTPResponse: Equatable, Sendable {
    public let statusCode: Int
    public let data: Data

    public init(statusCode: Int, data: Data) {
        self.statusCode = statusCode
        self.data = data
    }
}

public enum QuotaHTTPFailure: Error, Equatable, Sendable {
    case invalidURL
    case invalidResponse
    case timeout
    case unreachable
    case cancelled
    case transportFailure
}

public protocol QuotaHTTPClient: Sendable {
    func send(_ request: QuotaHTTPRequest) async -> Result<QuotaHTTPResponse, QuotaHTTPFailure>
}
