import Foundation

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

        let cache = QuotaProviderSupport.scanWindowCaches(fileSystem: fileSystem, paths: cacheCandidatePaths) {
            Self.parseUsageWindows(from: $0)
        }
        if let windows = cache.windows,
           let cached = QuotaProviderSupport.snapshot(
               for: self,
               windows: windows,
               now: now(),
               prefix: "本地缓存",
               updatedAt: cache.observedAt ?? now()
           ) {
            return cached
        }
        if cache.sawUnreadable {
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

        let body = loadProjectID().flatMap { try? JSONSerialization.data(withJSONObject: ["project": $0]) } ?? Data("{}".utf8)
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
            body: body
        )

        switch await httpClient.send(request) {
        case let .success(response):
            if let problem = QuotaProviderSupport.responseProblem(statusCode: response.statusCode, providerName: displayName) {
                return snapshot(status: problem.status, summary: problem.summary, updatedAt: now())
            }
            let windows = Self.parseUsageWindows(from: response.data)
            if let live = QuotaProviderSupport.snapshot(for: self, windows: windows, now: now(), secrets: credentials.secrets, updatedAt: now()) {
                return live
            }
            return snapshot(status: .unavailable, summary: "Antigravity / Gemini 用量接口返回格式无法识别", updatedAt: now())
        case let .failure(error):
            let summary = QuotaProviderSupport.failureSummary(error, providerName: displayName)
            return snapshot(status: .unavailable, summary: summary, updatedAt: now())
        }
    }

    static func parseUsageWindows(from data: Data) -> [AgentQuotaWindow] {
        guard let root = QuotaJSON.object(from: data) else { return [] }
        var windows: [AgentQuotaWindow] = []
        collectWindows(from: root, depth: 0, quotaContext: false, into: &windows)
        return QuotaProviderSupport.deduplicated(windows)
    }

    private static func collectWindows(from value: Any, depth: Int, quotaContext: Bool, into windows: inout [AgentQuotaWindow]) {
        guard depth <= 8 else { return }
        if let object = QuotaJSON.dictionary(value) {
            if let window = window(from: object, quotaContext: quotaContext) {
                windows.append(window)
            }
            for (key, nested) in object {
                collectWindows(from: nested, depth: depth + 1, quotaContext: quotaContext || isQuotaContainerKey(key), into: &windows)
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
            || ["buckets", "usage", "models", "windows", "limits", "modelquotas"].contains(normalized)
    }

    private static func window(from object: [String: Any], quotaContext: Bool) -> AgentQuotaWindow? {
        let remainingPercent: Double?
        if let fraction = QuotaJSON.firstNumber(in: object, keys: ["remainingFraction", "remaining_fraction"]) {
            remainingPercent = fraction <= 1 ? clampPercent(fraction * 100) : clampPercent(fraction)
        } else if let usageLeft = QuotaJSON.firstNumber(in: object, keys: ["usageLeft", "quotaLeft"]) {
            remainingPercent = clampPercent(usageLeft)
        } else if quotaContext, let direct = QuotaJSON.firstNumber(in: object, keys: ["remaining_percent", "remainingPercent", "percentRemaining", "remainingPercentRemaining"]) {
            remainingPercent = clampPercent(direct)
        } else if quotaContext, let used = QuotaJSON.firstNumber(in: object, keys: ["percentUsed", "used_percent", "usedPercent", "utilization"]) {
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
        case "five_hour", "fivehour", "session", "5h": localizedKind = "5 小时窗口"
        case "weekly", "week", "7d": localizedKind = "周窗口"
        default: localizedKind = kind
        }
        switch (subject, localizedKind) {
        case let (subject?, kind?): return "\(subject) \(kind)"
        case let (subject?, nil): return subject
        case let (nil, kind?): return kind
        case (nil, nil): return "模型组窗口"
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
        QuotaProviderSupport.paths(root: geminiDirectoryPath, components: [
            "oauth_creds.json", "auth.json", "antigravity-cli/oauth_creds.json", "antigravity-cli/auth.json"
        ]) + [joinPath(fileSystem.homeDirectoryPath, ".config/antigravity/auth.json")]
    }

    private var cacheCandidatePaths: [String] {
        QuotaProviderSupport.prefixedPaths(
            override: quotaCachePath,
            roots: [geminiDirectoryPath, joinPath(fileSystem.homeDirectoryPath, ".config/antigravity")],
            components: [
                "quota_cache.json", "usage.json", "statusline.json", "antigravity-cli/quota_cache.json",
                "antigravity-cli/usage.json", "antigravity-cli/statusline.json"
            ]
        )
    }

    private func loadCredentials() -> QuotaCredentials? {
        QuotaProviderSupport.credential(
            fileSystem: fileSystem,
            paths: credentialCandidatePaths,
            accessTokenKeys: ["access_token", "accessToken"],
            expiryKeys: ["expiry_date", "expires_at", "expiresAt", "expiry", "expires"]
        )
    }

    private func loadProjectID() -> String? {
        let settingsPaths = QuotaProviderSupport.paths(root: geminiDirectoryPath, components: [
            "settings.json", "antigravity-cli/settings.json"
        ]) + [joinPath(fileSystem.homeDirectoryPath, ".config/antigravity/settings.json")]
        let keys = ["project", "projectId", "project_id", "googleCloudProject", "google_cloud_project", "cloudaicompanionProject"]
        for path in settingsPaths {
            guard let text = fileSystem.readText(atPath: path, maxBytes: 128 * 1024),
                  let root = QuotaJSON.object(from: text),
                  let projectID = QuotaProviderSupport.findFirstString(in: root, keys: keys) else { continue }
            return projectID
        }
        return nil
    }
}
