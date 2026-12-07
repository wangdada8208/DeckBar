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
        guard isInstalledLocally() else {
            return snapshot(status: .unavailable, summary: "未检测到 Cursor 本地安装", updatedAt: currentTime)
        }

        var onlineProblem: String?
        var credentialProblem = false
        if let credentials = loadCredentials() {
            if credentials.isExpired(now: currentTime) {
                credentialProblem = true
                onlineProblem = "Cursor 登录凭证已过期"
            } else if let httpClient {
                let request = QuotaHTTPRequest(
                    url: usageEndpoint,
                    headers: ["Authorization": "Bearer \(credentials.accessToken)", "Accept": "application/json"]
                )
                switch await httpClient.send(request) {
                case let .success(response):
                    if response.statusCode == 401 {
                        return snapshot(status: .signedOut, summary: "Cursor 登录状态已过期，请重新登录", updatedAt: now())
                    }
                    if (200..<300).contains(response.statusCode) {
                        let windows = Self.parseUsageWindows(from: response.data)
                        if let live = QuotaProviderSupport.snapshot(for: self, windows: windows, now: now(), secrets: credentials.secrets, updatedAt: now()) {
                            return live
                        }
                        onlineProblem = "Cursor 用量接口返回格式无法识别"
                    } else if response.statusCode == 403 {
                        onlineProblem = "当前 Cursor 账号无权访问用量接口"
                    } else if response.statusCode == 429 {
                        onlineProblem = "Cursor 用量接口暂时限流"
                    } else {
                        onlineProblem = "Cursor 用量接口暂时不可用（HTTP \(response.statusCode)）"
                    }
                case let .failure(error):
                    onlineProblem = QuotaProviderSupport.failureSummary(error, providerName: displayName, timeoutSuffix: "")
                }
            } else {
                onlineProblem = "当前未配置只读网络查询"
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
               prefix: "本地缓存",
               updatedAt: cache.observedAt ?? now()
           ) {
            return cached
        }
        if cache.sawUnreadable {
            return snapshot(status: .unavailable, summary: "Cursor 本地额度缓存无法识别", updatedAt: now())
        }
        if credentialProblem {
            return snapshot(status: .signedOut, summary: "Cursor 登录凭证已过期，请重新登录", updatedAt: now())
        }
        if loadCredentials() == nil {
            return snapshot(status: .signedOut, summary: "未找到 Cursor 登录凭证，请先登录", updatedAt: currentTime)
        }

        let summary = (onlineProblem ?? "Cursor 暂时无法查询额度") + "，且本地没有可用额度快照"
        return snapshot(status: .unavailable, summary: summary, updatedAt: now())
    }

    static func parseUsageWindows(from data: Data) -> [AgentQuotaWindow] {
        guard let root = QuotaJSON.object(from: data) else { return [] }
        var windows: [AgentQuotaWindow] = []
        collectWindows(from: root, keyHint: nil, inheritedReset: resetDate(from: root), depth: 0, into: &windows)
        return QuotaProviderSupport.deduplicated(windows)
    }

    private static func collectWindows(
        from value: Any,
        keyHint: String?,
        inheritedReset: Date?,
        depth: Int,
        into windows: inout [AgentQuotaWindow]
    ) {
        guard depth <= 6 else { return }
        if let object = QuotaJSON.dictionary(value) {
            if let window = window(from: object, keyHint: keyHint, inheritedReset: inheritedReset) {
                windows.append(window)
            }
            for (key, nested) in object {
                collectWindows(from: nested, keyHint: key, inheritedReset: inheritedReset, depth: depth + 1, into: &windows)
            }
        } else if let array = QuotaJSON.array(value) {
            for nested in array {
                collectWindows(from: nested, keyHint: keyHint, inheritedReset: inheritedReset, depth: depth + 1, into: &windows)
            }
        }
    }

    private static func window(from object: [String: Any], keyHint: String?, inheritedReset: Date?) -> AgentQuotaWindow? {
        var remainingPercent: Double?
        if let direct = QuotaJSON.firstNumber(in: object, keys: CursorUsageKeys.directRemaining) {
            remainingPercent = clampPercent(direct)
        } else if let mostUsedPercent = CursorUsageKeys.usedPercent.compactMap({ QuotaJSON.number(object[$0]) }).max() {
            remainingPercent = 100 - clampPercent(mostUsedPercent)
        }
        if remainingPercent == nil {
            let used = QuotaJSON.firstNumber(in: object, keys: CursorUsageKeys.usedAmount)
            let remaining = QuotaJSON.firstNumber(in: object, keys: CursorUsageKeys.remainingAmount)
            let limit = QuotaJSON.firstNumber(in: object, keys: CursorUsageKeys.limitAmount)
            if let limit, limit > 0, let used {
                remainingPercent = clampPercent((limit - used) / limit * 100)
            } else if let limit, limit > 0, let remaining {
                remainingPercent = clampPercent(remaining / limit * 100)
            }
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
        guard let keyHint, !keyHint.isEmpty else { return "账号额度" }
        switch keyHint {
        case "planUsage", "plan_usage": return "套餐额度"
        case "gpt-4": return "GPT-4 请求"
        case "gpt-4o": return "GPT-4o 请求"
        default: return "\(keyHint) 额度"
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
