import Foundation

private struct CodexLocalRateSnapshot: Sendable {
    let windows: [AgentQuotaWindow]
    let observedAt: Date
}

public struct CodexQuotaProvider: AgentQuotaProvider {
    public let providerID = "codex"
    public let displayName = "Codex"

    private let fileSystem: any QuotaFileSystem
    private let httpClient: (any QuotaHTTPClient)?
    private let usageEndpoint: URL
    private let rootDirectoryPath: String?
    private let sessionDirectoryPath: String?
    private let now: @Sendable () -> Date

    public init(
        fileSystem: any QuotaFileSystem,
        httpClient: (any QuotaHTTPClient)? = nil,
        usageEndpoint: URL = URL(string: "https://chatgpt.com/backend-api/wham/usage")!,
        rootDirectoryPath: String? = nil,
        sessionDirectoryPath: String? = nil,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.fileSystem = fileSystem
        self.httpClient = httpClient
        self.usageEndpoint = usageEndpoint
        self.rootDirectoryPath = rootDirectoryPath
        self.sessionDirectoryPath = sessionDirectoryPath
        self.now = now
    }

    public func isInstalledLocally() -> Bool {
        fileSystem.directoryExists(atPath: codexDirectoryPath)
            || fileSystem.fileExists(atPath: authFilePath)
            || fileSystem.directoryExists(atPath: codexSessionDirectoryPath)
    }

    public func fetchQuota() async -> AgentQuotaSnapshot {
        let currentTime = now()
        guard isInstalledLocally() else {
            return snapshot(status: .unavailable, summary: "未检测到 Codex 本地安装", updatedAt: currentTime)
        }
        guard let credentials = loadCredentials() else {
            return snapshot(status: .signedOut, summary: "未找到 Codex 登录凭证，请先登录", updatedAt: currentTime)
        }
        guard !credentials.isExpired(now: currentTime) else {
            return snapshot(status: .signedOut, summary: "Codex 登录凭证已过期，请重新登录", updatedAt: currentTime)
        }

        var onlineProblem: String?
        if let httpClient {
            var headers = ["Authorization": "Bearer \(credentials.accessToken)", "Accept": "application/json"]
            if let accountID = credentials.accountID { headers["ChatGPT-Account-Id"] = accountID }
            let request = QuotaHTTPRequest(url: usageEndpoint, headers: headers)
            switch await httpClient.send(request) {
            case let .success(response):
                if response.statusCode == 401 {
                    return snapshot(status: .signedOut, summary: "Codex 登录状态已过期，请重新登录", updatedAt: now())
                }
                if (200..<300).contains(response.statusCode) {
                    let windows = Self.parseUsageWindows(from: response.data, now: now())
                    if let live = QuotaProviderSupport.snapshot(for: self, windows: windows, now: now(), secrets: credentials.secrets, updatedAt: now()) {
                        return live
                    }
                    onlineProblem = "Codex 用量接口返回格式无法识别"
                } else if response.statusCode == 403 {
                    onlineProblem = "当前 Codex 账号无权访问用量接口"
                } else if response.statusCode == 429 {
                    onlineProblem = "Codex 用量接口暂时限流"
                } else {
                    onlineProblem = "Codex 用量接口暂时不可用（HTTP \(response.statusCode)）"
                }
            case let .failure(error):
                onlineProblem = QuotaProviderSupport.failureSummary(error, providerName: displayName, timeoutSuffix: "")
            }
        } else {
            onlineProblem = "当前未配置只读网络查询"
        }

        if let localSnapshot = loadLatestLocalRateSnapshot(),
           let cached = QuotaProviderSupport.snapshot(
               for: self,
               windows: localSnapshot.windows,
               now: now(),
               prefix: "本地最近会话快照",
               secrets: credentials.secrets,
               updatedAt: localSnapshot.observedAt
           ) {
            return cached
        }

        let summary = (onlineProblem ?? "Codex 暂时无法查询额度") + "，且本地没有可用额度快照"
        return snapshot(status: .unavailable, summary: summary, updatedAt: now())
    }

