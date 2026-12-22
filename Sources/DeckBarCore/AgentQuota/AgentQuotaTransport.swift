import Foundation

public struct QuotaFileEntry: Equatable, Sendable {
    public let path: String
    public let modificationDate: Date?

    public init(path: String, modificationDate: Date?) {
        self.path = path
        self.modificationDate = modificationDate
    }
}

public protocol QuotaFileSystem: Sendable {
    var homeDirectoryPath: String { get }

    func fileExists(atPath path: String) -> Bool
    func directoryExists(atPath path: String) -> Bool
    func readFile(atPath path: String, maxBytes: Int) -> Data?
    func readTail(atPath path: String, maxBytes: Int) -> Data?
    func modificationDate(atPath path: String) -> Date?
    func filesRecursively(inDirectoryAtPath path: String, withExtension pathExtension: String?) -> [String]
    func recentFilesRecursively(
        inDirectoryAtPath path: String,
        withExtension pathExtension: String?,
        limit: Int
    ) -> [QuotaFileEntry]
}

public extension QuotaFileSystem {
    func readText(atPath path: String, maxBytes: Int = 256 * 1024) -> String? {
        guard let data = readFile(atPath: path, maxBytes: maxBytes) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func readTail(atPath path: String, maxBytes: Int) -> Data? {
        readFile(atPath: path, maxBytes: maxBytes).map { $0.count > maxBytes ? $0.suffix(maxBytes) : $0 }
    }

    func modificationDate(atPath path: String) -> Date? {
        nil
    }

    func filesRecursively(inDirectoryAtPath path: String, withExtension pathExtension: String?) -> [String] {
        []
    }

    func recentFilesRecursively(
        inDirectoryAtPath path: String,
        withExtension pathExtension: String?,
        limit: Int
    ) -> [QuotaFileEntry] {
        guard limit > 0 else { return [] }
        let paths = filesRecursively(inDirectoryAtPath: path, withExtension: pathExtension)
        var top: [QuotaFileEntry] = []
        top.reserveCapacity(min(limit, paths.count))

        for filePath in paths {
            let entry = QuotaFileEntry(path: filePath, modificationDate: modificationDate(atPath: filePath))
            if top.count == limit, !QuotaFileEntry.isOrderedBefore(entry, top[limit - 1]) {
                continue
            }
            var insertIndex = top.count
            while insertIndex > 0, QuotaFileEntry.isOrderedBefore(entry, top[insertIndex - 1]) {
                insertIndex -= 1
            }
            top.insert(entry, at: insertIndex)
            if top.count > limit {
                top.removeLast()
            }
        }
        return top
    }
}

private extension QuotaFileEntry {
    static func isOrderedBefore(_ lhs: QuotaFileEntry, _ rhs: QuotaFileEntry) -> Bool {
        let leftDate = lhs.modificationDate ?? .distantPast
        let rightDate = rhs.modificationDate ?? .distantPast
        return leftDate != rightDate ? leftDate > rightDate : lhs.path > rhs.path
    }
}

public enum QuotaHTTPMethod: String, Equatable, Sendable, Codable {
    case get = "GET"
    case post = "POST"
}

public enum QuotaHTTPTimeout {
    public static let request: TimeInterval = 6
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
        timeout: TimeInterval = QuotaHTTPTimeout.request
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
