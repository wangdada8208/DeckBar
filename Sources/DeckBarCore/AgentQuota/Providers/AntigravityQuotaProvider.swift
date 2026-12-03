import Foundation

private struct AntigravityCredentials: Sendable {
    let accessToken: String
    let refreshTokenPresent: Bool
    let expiresAt: Date?
    let secrets: [String]

    func isExpired(now: Date) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= now
    }
}

public struct AntigravityQuotaProvider: AgentQuotaProvider {
    public let providerID = "antigravity"
    public let displayName = "Antigravity / Gemini"

    private let fileSystem: any QuotaFileSystem
    private let httpClient: (any QuotaHTTPClient)?
    private let usageEndpoint: URL
    private let rootDirectoryPath: String?
    private let quotaCachePath: String?
    private let now: @Sendable () -> Date

    public init(
        fileSystem: any QuotaFileSystem,
        httpClient: (any QuotaHTTPClient)? = nil,
        usageEndpoint: URL = URL(string: "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota")!,
        rootDirectoryPath: String? = nil,
        quotaCachePath: String? = nil,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.fileSystem = fileSystem
        self.httpClient = httpClient
        self.usageEndpoint = usageEndpoint
        self.rootDirectoryPath = rootDirectoryPath
        self.quotaCachePath = quotaCachePath
        self.now = now
    }

    public func isInstalledLocally() -> Bool {
        candidateRootDirectories.contains { fileSystem.directoryExists(atPath: $0) }
            || credentialCandidatePaths.contains { fileSystem.fileExists(atPath: $0) }
            || cacheCandidatePaths.contains { fileSystem.fileExists(atPath: $0) }
    }

