import Foundation

public struct ClaudeCodeQuotaProvider: AgentQuotaProvider {
    public let providerID = "claude-code"
    public let displayName = "Claude Code"

    private let fileSystem: any QuotaFileSystem
    private let httpClient: (any QuotaHTTPClient)?
    private let usageEndpoint: URL
    private let rootDirectoryPath: String?
    private let now: @Sendable () -> Date

    public init(
        fileSystem: any QuotaFileSystem,
        httpClient: (any QuotaHTTPClient)? = nil,
        usageEndpoint: URL = URL(string: "https://api.anthropic.com/api/oauth/usage")!,
        rootDirectoryPath: String? = nil,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.fileSystem = fileSystem
        self.httpClient = httpClient
        self.usageEndpoint = usageEndpoint
        self.rootDirectoryPath = rootDirectoryPath
        self.now = now
    }

    public func isInstalledLocally() -> Bool {
        fileSystem.directoryExists(atPath: claudeDirectoryPath)
            || credentialCandidatePaths.contains { fileSystem.fileExists(atPath: $0) }
            || fileSystem.fileExists(atPath: joinPath(claudeDirectoryPath, "settings.json"))
    }

    public func fetchQuota() async -> AgentQuotaSnapshot {
        let currentTime = now()
        guard isInstalledLocally() else {
            return snapshot(status: .unavailable, summary: "未检测到 Claude Code 本地安装", updatedAt: currentTime)
        }
        guard let credentials = loadCredentials() else {
            return snapshot(status: .signedOut, summary: "未找到 Claude Code 登录凭证，请先登录", updatedAt: currentTime)
        }
        guard !credentials.isExpired(now: currentTime) else {
            return snapshot(status: .signedOut, summary: "Claude Code 登录凭证已过期，请重新登录", updatedAt: currentTime)
        }
        guard let httpClient else {
            return snapshot(status: .unavailable, summary: "当前未配置只读网络查询，无法获取 Claude Code 额度", updatedAt: currentTime)
        }

        let request = QuotaHTTPRequest(
            url: usageEndpoint,
            headers: [
                "Authorization": "Bearer \(credentials.accessToken)",
                "Accept": "application/json",
                "anthropic-beta": "oauth-2025-04-20",
                "User-Agent": "claude-code/2.0"
            ]
        )

        switch await httpClient.send(request) {
        case let .success(response):
            return snapshot(for: response, secrets: credentials.secrets, updatedAt: now())
        case let .failure(error):
            let summary = QuotaProviderSupport.failureSummary(error, providerName: displayName)
            return snapshot(status: .unavailable, summary: summary, updatedAt: now())
        }
    }

    static func parseUsageWindows(from data: Data) -> [AgentQuotaWindow] {
        guard let root = QuotaJSON.object(from: data) else { return [] }
        let bucketSpecs: [(key: String, label: String)] = [
            ("five_hour", "5 小时额度"),
            ("fiveHour", "5 小时额度"),
            ("seven_day", "周额度"),
            ("sevenDay", "周额度"),
            ("seven_day_opus", "Opus 周额度"),
            ("seven_day_sonnet", "Sonnet 周额度")
        ]
        return QuotaProviderSupport.deduplicated(bucketSpecs.compactMap { spec in
            guard let bucket = QuotaJSON.dictionary(root[spec.key]) else { return nil }
            let remainingPercent: Double?
            if let usedPercent = QuotaJSON.firstNumber(in: bucket, keys: ["utilization", "used_percent", "usedPercent"]) {
                remainingPercent = 100 - clampPercent(usedPercent)
            } else if let directRemaining = QuotaJSON.firstNumber(in: bucket, keys: ["remaining_percent", "remainingPercent"]) {
                remainingPercent = clampPercent(directRemaining)
            } else {
                remainingPercent = nil
            }
            guard let remainingPercent else { return nil }
            let resetsAt = QuotaDateParser.parse(bucket["resets_at"] ?? bucket["reset_at"] ?? bucket["resetsAt"] ?? bucket["resetAt"])
            return AgentQuotaWindow(label: spec.label, remainingPercent: remainingPercent, resetsAt: resetsAt)
        })
    }

    private func snapshot(for response: QuotaHTTPResponse, secrets: [String], updatedAt: Date) -> AgentQuotaSnapshot {
        if let problem = QuotaProviderSupport.responseProblem(
            statusCode: response.statusCode,
            providerName: displayName,
            rateLimitedSummary: "Claude Code 用量接口暂时限流，请稍后刷新"
        ) {
            return snapshot(status: problem.status, summary: problem.summary, updatedAt: updatedAt)
        }
        let windows = Self.parseUsageWindows(from: response.data)
        if let snapshot = QuotaProviderSupport.snapshot(
            for: self,
            windows: windows,
            now: updatedAt,
            secrets: secrets,
            updatedAt: updatedAt
        ) {
            return snapshot
        }
        return snapshot(status: .unavailable, summary: "Claude Code 用量接口返回格式无法识别", updatedAt: updatedAt)
    }

    private var claudeDirectoryPath: String {
        rootDirectoryPath ?? joinPath(fileSystem.homeDirectoryPath, ".claude")
    }

    private var credentialCandidatePaths: [String] {
        [
            joinPath(claudeDirectoryPath, ".credentials.json"),
            joinPath(claudeDirectoryPath, "credentials.json"),
            joinPath(fileSystem.homeDirectoryPath, ".claude.json")
        ]
    }

    private func loadCredentials() -> QuotaCredentials? {
        for path in credentialCandidatePaths {
            guard let text = fileSystem.readText(atPath: path, maxBytes: 128 * 1024),
                  let root = QuotaJSON.object(from: text) else { continue }
            let oauth = QuotaJSON.dictionary(root["claudeAiOauth"])
                ?? QuotaJSON.dictionary(root["claude_ai_oauth"])
                ?? QuotaJSON.dictionary(root["oauth"])
                ?? root
            guard let accessToken = QuotaJSON.firstString(in: oauth, keys: ["accessToken", "access_token"]) else { continue }
            var secrets = [accessToken]
            if let refreshToken = QuotaJSON.firstString(in: oauth, keys: ["refreshToken", "refresh_token"]) {
                secrets.append(refreshToken)
            }
            let expiresAt = QuotaDateParser.parse(oauth["expiresAt"] ?? oauth["expires_at"] ?? oauth["expiry"] ?? oauth["expires"])
            return QuotaCredentials(accessToken: accessToken, expiresAt: expiresAt, secrets: secrets)
        }
        return nil
    }
}
