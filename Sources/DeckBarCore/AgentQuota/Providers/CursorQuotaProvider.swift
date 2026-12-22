import Foundation

private enum CursorUsageKeys {
    static let directRemaining = ["remaining_percent", "remainingPercent", "quota_remaining_percent", "quotaRemainingPercent"]
    static let usedPercent = ["percentUsed", "used_percent", "usedPercent", "totalPercentUsed", "autoPercentUsed", "apiPercentUsed", "serverPercentUsed", "usagePercent", "utilization"]
    static let usedAmount = ["numRequests", "requestsUsed", "used", "amountUsed", "usdUsed", "usedCredits", "usedCents", "includedSpend", "totalSpend", "planUsedCents"]
    static let remainingAmount = ["remaining", "amountRemaining", "usdRemaining"]
    static let limitAmount = ["maxRequestUsage", "requestLimit", "limit", "amountLimit", "usdLimit", "maxUsage", "creditLimit", "includedLimit", "limitCents", "totalLimitCents", "planLimitCents"]
    static let reset = ["resets_at", "reset_at", "resetsAt", "resetAt", "endOfPeriod", "billingCycleEnd", "billingCycleEndsAt", "billing_cycle_end", "periodEndsAt"]
}

public struct CursorQuotaProvider: AgentQuotaProvider {
    public let providerID = "cursor"
    public let displayName = "Cursor"

    private let fileSystem: any QuotaFileSystem
    private let httpClient: (any QuotaHTTPClient)?
    private let usageEndpoint: URL
    private let rootDirectoryPath: String?
    private let usageCachePath: String?
    private let accessTokenProvider: (@Sendable () -> String?)?
    private let now: @Sendable () -> Date

    public init(
        fileSystem: any QuotaFileSystem,
        httpClient: (any QuotaHTTPClient)? = nil,
        usageEndpoint: URL = URL(string: "https://api2.cursor.sh/auth/usage")!,
        rootDirectoryPath: String? = nil,
        usageCachePath: String? = nil,
        accessTokenProvider: (@Sendable () -> String?)? = nil,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.fileSystem = fileSystem
        self.httpClient = httpClient
        self.usageEndpoint = usageEndpoint
        self.rootDirectoryPath = rootDirectoryPath
        self.usageCachePath = usageCachePath
        self.accessTokenProvider = accessTokenProvider
        self.now = now
    }

    public func isInstalledLocally() -> Bool {
        candidateRootDirectories.contains { fileSystem.directoryExists(atPath: $0) }
            || cacheCandidatePaths.contains { fileSystem.fileExists(atPath: $0) }
            || credentialCandidatePaths.contains { fileSystem.fileExists(atPath: $0) }
    }

    public func fetchQuota() async -> AgentQuotaSnapshot {
        let currentTime = now()
        guard isInstalledLocally() else { return QuotaProviderSupport.unavailableSnapshot(for: self, now: currentTime) }

        var onlineProblem: String?
        var credentialProblem = false
        let credentials = loadCredentials()
        if let credentials {
            if credentials.isExpired(now: currentTime) {
                credentialProblem = true
                onlineProblem = CoreL10n.quotaCursorCredentialsExpiredShort
            } else if let httpClient {
                let request = QuotaHTTPRequest(
                    url: usageEndpoint,
                    headers: ["Authorization": "Bearer \(credentials.accessToken)", "Accept": "application/json"]
                )
                let result = await httpClient.send(request)
                if case .success(let response) = result, response.statusCode == 401 {
                    return snapshot(status: .signedOut, summary: CoreL10n.quotaSessionExpired(displayName), updatedAt: now())
                }
                let online = QuotaProviderSupport.onlineProblem(result: result, providerName: displayName) {
                    Self.parseUsageWindows(from: $0)
                }
                if let live = QuotaProviderSupport.snapshot(for: self, windows: online.windows, now: now(), secrets: credentials.secrets, updatedAt: now()) {
                    return live
                }
                onlineProblem = online.problem
            } else {
                onlineProblem = CoreL10n.quotaNoReadOnlyNetwork
            }
        }

        let cache = QuotaProviderSupport.scanWindowCaches(fileSystem: fileSystem, paths: cacheCandidatePaths) {
            Self.parseUsageWindows(from: $0)
        }
        if let windows = cache.windows,
           let cached = QuotaProviderSupport.snapshot(
               for: self,
               windows: windows,
               now: now(),
               prefix: CoreL10n.quotaLocalCache,
               updatedAt: cache.observedAt ?? now()
           ) {
            return cached
        }
        if credentialProblem {
            return snapshot(status: .signedOut, summary: CoreL10n.quotaCredentialsExpired(displayName), updatedAt: now())
        }
        if credentials == nil {
            return snapshot(status: .signedOut, summary: CoreL10n.quotaCredentialsNotFound(displayName), updatedAt: currentTime)
        }

        let summary = CoreL10n.quotaNoLocalSnapshot(onlineProblem ?? CoreL10n.quotaCursorUnavailableFallback)
            + (cache.windows == nil && cache.sawUnreadable ? CoreL10n.quotaLocalCacheCorruptedSuffix : "")
        return snapshot(status: .unavailable, summary: summary, updatedAt: now())
    }

