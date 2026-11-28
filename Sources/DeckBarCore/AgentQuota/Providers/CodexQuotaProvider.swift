import Foundation

private struct CodexCredentials: Sendable {
    let accessToken: String
    let accountID: String?
    let expiresAt: Date?
    let secrets: [String]

    func isExpired(now: Date) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= now
    }
}

private struct CodexLocalRateSnapshot: Sendable {
    let windows: [QuotaWindow]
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
            var headers = [
                "Authorization": "Bearer \(credentials.accessToken)",
                "Accept": "application/json"
            ]
            if let accountID = credentials.accountID {
                headers["ChatGPT-Account-Id"] = accountID
            }

            let request = QuotaHTTPRequest(url: usageEndpoint, method: .get, headers: headers, timeout: 8)
            switch await httpClient.send(request) {
            case let .success(response):
                if response.statusCode == 401 {
                    return snapshot(status: .signedOut, summary: "Codex 登录状态已过期，请重新登录", updatedAt: now())
                }
                if response.statusCode == 403 {
                    onlineProblem = "当前 Codex 账号无权访问用量接口"
                } else if (200..<300).contains(response.statusCode) {
                    let windows = Self.parseUsageWindows(from: response.data, now: now())
                    if let window = QuotaWindow.mostConstrained(windows) {
                        let status = QuotaStatusPolicy.status(forRemainingPercent: window.remainingPercent)
                        let summary = QuotaSecretRedactor.redact(
                            QuotaFormatting.summary(for: window, now: now()),
                            secrets: credentials.secrets
                        )
                        return snapshot(
                            status: status,
                            remainingPercent: window.remainingPercent,
                            summary: summary,
                            resetsAt: window.resetsAt,
                            updatedAt: now()
                        )
                    }
                    onlineProblem = "Codex 用量接口返回格式无法识别"
                } else if response.statusCode == 429 {
                    onlineProblem = "Codex 用量接口暂时限流"
                } else {
                    onlineProblem = "Codex 用量接口暂时不可用（HTTP \(response.statusCode)）"
                }
            case let .failure(error):
                onlineProblem = failureSummary(error)
            }
        } else {
            onlineProblem = "当前未配置只读网络查询"
        }

        if let localSnapshot = loadLatestLocalRateSnapshot(),
           let window = QuotaWindow.mostConstrained(localSnapshot.windows) {
            let status = QuotaStatusPolicy.status(forRemainingPercent: window.remainingPercent)
            let summary = QuotaSecretRedactor.redact(
                QuotaFormatting.summary(for: window, now: now(), prefix: "本地最近会话快照"),
                secrets: credentials.secrets
            )
            return snapshot(
                status: status,
                remainingPercent: window.remainingPercent,
                summary: summary,
                resetsAt: window.resetsAt,
                updatedAt: localSnapshot.observedAt
            )
        }

        let summary = (onlineProblem ?? "Codex 暂时无法查询额度") + "，且本地没有可用额度快照"
        return snapshot(status: .unavailable, summary: summary, updatedAt: now())
    }

    static func parseUsageWindows(from data: Data, now: Date) -> [QuotaWindow] {
        guard let root = QuotaJSON.object(from: data) else { return [] }
        var windows: [QuotaWindow] = []

        if let rateLimit = QuotaJSON.dictionary(root["rate_limit"] ?? root["rateLimit"]) {
            appendWindow(
                from: QuotaJSON.dictionary(rateLimit["primary_window"] ?? rateLimit["primaryWindow"]),
                fallbackLabel: "主窗口",
                now: now,
                into: &windows
            )
            appendWindow(
                from: QuotaJSON.dictionary(rateLimit["secondary_window"] ?? rateLimit["secondaryWindow"]),
                fallbackLabel: "周窗口",
                now: now,
                into: &windows
            )

            if windows.isEmpty, QuotaJSON.bool(rateLimit["limit_reached"] ?? rateLimit["limitReached"]) == true {
                windows.append(QuotaWindow(label: "当前窗口", remainingPercent: 0, resetsAt: nil))
            }
        }

        if let additionalLimits = QuotaJSON.array(root["additional_rate_limits"] ?? root["additionalRateLimits"]) {
            for item in additionalLimits {
                guard let limitObject = QuotaJSON.dictionary(item) else { continue }
                let title = QuotaJSON.firstString(in: limitObject, keys: ["title", "limit_name", "limitName", "id"]) ?? "附加模型窗口"
                let nested = QuotaJSON.dictionary(limitObject["rate_limit"] ?? limitObject["rateLimit"]) ?? limitObject
                appendWindow(
                    from: QuotaJSON.dictionary(nested["primary_window"] ?? nested["primaryWindow"]),
                    fallbackLabel: "\(title) 主窗口",
                    now: now,
                    into: &windows
                )
                appendWindow(
                    from: QuotaJSON.dictionary(nested["secondary_window"] ?? nested["secondaryWindow"]),
                    fallbackLabel: "\(title) 周窗口",
                    now: now,
                    into: &windows
                )
            }
        }

        return deduplicated(windows)
    }

    static func parseSessionEvent(_ line: String, now: Date) -> (windows: [QuotaWindow], observedAt: Date?)? {
        guard let root = QuotaJSON.object(from: line) else { return nil }
        guard let payload = QuotaJSON.dictionary(root["payload"]) else { return nil }
        guard let rateLimits = QuotaJSON.dictionary(payload["rate_limits"] ?? payload["rateLimits"])
            ?? QuotaJSON.dictionary(QuotaJSON.value(atPath: ["payload", "info", "rate_limits"], in: root))
            ?? QuotaJSON.dictionary(QuotaJSON.value(atPath: ["payload", "info", "rateLimits"], in: root)) else {
            return nil
        }

        var windows: [QuotaWindow] = []
        appendWindow(
            from: QuotaJSON.dictionary(rateLimits["primary"] ?? rateLimits["primary_window"]),
            fallbackLabel: "5 小时窗口",
            now: now,
            into: &windows
        )
        appendWindow(
            from: QuotaJSON.dictionary(rateLimits["secondary"] ?? rateLimits["secondary_window"]),
            fallbackLabel: "周窗口",
            now: now,
            into: &windows
        )
        guard !windows.isEmpty else { return nil }
        return (deduplicated(windows), QuotaDateParser.parse(root["timestamp"]))
    }

    private static func appendWindow(
        from object: [String: Any]?,
        fallbackLabel: String,
        now: Date,
        into windows: inout [QuotaWindow]
    ) {
        guard let object else { return }
        let usedPercent = QuotaJSON.firstNumber(in: object, keys: ["used_percent", "usedPercent", "utilization"])
        let directRemaining = QuotaJSON.firstNumber(in: object, keys: ["remaining_percent", "remainingPercent"])

        let remainingPercent: Double?
        if let usedPercent {
            remainingPercent = 100 - clampPercent(usedPercent)
        } else if let directRemaining {
            remainingPercent = clampPercent(directRemaining)
        } else {
            remainingPercent = nil
        }
        guard let remainingPercent else { return }

        var resetsAt = QuotaDateParser.parse(
            object["resets_at"] ?? object["reset_at"] ?? object["resetsAt"] ?? object["resetAt"]
        )
        if resetsAt == nil, let resetAfterSeconds = QuotaJSON.firstNumber(in: object, keys: ["reset_after_seconds", "resetAfterSeconds"]) {
            resetsAt = now.addingTimeInterval(resetAfterSeconds)
        }

        windows.append(QuotaWindow(label: label(for: object, fallback: fallbackLabel), remainingPercent: remainingPercent, resetsAt: resetsAt))
    }

    private static func label(for object: [String: Any], fallback: String) -> String {
        if let explicit = QuotaJSON.firstString(in: object, keys: ["label", "title", "name"]) {
            return explicit
        }
        if fallback != "主窗口" && fallback != "周窗口" {
            return fallback
        }
        if let seconds = QuotaJSON.firstNumber(in: object, keys: ["limit_window_seconds", "limitWindowSeconds"]) {
            if seconds >= 7 * 24 * 60 * 60 - 60 { return "周窗口" }
            if seconds >= 5 * 60 * 60 - 60 { return "5 小时窗口" }
        }
        if let minutes = QuotaJSON.firstNumber(in: object, keys: ["window_minutes", "windowMinutes"]) {
            if minutes >= 7 * 24 * 60 - 1 { return "周窗口" }
            if minutes >= 5 * 60 - 1 { return "5 小时窗口" }
        }
        return fallback
    }

    private static func deduplicated(_ windows: [QuotaWindow]) -> [QuotaWindow] {
        var result: [QuotaWindow] = []
        for window in windows where !result.contains(window) {
            result.append(window)
        }
        return result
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

    private func loadCredentials() -> CodexCredentials? {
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

        return CodexCredentials(accessToken: accessToken, accountID: accountID, expiresAt: expiresAt, secrets: secrets)
    }

    private func loadLatestLocalRateSnapshot() -> CodexLocalRateSnapshot? {
        let files = fileSystem.filesRecursively(inDirectoryAtPath: codexSessionDirectoryPath, withExtension: "jsonl")
            .sorted { lhs, rhs in
                let leftDate = fileSystem.modificationDate(atPath: lhs) ?? .distantPast
                let rightDate = fileSystem.modificationDate(atPath: rhs) ?? .distantPast
                if leftDate != rightDate { return leftDate > rightDate }
                return lhs > rhs
            }

        for path in files.prefix(6) {
            guard let data = fileSystem.readTail(atPath: path, maxBytes: 256 * 1024),
                  let text = String(data: data, encoding: .utf8) else {
                continue
            }
            let lines = text.split(whereSeparator: \.isNewline).map(String.init)
            for line in lines.reversed() {
                if let parsed = Self.parseSessionEvent(line, now: now()) {
                    let observedAt = parsed.observedAt
                        ?? fileSystem.modificationDate(atPath: path)
                        ?? now()
                    return CodexLocalRateSnapshot(windows: parsed.windows, observedAt: observedAt)
                }
            }
        }
        return nil
    }

    private func failureSummary(_ error: QuotaHTTPFailure) -> String {
        switch error {
        case .timeout:
            return "Codex 用量查询超时"
        case .unreachable:
            return "网络不可达，暂时无法查询 Codex 额度"
        case .cancelled:
            return "Codex 用量查询已取消"
        case .invalidURL, .invalidResponse, .transportFailure:
            return "Codex 用量接口暂时不可用"
        }
    }

    private func snapshot(
        status: QuotaStatus,
        remainingPercent: Double? = nil,
        summary: String,
        resetsAt: Date? = nil,
        updatedAt: Date
    ) -> AgentQuotaSnapshot {
        AgentQuotaSnapshot(
            id: providerID,
            displayName: displayName,
            status: status,
            remainingPercent: remainingPercent,
            usageSummary: summary,
            resetsAt: resetsAt,
            updatedAt: updatedAt
        )
    }
}
