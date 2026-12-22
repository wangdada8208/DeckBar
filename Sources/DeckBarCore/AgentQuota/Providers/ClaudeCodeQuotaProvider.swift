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
        guard isInstalledLocally() else { return QuotaProviderSupport.unavailableSnapshot(for: self, now: currentTime) }
        let loaded = loadCredentials()
        if let blocked = QuotaProviderSupport.guardSnapshot(for: self, credentials: loaded, now: currentTime) {
            return blocked
        }
        let credentials = loaded!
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

        return QuotaProviderSupport.onlineSnapshot(
            for: self,
            result: await httpClient.send(request),
            now: now(),
            secrets: credentials.secrets,
            rateLimitedSummary: "Claude Code 用量接口暂时限流，请稍后刷新",
            parseWindows: Self.parseUsageWindows
        )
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
        return QuotaProviderSupport.deduplicated(
            bucketSpecs.compactMap { spec in
                guard let bucket = QuotaJSON.dictionary(root[spec.key]) else { return nil }
                return QuotaProviderSupport.percentageWindow(
                    from: bucket,
                    fallbackLabel: spec.label,
                    directKeys: ["remaining_percent", "remainingPercent"],
                    fractionKeys: [],
                    usedPercentKeys: ["utilization", "used_percent", "usedPercent"],
                    labelKeys: [],
                    usedFirst: true
                )
            })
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
        QuotaProviderSupport.credential(
            fileSystem: fileSystem,
            paths: credentialCandidatePaths,
            containerKeys: ["claudeAiOauth", "claude_ai_oauth", "oauth"],
            accessTokenKeys: ["accessToken", "access_token"],
            refreshTokenKeys: ["refreshToken", "refresh_token"],
            expiryKeys: ["expiresAt", "expires_at", "expiry", "expires"]
        )
    }
}