    static func parseUsageWindows(from data: Data) -> [AgentQuotaWindow] {
        guard let root = QuotaJSON.object(from: data) else { return [] }
        var windows: [AgentQuotaWindow] = []
        QuotaProviderSupport.walkObjects(in: root, maximumDepth: 6, inheritedReset: resetDate(from: root)) { object, keyHint, inheritedReset, _ in
            if let window = window(from: object, keyHint: keyHint, inheritedReset: inheritedReset) {
                windows.append(window)
            }
        }
        return QuotaProviderSupport.deduplicated(windows)
    }

    private static func window(from object: [String: Any], keyHint: String?, inheritedReset: Date?) -> AgentQuotaWindow? {
        var remainingPercent: Double?
        if let direct = QuotaJSON.firstNumber(in: object, keys: CursorUsageKeys.directRemaining) {
            remainingPercent = clampPercent(direct)
        } else if let mostUsedPercent = CursorUsageKeys.usedPercent.compactMap({ QuotaJSON.number(object[$0]) }).max() {
            remainingPercent = 100 - clampPercent(mostUsedPercent)
        }
        if remainingPercent == nil {
            remainingPercent = QuotaProviderSupport.remainingPercent(
                used: QuotaJSON.firstNumber(in: object, keys: CursorUsageKeys.usedAmount),
                remaining: QuotaJSON.firstNumber(in: object, keys: CursorUsageKeys.remainingAmount),
                limit: QuotaJSON.firstNumber(in: object, keys: CursorUsageKeys.limitAmount)
            )
        }
        guard let remainingPercent else { return nil }
        return AgentQuotaWindow(
            label: label(for: object, keyHint: keyHint),
            remainingPercent: remainingPercent,
            resetsAt: resetDate(from: object) ?? inheritedReset
        )
    }

    private static func resetDate(from object: [String: Any]) -> Date? {
        for key in CursorUsageKeys.reset {
            if let direct = QuotaDateParser.parse(object[key]) { return direct }
        }
        guard let start = QuotaDateParser.parse(object["startOfMonth"] ?? object["start_of_month"] ?? object["billingCycleStartsAt"]) else {
            return nil
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        return calendar.date(byAdding: .month, value: 1, to: start)
    }

    private static func label(for object: [String: Any], keyHint: String?) -> String {
        if let explicit = QuotaJSON.firstString(in: object, keys: ["label", "title", "name", "displayName"]) {
            return explicit
        }
        guard let keyHint, !keyHint.isEmpty else { return CoreL10n.quotaWindowAccount }
        switch keyHint {
        case "planUsage", "plan_usage": return CoreL10n.quotaWindowPlan
        case "gpt-4": return CoreL10n.quotaWindowGPT4
        case "gpt-4o": return CoreL10n.quotaWindowGPT4o
        default: return CoreL10n.quotaWindowNamed(keyHint)
        }
    }

    private var primaryRootDirectoryPath: String {
        rootDirectoryPath ?? joinPath(fileSystem.homeDirectoryPath, "Library/Application Support/Cursor")
    }

    private var candidateRootDirectories: [String] {
        var paths = [primaryRootDirectoryPath]
        if rootDirectoryPath == nil {
            paths.append(joinPath(fileSystem.homeDirectoryPath, ".config/Cursor"))
        }
        return paths
    }

    private var cacheCandidatePaths: [String] {
        QuotaProviderSupport.prefixedPaths(
            override: usageCachePath,
            roots: candidateRootDirectories,
            components: ["usage.json", "quota.json", "usage-summary.json", "User/globalStorage/usage.json", "User/globalStorage/quota.json"]
        )
    }

    private var credentialCandidatePaths: [String] {
        candidateRootDirectories.flatMap {
            QuotaProviderSupport.paths(root: $0, components: ["cursor-auth.json", "auth.json", "User/globalStorage/cursor-auth.json"])
        }
    }

    private func loadCredentials() -> QuotaCredentials? {
        if let injected = accessTokenProvider?(), !injected.isEmpty {
            return QuotaCredentials(
                accessToken: injected,
                expiresAt: QuotaJWTParser.expirationDate(for: injected),
                secrets: [injected]
            )
        }
        return QuotaProviderSupport.credential(
            fileSystem: fileSystem,
            paths: credentialCandidatePaths,
            accessTokenKeys: ["accessToken", "access_token", "token"],
            refreshTokenKeys: []
        )
    }
}