    static func parseUsageWindows(from data: Data, now: Date) -> [AgentQuotaWindow] {
        guard let root = QuotaJSON.object(from: data) else { return [] }
        var windows: [AgentQuotaWindow] = []
        let rateLimit = QuotaJSON.dictionary(root["rate_limit"] ?? root["rateLimit"] ?? root["rate_limits"]) ?? root
        appendWindows(from: rateLimit, now: now, into: &windows)
        if windows.isEmpty, QuotaJSON.bool(rateLimit["limit_reached"] ?? rateLimit["limitReached"]) == true {
            windows.append(AgentQuotaWindow(label: "当前窗口", remainingPercent: 0, resetsAt: nil))
        }
        for item in QuotaJSON.array(root["additional_rate_limits"] ?? root["additionalRateLimits"]) ?? [] {
            guard let limit = QuotaJSON.dictionary(item) else { continue }
            let title = QuotaJSON.firstString(in: limit, keys: ["title", "limit_name", "limitName", "id"]) ?? "附加模型"
            let nested = QuotaJSON.dictionary(limit["rate_limit"] ?? limit["rateLimit"]) ?? limit
            appendWindows(from: nested, prefix: title, now: now, into: &windows)
        }
        return QuotaProviderSupport.deduplicated(windows)
    }

    static func parseSessionEvent(_ line: String, now: Date) -> (windows: [AgentQuotaWindow], observedAt: Date?)? {
        guard let root = QuotaJSON.object(from: line),
              let payload = QuotaJSON.dictionary(root["payload"]),
              let rateLimits = QuotaJSON.dictionary(payload["rate_limits"] ?? payload["rateLimits"])
                  ?? QuotaJSON.dictionary(QuotaJSON.value(atPath: ["payload", "info", "rate_limits"], in: root))
                  ?? QuotaJSON.dictionary(QuotaJSON.value(atPath: ["payload", "info", "rateLimits"], in: root)) else {
            return nil
        }
        let observedAt = QuotaDateParser.parse(root["timestamp"])
        var windows: [AgentQuotaWindow] = []
        appendWindows(from: rateLimits, now: observedAt ?? now, into: &windows)
        return windows.isEmpty ? nil : (QuotaProviderSupport.deduplicated(windows), observedAt)
    }

    private static func appendWindows(
        from limits: [String: Any], prefix: String? = nil, now: Date, into windows: inout [AgentQuotaWindow]
    ) {
        let specs: [(fallback: String, aliases: [String])] = [
            ("5 小时额度", ["primary_window", "primaryWindow", "primary", "five_hour", "fiveHour"]),
            ("周额度", ["secondary_window", "secondaryWindow", "secondary", "seven_day", "sevenDay"])
        ]
        let group = specs.compactMap { spec -> AgentQuotaWindow? in
            let object = spec.aliases.lazy.compactMap { QuotaJSON.dictionary(limits[$0]) }.first
            return window(from: object, fallbackLabel: spec.fallback, now: now)
        }
        for label in ["5 小时额度", "周额度"] {
            for window in group where window.label == label {
                let qualified = prefix.map { "\($0) \(label)" } ?? label
                windows.append(AgentQuotaWindow(label: qualified, remainingPercent: window.remainingPercent, resetsAt: window.resetsAt))
            }
        }
    }

    private static func window(from object: [String: Any]?, fallbackLabel: String, now: Date) -> AgentQuotaWindow? {
        guard let object else { return nil }
        let remainingPercent: Double?
        if let usedPercent = QuotaJSON.firstNumber(in: object, keys: ["used_percent", "usedPercent", "utilization"]) {
            remainingPercent = 100 - clampPercent(usedPercent)
        } else if let directRemaining = QuotaJSON.firstNumber(in: object, keys: ["remaining_percent", "remainingPercent"]) {
            remainingPercent = clampPercent(directRemaining)
        } else {
            remainingPercent = nil
        }
        guard let remainingPercent else { return nil }

        var resetsAt = QuotaDateParser.parse(object["resets_at"] ?? object["reset_at"] ?? object["resetsAt"] ?? object["resetAt"])
        if resetsAt == nil, let resetAfterSeconds = QuotaJSON.firstNumber(in: object, keys: ["reset_after_seconds", "resetAfterSeconds"]) {
            resetsAt = now.addingTimeInterval(resetAfterSeconds)
        }
        return AgentQuotaWindow(label: label(for: object, fallback: fallbackLabel), remainingPercent: remainingPercent, resetsAt: resetsAt)
    }

