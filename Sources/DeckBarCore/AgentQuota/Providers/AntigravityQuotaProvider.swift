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
        guard isInstalledLocally() else { return QuotaProviderSupport.unavailableSnapshot(for: self, now: currentTime) }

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
            )
        {
            return cached
        }
        let cacheDiagnostic = cache.windows == nil && cache.sawUnreadable ? "，且本地额度缓存损坏" : ""

        let loaded = loadCredentials()
        if loaded?.isExpired(now: currentTime) == true, loaded?.refreshTokenPresent == true {
            return snapshot(
                status: .unavailable, summary: "Antigravity / Gemini 访问令牌已过期，等待客户端自行刷新", updatedAt: currentTime)
        }
        if let blocked = QuotaProviderSupport.guardSnapshot(for: self, credentials: loaded, now: currentTime) {
            return blocked
        }
        let credentials = loaded!
        guard let httpClient else {
            return snapshot(
                status: .unavailable, summary: "当前未配置只读网络查询，且本地没有可用额度缓存" + cacheDiagnostic, updatedAt: currentTime)
        }

        let body =
            loadProjectID().flatMap { try? JSONSerialization.data(withJSONObject: ["project": $0]) } ?? Data("{}".utf8)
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

        return QuotaProviderSupport.onlineSnapshot(
            for: self,
            result: await httpClient.send(request),
            now: now(),
            secrets: credentials.secrets,
            suffix: cacheDiagnostic,
            parseWindows: Self.parseUsageWindows
        )
    }

    static func parseUsageWindows(from data: Data) -> [AgentQuotaWindow] {
        guard let root = QuotaJSON.object(from: data) else { return [] }
        var windows: [AgentQuotaWindow] = []
        QuotaProviderSupport.walkObjects(
            in: root,
            maximumDepth: 8,
            childContext: { $0 || ($1.map(isQuotaContainerKey) ?? false) },
            body: { object, _, _, context in
                if let window = window(from: object, quotaContext: context) {
                    windows.append(window)
                }
            }
        )
        return QuotaProviderSupport.deduplicated(windows)
    }

    private static func isQuotaContainerKey(_ key: String) -> Bool {
        let normalized = key.lowercased()
        return normalized.contains("quota")
            || ["buckets", "usage", "models", "windows", "limits", "modelquotas"].contains(normalized)
    }

    private static func window(from object: [String: Any], quotaContext: Bool) -> AgentQuotaWindow? {
        // Outer keys (fraction/usageLeft) are recognised anywhere; direct/used only inside quota containers.
        let outer = QuotaProviderSupport.percentageWindow(
            from: object, fallbackLabel: label(for: object),
            directKeys: ["usageLeft", "quotaLeft"],
            fractionKeys: ["remainingFraction", "remaining_fraction"],
            usedPercentKeys: [], labelKeys: []
        )
        let inner =
            quotaContext
            ? QuotaProviderSupport.percentageWindow(
                from: object, fallbackLabel: label(for: object),
                directKeys: ["remaining_percent", "remainingPercent", "percentRemaining", "remainingPercentRemaining"],
                fractionKeys: [], usedPercentKeys: ["percentUsed", "used_percent", "usedPercent", "utilization"],
                labelKeys: []
            ) : nil
        return outer ?? inner
    }

    private static func label(for object: [String: Any]) -> String {
        if let explicit = QuotaJSON.firstString(in: object, keys: ["label", "title", "displayName"]) {
            return explicit
        }
        let subject = QuotaJSON.firstString(in: object, keys: ["group", "model", "modelId", "model_id", "tier"])
        let kind = QuotaJSON.firstString(in: object, keys: ["type", "cycle", "window", "limitType"])
        let localized: String? =
            switch kind?.lowercased() {
            case "five_hour", "fivehour", "session", "5h": "5 小时窗口"
            case "weekly", "week", "7d": "周窗口"
            default: kind
            }
        let joined = [subject, localized].compactMap { $0 }.joined(separator: " ")
        return joined.isEmpty ? "模型组窗口" : joined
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
        QuotaProviderSupport.paths(
            root: geminiDirectoryPath,
            components: [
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
        let settingsPaths =
            QuotaProviderSupport.paths(
                root: geminiDirectoryPath,
                components: [
                    "settings.json", "antigravity-cli/settings.json"
                ]) + [joinPath(fileSystem.homeDirectoryPath, ".config/antigravity/settings.json")]
        let keys = [
            "project", "projectId", "project_id", "googleCloudProject", "google_cloud_project",
            "cloudaicompanionProject"
        ]
        for path in settingsPaths {
            guard let text = fileSystem.readText(atPath: path, maxBytes: 128 * 1024),
                let root = QuotaJSON.object(from: text),
                let projectID = QuotaProviderSupport.findFirstString(in: root, keys: keys)
            else { continue }
            return projectID
        }
        return nil
    }
}