    public func fetchQuota() async -> AgentQuotaSnapshot {
        let currentTime = now()
        guard isInstalledLocally() else {
            return snapshot(status: .unavailable, summary: "未检测到 Antigravity / Gemini 本地安装", updatedAt: currentTime)
        }

        var sawUnreadableCache = false
        for path in cacheCandidatePaths where fileSystem.fileExists(atPath: path) {
            guard let data = fileSystem.readFile(atPath: path, maxBytes: 512 * 1024) else {
                sawUnreadableCache = true
                continue
            }
            let windows = Self.parseUsageWindows(from: data)
            if let window = AgentQuotaWindow.mostConstrained(windows) {
                let observedAt = fileSystem.modificationDate(atPath: path) ?? now()
                let status = QuotaStatusPolicy.status(forRemainingPercent: window.remainingPercent)
                let summary = QuotaFormatting.summary(for: window, now: now(), prefix: "本地缓存")
                return snapshot(
                    status: status,
                    remainingPercent: window.remainingPercent,
                    summary: summary,
                    resetsAt: window.resetsAt,
                    updatedAt: observedAt,
                    windows: windows
                )
            }
            sawUnreadableCache = true
        }

        if sawUnreadableCache {
            return snapshot(status: .unavailable, summary: "Antigravity / Gemini 本地额度缓存无法识别", updatedAt: now())
        }

        guard let credentials = loadCredentials() else {
            return snapshot(status: .signedOut, summary: "未找到 Antigravity / Gemini 登录凭证，请先登录", updatedAt: currentTime)
        }
        if credentials.isExpired(now: currentTime) {
            if credentials.refreshTokenPresent {
                return snapshot(status: .unavailable, summary: "Antigravity / Gemini 访问令牌已过期，等待客户端自行刷新", updatedAt: currentTime)
            }
            return snapshot(status: .signedOut, summary: "Antigravity / Gemini 登录凭证已过期，请重新登录", updatedAt: currentTime)
        }
        guard let httpClient else {
            return snapshot(status: .unavailable, summary: "当前未配置只读网络查询，且本地没有可用额度缓存", updatedAt: currentTime)
        }

        let body: Data
        if let projectID = loadProjectID() {
            body = (try? JSONSerialization.data(withJSONObject: ["project": projectID])) ?? Data("{}".utf8)
        } else {
            body = Data("{}".utf8)
        }
        let request = QuotaHTTPRequest(
            url: usageEndpoint,
            method: .post,
            headers: [
                "Authorization": "Bearer \(credentials.accessToken)",
                "Accept": "application/json",
                "Content-Type": "application/json",
                "User-Agent": "GeminiCLI/1.0 (macOS; arm64) google-api-nodejs-client/10.5.0",
                "Client-Metadata": "ideType=IDE_UNSPECIFIED,platform=PLATFORM_UNSPECIFIED,pluginType=GEMINI"
            ],
            body: body,
            timeout: 8
        )

        switch await httpClient.send(request) {
        case let .success(response):
            if response.statusCode == 401 {
                return snapshot(status: .signedOut, summary: "Antigravity / Gemini 登录状态已过期，请重新登录", updatedAt: now())
            }
            if response.statusCode == 403 {
                return snapshot(status: .unavailable, summary: "当前 Antigravity / Gemini 账号无权访问用量接口", updatedAt: now())
            }
            guard (200..<300).contains(response.statusCode) else {
                return snapshot(status: .unavailable, summary: "Antigravity / Gemini 用量接口暂时不可用（HTTP \(response.statusCode)）", updatedAt: now())
            }
            let windows = Self.parseUsageWindows(from: response.data)
            guard let window = AgentQuotaWindow.mostConstrained(windows) else {
                return snapshot(status: .unavailable, summary: "Antigravity / Gemini 用量接口返回格式无法识别", updatedAt: now())
            }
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
                updatedAt: now(),
                windows: AgentQuotaWindow.redacting(windows, secrets: credentials.secrets)
            )
        case let .failure(error):
            return snapshot(status: .unavailable, summary: failureSummary(error), updatedAt: now())
        }
    }

    static func parseUsageWindows(from data: Data) -> [AgentQuotaWindow] {
        guard let root = QuotaJSON.object(from: data) else { return [] }
        var windows: [AgentQuotaWindow] = []
        collectWindows(from: root, depth: 0, quotaContext: false, into: &windows)
        var result: [AgentQuotaWindow] = []
        for window in windows where !result.contains(window) {
            result.append(window)
        }
        return result
    }

    private static func collectWindows(from value: Any, depth: Int, quotaContext: Bool, into windows: inout [AgentQuotaWindow]) {
        guard depth <= 8 else { return }
        if let object = QuotaJSON.dictionary(value) {
            if let window = window(from: object, quotaContext: quotaContext) {
                windows.append(window)
            }
            for (key, nested) in object {
                let childContext = quotaContext || isQuotaContainerKey(key)
                collectWindows(from: nested, depth: depth + 1, quotaContext: childContext, into: &windows)
            }
        } else if let array = QuotaJSON.array(value) {
            for nested in array {
                collectWindows(from: nested, depth: depth + 1, quotaContext: quotaContext, into: &windows)
            }
        }
    }

    private static func isQuotaContainerKey(_ key: String) -> Bool {
        let normalized = key.lowercased()
        return normalized.contains("quota")
            || normalized == "buckets"
            || normalized == "usage"
            || normalized == "models"
            || normalized == "windows"
            || normalized == "limits"
            || normalized == "modelquotas"
    }

    private static func window(from object: [String: Any], quotaContext: Bool) -> AgentQuotaWindow? {
        let remainingPercent: Double?
        if let fraction = QuotaJSON.firstNumber(in: object, keys: ["remainingFraction", "remaining_fraction"]) {
            remainingPercent = fraction <= 1 ? clampPercent(fraction * 100) : clampPercent(fraction)
        } else if let usageLeft = QuotaJSON.firstNumber(in: object, keys: ["usageLeft", "quotaLeft"]) {
            remainingPercent = clampPercent(usageLeft)
        } else if quotaContext, let direct = QuotaJSON.firstNumber(
            in: object,
            keys: ["remaining_percent", "remainingPercent", "percentRemaining", "remainingPercentRemaining"]
        ) {
            remainingPercent = clampPercent(direct)
        } else if quotaContext, let used = QuotaJSON.firstNumber(
            in: object,
            keys: ["percentUsed", "used_percent", "usedPercent", "utilization"]
        ) {
            remainingPercent = 100 - clampPercent(used)
        } else {
            remainingPercent = nil
        }
        guard let remainingPercent else { return nil }

        let resetsAt = QuotaDateParser.parse(
            object["resetsAt"] ?? object["resets_at"] ?? object["resetAt"] ?? object["reset_at"] ?? object["resetTime"] ?? object["reset_time"]
        )
        return AgentQuotaWindow(label: label(for: object), remainingPercent: remainingPercent, resetsAt: resetsAt)
    }

    private static func label(for object: [String: Any]) -> String {
        if let explicit = QuotaJSON.firstString(in: object, keys: ["label", "title", "displayName"]) {
            return explicit
        }

        let subject = QuotaJSON.firstString(in: object, keys: ["group", "model", "modelId", "model_id", "tier"])
        let kind = QuotaJSON.firstString(in: object, keys: ["type", "cycle", "window", "limitType"])
        let localizedKind: String?
        switch kind?.lowercased() {
        case "five_hour", "fivehour", "session", "5h":
            localizedKind = "5 小时窗口"
        case "weekly", "week", "7d":
            localizedKind = "周窗口"
        default:
            localizedKind = kind
        }

        switch (subject, localizedKind) {
        case let (subject?, kind?):
            return "\(subject) \(kind)"
        case let (subject?, nil):
            return subject
        case let (nil, kind?):
            return kind
        case (nil, nil):
            return "模型组窗口"
        }
    }

    private var geminiDirectoryPath: String {
        rootDirectoryPath ?? joinPath(fileSystem.homeDirectoryPath, ".gemini")
    }

    private var candidateRootDirectories: [String] {
        [
            geminiDirectoryPath,
            joinPath(geminiDirectoryPath, "antigravity-cli"),
            joinPath(fileSystem.homeDirectoryPath, ".config/antigravity"),
            joinPath(fileSystem.homeDirectoryPath, "Library/Application Support/Antigravity")
        ]
    }

    private var credentialCandidatePaths: [String] {
        [
            joinPath(geminiDirectoryPath, "oauth_creds.json"),
            joinPath(geminiDirectoryPath, "auth.json"),
            joinPath(geminiDirectoryPath, "antigravity-cli/oauth_creds.json"),
            joinPath(geminiDirectoryPath, "antigravity-cli/auth.json"),
            joinPath(fileSystem.homeDirectoryPath, ".config/antigravity/auth.json")
        ]
    }

    private var cacheCandidatePaths: [String] {
        var paths: [String] = []
        if let quotaCachePath {
            paths.append(quotaCachePath)
        }
        paths.append(contentsOf: [
            joinPath(geminiDirectoryPath, "quota_cache.json"),
            joinPath(geminiDirectoryPath, "usage.json"),
            joinPath(geminiDirectoryPath, "statusline.json"),
            joinPath(geminiDirectoryPath, "antigravity-cli/quota_cache.json"),
            joinPath(geminiDirectoryPath, "antigravity-cli/usage.json"),
            joinPath(geminiDirectoryPath, "antigravity-cli/statusline.json"),
            joinPath(fileSystem.homeDirectoryPath, ".config/antigravity/quota_cache.json")
        ])
        return paths
    }

    private func loadCredentials() -> AntigravityCredentials? {
        for path in credentialCandidatePaths {
            guard let text = fileSystem.readText(atPath: path, maxBytes: 128 * 1024),
                  let root = QuotaJSON.object(from: text) else {
                continue
            }
            guard let accessToken = QuotaJSON.firstString(in: root, keys: ["access_token", "accessToken"]) else {
                continue
            }
            let refreshToken = QuotaJSON.firstString(in: root, keys: ["refresh_token", "refreshToken"])
            let expiresAt = QuotaDateParser.parse(
                root["expiry_date"] ?? root["expires_at"] ?? root["expiresAt"] ?? root["expiry"] ?? root["expires"]
            ) ?? QuotaJWTParser.expirationDate(for: accessToken)
            var secrets = [accessToken]
            if let refreshToken { secrets.append(refreshToken) }
            return AntigravityCredentials(
                accessToken: accessToken,
                refreshTokenPresent: refreshToken != nil,
                expiresAt: expiresAt,
                secrets: secrets
            )
        }
        return nil
    }

    private func loadProjectID() -> String? {
        let settingsPaths = [
            joinPath(geminiDirectoryPath, "settings.json"),
            joinPath(geminiDirectoryPath, "antigravity-cli/settings.json"),
            joinPath(fileSystem.homeDirectoryPath, ".config/antigravity/settings.json")
        ]
        let keys = ["project", "projectId", "project_id", "googleCloudProject", "google_cloud_project", "cloudaicompanionProject"]

        for path in settingsPaths {
            guard let text = fileSystem.readText(atPath: path, maxBytes: 128 * 1024),
                  let root = QuotaJSON.object(from: text),
                  let projectID = findString(in: root, keys: keys, depth: 0) else {
                continue
            }
            return projectID
        }
        return nil
    }

    private func findString(in value: Any, keys: [String], depth: Int) -> String? {
        guard depth <= 5 else { return nil }
        if let object = QuotaJSON.dictionary(value) {
            for key in keys {
                if let result = QuotaJSON.string(object[key]) { return result }
            }
            for nested in object.values {
                if let result = findString(in: nested, keys: keys, depth: depth + 1) {
                    return result
                }
            }
        } else if let array = QuotaJSON.array(value) {
            for nested in array {
                if let result = findString(in: nested, keys: keys, depth: depth + 1) {
                    return result
                }
            }
        }
        return nil
    }

    private func failureSummary(_ error: QuotaHTTPFailure) -> String {
        switch error {
        case .timeout:
            return "Antigravity / Gemini 用量查询超时，请稍后刷新"
        case .unreachable:
            return "网络不可达，暂时无法查询 Antigravity / Gemini 额度"
        case .cancelled:
            return "Antigravity / Gemini 用量查询已取消"
        case .invalidURL, .invalidResponse, .transportFailure:
            return "Antigravity / Gemini 用量接口暂时不可用"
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