    private static func label(for object: [String: Any], fallback: String) -> String {
        let seconds = QuotaJSON.firstNumber(in: object, keys: ["limit_window_seconds", "limitWindowSeconds"])
        let minutes = QuotaJSON.firstNumber(in: object, keys: ["window_minutes", "windowMinutes"]) ?? seconds.map { $0 / 60 }
        if minutes == 300 { return "5 小时额度" }
        if minutes == 10080 { return "周额度" }
        return fallback
    }

    private var codexDirectoryPath: String {
        rootDirectoryPath ?? joinPath(fileSystem.homeDirectoryPath, ".codex")
    }

    private var codexSessionDirectoryPath: String {
        sessionDirectoryPath ?? joinPath(codexDirectoryPath, "sessions")
    }

    private var authFilePath: String {
        joinPath(codexDirectoryPath, "auth.json")
    }

    private func loadCredentials() -> QuotaCredentials? {
        guard let text = fileSystem.readText(atPath: authFilePath, maxBytes: 128 * 1024),
              let root = QuotaJSON.object(from: text) else {
            return nil
        }
        let tokens = QuotaJSON.dictionary(root["tokens"]) ?? root
        guard let accessToken = QuotaJSON.firstString(in: tokens, keys: ["access_token", "accessToken"]) else {
            return nil
        }

        var accountID = QuotaJSON.firstString(in: tokens, keys: ["account_id", "accountId"])
        var secrets = [accessToken]
        if let refreshToken = QuotaJSON.firstString(in: tokens, keys: ["refresh_token", "refreshToken"]) {
            secrets.append(refreshToken)
        }
        if let idToken = QuotaJSON.firstString(in: tokens, keys: ["id_token", "idToken"]) {
            secrets.append(idToken)
            if accountID == nil,
               let payload = QuotaJWTParser.payload(for: idToken),
               let authClaims = QuotaJSON.dictionary(payload["https://api.openai.com/auth"]) {
                accountID = QuotaJSON.firstString(in: authClaims, keys: ["account_id", "accountId"])
            }
        }
        let expiresAt = QuotaDateParser.parse(
            tokens["expires_at"] ?? tokens["expiresAt"] ?? tokens["expiry"] ?? root["expires_at"] ?? root["expiresAt"]
        ) ?? QuotaJWTParser.expirationDate(for: accessToken)
        return QuotaCredentials(accessToken: accessToken, expiresAt: expiresAt, secrets: secrets, accountID: accountID)
    }

    private func loadLatestLocalRateSnapshot() -> CodexLocalRateSnapshot? {
        let files = fileSystem.filesRecursively(inDirectoryAtPath: codexSessionDirectoryPath, withExtension: "jsonl")
            .sorted { lhs, rhs in
                let leftDate = fileSystem.modificationDate(atPath: lhs) ?? .distantPast
                let rightDate = fileSystem.modificationDate(atPath: rhs) ?? .distantPast
                return leftDate != rightDate ? leftDate > rightDate : lhs > rhs
            }

        for path in files.prefix(6) {
            guard let data = fileSystem.readTail(atPath: path, maxBytes: 256 * 1024),
                  let text = String(data: data, encoding: .utf8) else { continue }
            for line in text.split(whereSeparator: \.isNewline).map(String.init).reversed() {
                if let parsed = Self.parseSessionEvent(line, now: now()) {
                    let observedAt = parsed.observedAt ?? fileSystem.modificationDate(atPath: path) ?? now()
                    return CodexLocalRateSnapshot(windows: parsed.windows, observedAt: observedAt)
                }
            }
        }
        return nil
    }
}
