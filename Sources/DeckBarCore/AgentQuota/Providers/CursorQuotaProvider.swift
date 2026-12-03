import Foundation

private struct CursorCredentials: Sendable {
    let accessToken: String
    let expiresAt: Date?
    let secrets: [String]

    func isExpired(now: Date) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= now
    }
}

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
                    method: .get,
                    headers: [
                        "Authorization": "Bearer \(credentials.accessToken)",
                        "Accept": "application/json"
                    ],
                    timeout: 8
                )
                switch await httpClient.send(request) {
                case let .success(response):
                    if response.statusCode == 401 {
                        return snapshot(status: .signedOut, summary: "Cursor 登录状态已过期，请重新登录", updatedAt: now())
                    }
                    if response.statusCode == 403 {
                        onlineProblem = "当前 Cursor 账号无权访问用量接口"
                    } else if (200..<300).contains(response.statusCode) {
                        let windows = Self.parseUsageWindows(from: response.data)
                        if let window = AgentQuotaWindow.mostConstrained(windows) {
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
                        }
                        onlineProblem = "Cursor 用量接口返回格式无法识别"
                    } else if response.statusCode == 429 {
                        onlineProblem = "Cursor 用量接口暂时限流"
                    } else {
                        onlineProblem = "Cursor 用量接口暂时不可用（HTTP \(response.statusCode)）"
                    }
                case let .failure(error):
                    onlineProblem = failureSummary(error)
                }
            } else {
                onlineProblem = "当前未配置只读网络查询"
            }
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
        let inheritedReset = resetDate(from: root)
        var windows: [AgentQuotaWindow] = []
        collectWindows(from: root, keyHint: nil, inheritedReset: inheritedReset, depth: 0, into: &windows)
        var result: [AgentQuotaWindow] = []
        for window in windows where !result.contains(window) {
            result.append(window)
        }
        return result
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
        } else {
            let usedPercentages = CursorUsageKeys.usedPercent.compactMap { QuotaJSON.number(object[$0]) }
            if let mostUsedPercent = usedPercentages.max() {
                remainingPercent = 100 - clampPercent(mostUsedPercent)
            }
        }
        if remainingPercent == nil {
            let used = QuotaJSON.firstNumber(in: object, keys: CursorUsageKeys.usedAmount)
            let remaining = QuotaJSON.firstNumber(in: object, keys: CursorUsageKeys.remainingAmount)
            let limit = QuotaJSON.firstNumber(in: object, keys: CursorUsageKeys.limitAmount)

            if let limit, limit > 0, let used {
                remainingPercent = clampPercent((limit - used) / limit * 100)
            } else if let limit, limit > 0, let remaining {
                remainingPercent = clampPercent(remaining / limit * 100)
            } else {
                remainingPercent = nil
            }
        }
        guard let remainingPercent else { return nil }

        let resetsAt = resetDate(from: object) ?? inheritedReset
        return AgentQuotaWindow(label: label(for: object, keyHint: keyHint), remainingPercent: remainingPercent, resetsAt: resetsAt)
    }

    private static func resetDate(from object: [String: Any]) -> Date? {
        for key in CursorUsageKeys.reset {
            if let direct = QuotaDateParser.parse(object[key]) {
                return direct
            }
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
        case "planUsage", "plan_usage":
            return "套餐额度"
        case "gpt-4":
            return "GPT-4 请求"
        case "gpt-4o":
            return "GPT-4o 请求"
        default:
            return "\(keyHint) 额度"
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
        var paths: [String] = []
        if let usageCachePath { paths.append(usageCachePath) }
        for root in candidateRootDirectories {
            paths.append(contentsOf: [
                joinPath(root, "usage.json"),
                joinPath(root, "quota.json"),
                joinPath(root, "usage-summary.json"),
                joinPath(root, "User/globalStorage/usage.json"),
                joinPath(root, "User/globalStorage/quota.json")
            ])
        }
        return paths
    }

    private var credentialCandidatePaths: [String] {
        var paths: [String] = []
        for root in candidateRootDirectories {
            paths.append(contentsOf: [
                joinPath(root, "cursor-auth.json"),
                joinPath(root, "auth.json"),
                joinPath(root, "User/globalStorage/cursor-auth.json")
            ])
        }
        return paths
    }

    private func loadCredentials() -> CursorCredentials? {
        if let injected = accessTokenProvider?(), !injected.isEmpty {
            return CursorCredentials(
                accessToken: injected,
                expiresAt: QuotaJWTParser.expirationDate(for: injected),
                secrets: [injected]
            )
        }

        for path in credentialCandidatePaths {
            guard let text = fileSystem.readText(atPath: path, maxBytes: 128 * 1024),
                  let root = QuotaJSON.object(from: text) else {
                continue
            }
            guard let token = QuotaJSON.firstString(in: root, keys: ["accessToken", "access_token", "token"]) else {
                continue
            }
            let expiresAt = QuotaDateParser.parse(root["expires_at"] ?? root["expiresAt"] ?? root["expiry"])
                ?? QuotaJWTParser.expirationDate(for: token)
            return CursorCredentials(accessToken: token, expiresAt: expiresAt, secrets: [token])
        }
        return nil
    }

    private func failureSummary(_ error: QuotaHTTPFailure) -> String {
        switch error {
        case .timeout:
            return "Cursor 用量查询超时"
        case .unreachable:
            return "网络不可达，暂时无法查询 Cursor 额度"
        case .cancelled:
            return "Cursor 用量查询已取消"
        case .invalidURL, .invalidResponse, .transportFailure:
            return "Cursor 用量接口暂时不可用"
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
