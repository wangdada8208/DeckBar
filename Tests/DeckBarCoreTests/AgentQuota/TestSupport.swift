import Foundation

@testable import DeckBarCore

enum TestClock {
    static let now = Date(timeIntervalSince1970: 1_795_000_000)

    static func date(secondsFromNow seconds: TimeInterval) -> Date {
        now.addingTimeInterval(seconds)
    }
}

func iso8601String(_ date: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: date)
}

func jsonData(_ object: [String: Any]) -> Data {
    do {
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    } catch {
        fatalError("Invalid test JSON object: \(error)")
    }
}

func jsonData(_ array: [[String: Any]]) -> Data {
    do {
        return try JSONSerialization.data(withJSONObject: array, options: [.sortedKeys])
    } catch {
        fatalError("Invalid test JSON object: \(error)")
    }
}

struct FakeQuotaFileSystem: QuotaFileSystem {
    let homeDirectoryPath: String
    private let fileContents: [String: Data]
    private let explicitDirectories: Set<String>
    private let dates: [String: Date]

    init(
        homeDirectoryPath: String = "/home/tester",
        files: [String: String] = [:],
        binaryFiles: [String: Data] = [:],
        directories: [String] = [],
        modificationDates: [String: Date] = [:]
    ) {
        self.homeDirectoryPath = homeDirectoryPath
        var contents = binaryFiles
        for (path, text) in files {
            contents[Self.normalized(path)] = Data(text.utf8)
        }
        self.fileContents = contents

        var inferred = Set(directories.map(Self.normalized))
        for path in contents.keys {
            var parent = Self.parent(of: path)
            while !parent.isEmpty {
                inferred.insert(parent)
                if parent == "/" { break }
                let next = Self.parent(of: parent)
                if next == parent { break }
                parent = next
            }
        }
        inferred.insert("/")
        inferred.insert(Self.normalized(homeDirectoryPath))
        self.explicitDirectories = inferred
        self.dates = modificationDates.reduce(into: [:]) { result, pair in
            result[Self.normalized(pair.key)] = pair.value
        }
    }

    func fileExists(atPath path: String) -> Bool {
        fileContents[Self.normalized(path)] != nil
    }

    func directoryExists(atPath path: String) -> Bool {
        explicitDirectories.contains(Self.normalized(path))
    }

    func readFile(atPath path: String, maxBytes: Int) -> Data? {
        guard let data = fileContents[Self.normalized(path)] else { return nil }
        return data.prefix(maxBytes)
    }

    func readTail(atPath path: String, maxBytes: Int) -> Data? {
        guard let data = fileContents[Self.normalized(path)] else { return nil }
        return data.count > maxBytes ? data.suffix(maxBytes) : data
    }

    func modificationDate(atPath path: String) -> Date? {
        dates[Self.normalized(path)]
    }

    func filesRecursively(inDirectoryAtPath path: String, withExtension pathExtension: String?) -> [String] {
        let root = Self.normalized(path)
        return fileContents.keys.filter { filePath in
            guard filePath.hasPrefix(root == "/" ? "/" : root + "/") else { return false }
            guard let pathExtension, !pathExtension.isEmpty else { return true }
            return (filePath as NSString).pathExtension == pathExtension
        }.sorted()
    }

    private static func normalized(_ path: String) -> String {
        if path.count > 1, path.hasSuffix("/") {
            return String(path.dropLast())
        }
        return path
    }

    private static func parent(of path: String) -> String {
        let normalizedPath = normalized(path)
        guard normalizedPath != "/" else { return "/" }
        guard let index = normalizedPath.lastIndex(of: "/") else { return "" }
        if index == normalizedPath.startIndex { return "/" }
        return String(normalizedPath[..<index])
    }
}

actor MockQuotaHTTPClient: QuotaHTTPClient {
    private var behavior: @Sendable (QuotaHTTPRequest) -> Result<QuotaHTTPResponse, QuotaHTTPFailure>
    private var recordedRequests: [QuotaHTTPRequest] = []

    init(result: Result<QuotaHTTPResponse, QuotaHTTPFailure>) {
        self.behavior = { _ in result }
    }

    init(behavior: @escaping @Sendable (QuotaHTTPRequest) -> Result<QuotaHTTPResponse, QuotaHTTPFailure>) {
        self.behavior = behavior
    }

    func send(_ request: QuotaHTTPRequest) async -> Result<QuotaHTTPResponse, QuotaHTTPFailure> {
        recordedRequests.append(request)
        return behavior(request)
    }

    func requests() -> [QuotaHTTPRequest] {
        recordedRequests
    }
}

struct StubQuotaProvider: AgentQuotaProvider {
    let providerID: String
    let displayName: String
    let installed: Bool
    let status: QuotaStatus
    let remainingPercent: Double?
    let delay: TimeInterval
    let windows: [AgentQuotaWindow]

    init(
        providerID: String,
        displayName: String? = nil,
        installed: Bool = true,
        status: QuotaStatus = .ok,
        remainingPercent: Double? = 80,
        delay: TimeInterval = 0,
        windows: [AgentQuotaWindow] = []
    ) {
        self.providerID = providerID
        self.displayName = displayName ?? providerID
        self.installed = installed
        self.status = status
        self.remainingPercent = remainingPercent
        self.delay = delay
        self.windows = windows
    }

    func isInstalledLocally() -> Bool {
        installed
    }

    func fetchQuota() async -> AgentQuotaSnapshot {
        if delay > 0 {
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
        return AgentQuotaSnapshot(
            id: providerID,
            displayName: displayName,
            status: status,
            remainingPercent: remainingPercent,
            usageSummary: "测试快照",
            resetsAt: nil,
            updatedAt: TestClock.now,
            windows: windows
        )
    }
}

func makeSnapshot(
    id: String,
    displayName: String? = nil,
    status: QuotaStatus,
    remainingPercent: Double? = nil,
    resetsAt: Date? = nil
) -> AgentQuotaSnapshot {
    AgentQuotaSnapshot(
        id: id,
        displayName: displayName ?? id,
        status: status,
        remainingPercent: remainingPercent,
        usageSummary: "测试",
        resetsAt: resetsAt,
        updatedAt: TestClock.now
    )
}
