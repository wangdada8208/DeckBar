import Foundation

private struct ClaudeLocalCredentials: Sendable {
    let accessToken: String
    let expiresAt: Date?
    let secrets: [String]

    func isExpired(now: Date) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= now
    }
}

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
        if fileSystem.directoryExists(atPath: claudeDirectoryPath) { return true }
        return credentialCandidatePaths.contains { fileSystem.fileExists(atPath: $0) }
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
            method: .get,
            headers: [
                "Authorization": "Bearer \(credentials.accessToken)",
                "Accept": "application/json",
                "anthropic-beta": "oauth-2025-04-20",
                "User-Agent": "claude-code/2.0"
            ],
            timeout: 8
        )

        switch await httpClient.send(request) {
        case let .success(response):
            return snapshot(for: response, secrets: credentials.secrets, updatedAt: now())
        case let .failure(error):
            return snapshot(status: .unavailable, summary: failureSummary(error), updatedAt: now())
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

        var windows: [AgentQuotaWindow] = []
        for spec in bucketSpecs {
            guard let bucket = QuotaJSON.dictionary(root[spec.key]) else { continue }
            let usedPercent = QuotaJSON.firstNumber(in: bucket, keys: ["utilization", "used_percent", "usedPercent"])
            let directRemaining = QuotaJSON.firstNumber(in: bucket, keys: ["remaining_percent", "remainingPercent"])

            let remainingPercent: Double?
            if let usedPercent {
                remainingPercent = 100 - clampPercent(usedPercent)
            } else if let directRemaining {
                remainingPercent = clampPercent(directRemaining)
            } else {
                remainingPercent = nil
            }

            guard let remainingPercent else { continue }
            let resetsAt = QuotaDateParser.parse(bucket["resets_at"] ?? bucket["reset_at"] ?? bucket["resetsAt"] ?? bucket["resetAt"])
            let window = AgentQuotaWindow(label: spec.label, remainingPercent: remainingPercent, resetsAt: resetsAt)
            if !windows.contains(where: { $0.id == window.id }) {
                windows.append(window)
            }
        }
        return windows
    }

    private func snapshot(for response: QuotaHTTPResponse, secrets: [String], updatedAt: Date) -> AgentQuotaSnapshot {
        if response.statusCode == 401 {
            return snapshot(status: .signedOut, summary: "Claude Code 登录状态已过期，请重新登录", updatedAt: updatedAt)
        }
        if response.statusCode == 403 {
            return snapshot(status: .unavailable, summary: "当前 Claude Code 账号无权访问用量接口", updatedAt: updatedAt)
        }
        if response.statusCode == 429 {
            return snapshot(status: .unavailable, summary: "Claude Code 用量接口暂时限流，请稍后刷新", updatedAt: updatedAt)
        }
        guard (200..<300).contains(response.statusCode) else {
            return snapshot(status: .unavailable, summary: "Claude Code 用量接口暂时不可用（HTTP \(response.statusCode)）", updatedAt: updatedAt)
        }

        let windows = Self.parseUsageWindows(from: response.data)
        guard let window = AgentQuotaWindow.mostConstrained(windows) else {
            return snapshot(status: .unavailable, summary: "Claude Code 用量接口返回格式无法识别", updatedAt: updatedAt)
        }

        let status = QuotaStatusPolicy.status(forRemainingPercent: window.remainingPercent)
        let rawSummary = QuotaFormatting.summary(for: window, now: updatedAt)
        return snapshot(
            status: status,
            remainingPercent: window.remainingPercent,
            summary: QuotaSecretRedactor.redact(rawSummary, secrets: secrets),
            resetsAt: window.resetsAt,
            updatedAt: updatedAt,
            windows: AgentQuotaWindow.redacting(windows, secrets: secrets)
        )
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

    private func loadCredentials() -> ClaudeLocalCredentials? {
        for path in credentialCandidatePaths {
            guard let text = fileSystem.readText(atPath: path, maxBytes: 128 * 1024),
                  let root = QuotaJSON.object(from: text) else {
                continue
            }

            let oauth = QuotaJSON.dictionary(root["claudeAiOauth"])
                ?? QuotaJSON.dictionary(root["claude_ai_oauth"])
                ?? QuotaJSON.dictionary(root["oauth"])
                ?? root
            guard let accessToken = QuotaJSON.firstString(in: oauth, keys: ["accessToken", "access_token"]) else {
                continue
            }

            let expiresAt = QuotaDateParser.parse(
                oauth["expiresAt"] ?? oauth["expires_at"] ?? oauth["expiry"] ?? oauth["expires"]
            )
            var secrets = [accessToken]
            if let refreshToken = QuotaJSON.firstString(in: oauth, keys: ["refreshToken", "refresh_token"]) {
                secrets.append(refreshToken)
            }
            return ClaudeLocalCredentials(accessToken: accessToken, expiresAt: expiresAt, secrets: secrets)
        }
        return nil
    }

    private func failureSummary(_ error: QuotaHTTPFailure) -> String {
        switch error {
        case .timeout:
            return "Claude Code 用量查询超时，请稍后刷新"
        case .unreachable:
            return "网络不可达，暂时无法查询 Claude Code 额度"
        case .cancelled:
            return "Claude Code 用量查询已取消"
        case .invalidURL, .invalidResponse, .transportFailure:
            return "Claude Code 用量接口暂时不可用"
        }
    }

    private func snapshot(
        status: QuotaStatus,
        remainingPercent: Double? = nil,
        summary: String,
        resetsAt: Date? = nil,
        updatedAt: Date,
        windows: [AgentQuotaWindow] = []
    ) -> AgentQuotaSnapshot {
        AgentQuotaSnapshot(
            id: providerID,
            displayName: displayName,
            status: status,
            remainingPercent: remainingPercent,
            usageSummary: summary,
            resetsAt: resetsAt,
            updatedAt: updatedAt,
            windows: windows
        )
    }
}
