import Foundation

struct DevinParsedUsage: Equatable, Sendable {
    var windows: [AgentQuotaWindow]
    var notes: [String]
    var planName: String?
    var unlimited: Bool

    var hasUsableData: Bool {
        !windows.isEmpty || unlimited || !notes.isEmpty
    }
}

public struct DevinQuotaProvider: AgentQuotaProvider {
    public let providerID = "devin"
    public let displayName = "Devin"

    private let fileSystem: any QuotaFileSystem
    private let httpClient: (any QuotaHTTPClient)?
    private let usageEndpoint: URL?
    private let rootDirectoryPath: String?
    private let quotaCachePath: String?
    private let now: @Sendable () -> Date

    public init(
        fileSystem: any QuotaFileSystem,
        httpClient: (any QuotaHTTPClient)? = nil,
        usageEndpoint: URL? = nil,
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
            return snapshot(status: .unavailable, summary: "未检测到 Devin 本地安装", updatedAt: currentTime)
        }

        var sawUnreadableCache = false
        for path in cacheCandidatePaths where fileSystem.fileExists(atPath: path) {
            guard let data = fileSystem.readFile(atPath: path, maxBytes: 512 * 1024),
                  let parsed = Self.parseUsage(from: data, now: now()) else {
                sawUnreadableCache = true
                continue
            }
            if parsed.hasUsableData {
                let observedAt = fileSystem.modificationDate(atPath: path) ?? now()
                return snapshot(for: parsed, prefix: "本地缓存", updatedAt: observedAt)
            }
            sawUnreadableCache = true
        }
        if sawUnreadableCache {
            return snapshot(status: .unavailable, summary: "Devin 本地额度缓存无法识别", updatedAt: now())
        }

        guard let credentials = loadCredentials() else {
            return snapshot(status: .signedOut, summary: "未找到 Devin 登录凭证，请先登录", updatedAt: currentTime)
        }
        guard !credentials.isExpired(now: currentTime) else {
            return snapshot(status: .signedOut, summary: "Devin 登录凭证已过期，请重新登录", updatedAt: currentTime)
        }
        guard let usageEndpoint, let httpClient else {
            return snapshot(status: .unavailable, summary: "未配置 Devin 额度查询接口，且本地没有可用额度缓存", updatedAt: currentTime)
        }

        let usesCodeiumServiceKey = usageEndpoint.absoluteString.contains("server.codeium.com/api/v1/")
        var headers = ["Accept": "application/json", "Content-Type": "application/json"]
        var body: Data?
        if usesCodeiumServiceKey {
            body = try? JSONSerialization.data(withJSONObject: ["service_key": credentials.accessToken])
        } else {
            headers["Authorization"] = "Bearer \(credentials.accessToken)"
        }
        let request = QuotaHTTPRequest(
            url: usageEndpoint,
            method: usesCodeiumServiceKey ? .post : .get,
            headers: headers,
            body: body
        )

        switch await httpClient.send(request) {
        case let .success(response):
            if let problem = QuotaProviderSupport.responseProblem(statusCode: response.statusCode, providerName: displayName) {
                return snapshot(status: problem.status, summary: problem.summary, updatedAt: now())
            }
            guard let parsed = Self.parseUsage(from: response.data, now: now()), parsed.hasUsableData else {
                return snapshot(status: .unavailable, summary: "Devin 用量接口返回格式无法识别", updatedAt: now())
            }
            return snapshot(for: parsed, prefix: nil, secrets: credentials.secrets, updatedAt: now())
        case let .failure(error):
            let summary = QuotaProviderSupport.failureSummary(error, providerName: displayName)
            return snapshot(status: .unavailable, summary: summary, updatedAt: now())
        }
    }

    static func parseUsage(from data: Data, now: Date) -> DevinParsedUsage? {
        guard let root = QuotaJSON.object(from: data) else { return nil }
        var windows: [AgentQuotaWindow] = []
        var notes: [String] = []
        let planName = QuotaProviderSupport.findFirstString(
            in: root,
            keys: ["plan", "planName", "plan_name", "plan_type", "tier", "subscriptionPlan"]
        )

        appendNamedPercentageWindows(from: root, into: &windows)
        appendACUWindows(from: root, into: &windows)
        appendCreditBalanceWindow(from: root, into: &windows)
        collectGenericWindows(from: root, into: &windows)

        var unlimited = false
        if QuotaJSON.bool(root["unlimited"] ?? root["isUnlimited"] ?? root["quota_unlimited"]) == true {
            unlimited = true
            notes.append("当前套餐不限量")
        }
        if let freeModelNote = detectFreeModelNote(in: root, planName: planName, now: now) {
            notes.append(freeModelNote)
        }
        return DevinParsedUsage(
            windows: QuotaProviderSupport.deduplicated(windows),
            notes: notes.reduce(into: []) { if !$1.isEmpty && !$0.contains($1) { $0.append($1) } },
            planName: planName,
            unlimited: unlimited
        )
    }

    private static func appendNamedPercentageWindows(from root: [String: Any], into windows: inout [AgentQuotaWindow]) {
        let containers = [root] + ["quota", "quotas", "usage", "account"].compactMap { QuotaJSON.dictionary(root[$0]) }
        let names: [(key: String, label: String)] = [
            ("daily", "每日额度"), ("daily_quota", "每日额度"), ("dailyQuota", "每日额度"),
            ("weekly", "每周额度"), ("weekly_quota", "每周额度"), ("weeklyQuota", "每周额度")
        ]
        for container in containers {
            for name in names {
                if let object = QuotaJSON.dictionary(container[name.key]),
                   let window = percentageWindow(from: object, fallbackLabel: name.label) {
                    windows.append(window)
                }
            }
        }
    }

    private static func appendACUWindows(from root: [String: Any], into windows: inout [AgentQuotaWindow]) {
        let candidates = [
            QuotaJSON.dictionary(root["acu"]),
            QuotaJSON.dictionary(root["acu_usage"]),
            QuotaJSON.dictionary(root["acuUsage"]),
            QuotaJSON.dictionary(QuotaJSON.value(atPath: ["usage", "acu"], in: root)),
            QuotaJSON.dictionary(QuotaJSON.value(atPath: ["account", "acu"], in: root))
        ]
        for object in candidates.compactMap({ $0 }) {
            guard QuotaJSON.bool(object["unlimited"] ?? object["isUnlimited"]) != true else { continue }
            if let direct = percentageWindow(from: object, fallbackLabel: "ACU 余额") {
                windows.append(direct)
                continue
            }
            let used = QuotaJSON.firstNumber(in: object, keys: ["used_acus", "usedAcus", "acuUsed", "billed_acus", "used", "consumed"])
            let remaining = QuotaJSON.firstNumber(in: object, keys: ["remaining_acus", "remainingAcus", "acuRemaining", "remaining"])
            let limit = QuotaJSON.firstNumber(in: object, keys: ["acu_limit", "acuLimit", "quota_acus", "quotaAcus", "allowance", "limit"])
            guard let percent = QuotaProviderSupport.remainingPercent(used: used, remaining: remaining, limit: limit) else { continue }
            let resetsAt = QuotaDateParser.parse(object["resets_at"] ?? object["reset_at"] ?? object["resetsAt"] ?? object["resetAt"])
            windows.append(AgentQuotaWindow(label: "ACU 余额", remainingPercent: percent, resetsAt: resetsAt))
        }
    }

    private static func appendCreditBalanceWindow(from root: [String: Any], into windows: inout [AgentQuotaWindow]) {
        guard let available = QuotaJSON.firstNumber(in: root, keys: ["addOnCreditsAvailable", "add_on_credits_available"]),
              let used = QuotaJSON.firstNumber(in: root, keys: ["addOnCreditsUsed", "add_on_credits_used"]),
              available + used > 0 else { return }
        let resetsAt = QuotaDateParser.parse(root["billingCycleEnd"] ?? root["billing_cycle_end"] ?? root["resetAt"])
        windows.append(AgentQuotaWindow(
            label: "附加额度余额",
            remainingPercent: clampPercent(available / (available + used) * 100),
            resetsAt: resetsAt
        ))
    }

    private static func collectGenericWindows(from root: [String: Any], into windows: inout [AgentQuotaWindow]) {
        let namedWindowKeys: Set<String> = ["acu", "acu_usage", "acuUsage", "daily", "daily_quota", "dailyQuota", "weekly", "weekly_quota", "weeklyQuota"]
        QuotaProviderSupport.forEachObject(in: root, maximumDepth: 6, skippedKeys: namedWindowKeys) { object in
            if let window = percentageWindow(from: object, fallbackLabel: "账号额度") {
                windows.append(window)
            }
        }
    }

    private static func percentageWindow(from object: [String: Any], fallbackLabel: String) -> AgentQuotaWindow? {
        QuotaProviderSupport.percentageWindow(from: object, fallbackLabel: fallbackLabel)
    }

    private static func detectFreeModelNote(in root: [String: Any], planName: String?, now: Date) -> String? {
        if let explicit = explicitFreeModel(in: root) {
            return "\(explicit) 当前为免费模型，不计入套餐额度"
        }
        guard let model = QuotaProviderSupport.findFirstString(
            in: root,
            keys: ["selected_model", "selectedModel", "default_model", "defaultModel", "model", "modelName"]
        ), model.localizedCaseInsensitiveContains("swe-2.1") else { return nil }

        if let freeUntilText = QuotaProviderSupport.findFirstString(in: root, keys: ["free_until", "freeUntil", "freeThrough"]),
           let freeUntil = QuotaDateParser.parse(freeUntilText),
           freeUntil > now {
            return "SWE-2.1 促销期内不计入套餐额度"
        }

        let isEnterprise = planName?.localizedCaseInsensitiveContains("enterprise") == true
            || planName?.localizedCaseInsensitiveContains("acu") == true
        if !isEnterprise,
           planName != nil,
           let promotionDeadline = QuotaDateParser.parse("2026-12-09T08:00:00Z"),
           now < promotionDeadline {
            return "SWE-2.1 促销期内对自助套餐免费，不计入套餐额度"
        }
        return nil
    }

    private static func explicitFreeModel(in root: [String: Any]) -> String? {
        QuotaProviderSupport.firstObject(in: root, maximumDepth: 6) { object in
            QuotaJSON.bool(object["free"] ?? object["isFree"] ?? object["unlimited"] ?? object["isUnlimited"] ?? object["freeUnlimited"]) == true
                && QuotaJSON.firstString(in: object, keys: ["model", "modelName", "name", "id", "selected_model", "selectedModel"]) != nil
        }.flatMap {
            QuotaJSON.firstString(in: $0, keys: ["model", "modelName", "name", "id", "selected_model", "selectedModel"])
        }
    }

    private func snapshot(
        for parsed: DevinParsedUsage,
        prefix: String?,
        secrets: [String] = [],
        updatedAt: Date
    ) -> AgentQuotaSnapshot {
        var notes = parsed.notes
        if let planName = parsed.planName {
            notes.insert("套餐：\(planName)", at: 0)
        }
        let note = notes.isEmpty ? nil : notes.joined(separator: " · ")
        if let result = QuotaProviderSupport.snapshot(
            for: self,
            windows: parsed.windows,
            now: now(),
            prefix: prefix,
            note: note,
            secrets: secrets,
            updatedAt: updatedAt
        ) {
            return result
        }

        var parts: [String] = []
        if let prefix { parts.append(prefix) }
        parts.append(contentsOf: notes.isEmpty ? ["Devin 暂未返回可用额度百分比"] : notes)
        let summary = QuotaSecretRedactor.redact(parts.joined(separator: " · "), secrets: secrets)
        return snapshot(status: .ok, remainingPercent: nil, summary: summary, updatedAt: updatedAt)
    }

    private var devinDirectoryPath: String {
        rootDirectoryPath ?? joinPath(fileSystem.homeDirectoryPath, ".devin")
    }

    private var configDirectoryPath: String {
        joinPath(fileSystem.homeDirectoryPath, ".config/devin")
    }

    private var candidateRootDirectories: [String] {
        [devinDirectoryPath, configDirectoryPath]
    }

    private var credentialCandidatePaths: [String] {
        candidateRootDirectories.flatMap {
            QuotaProviderSupport.paths(root: $0, components: ["auth.json", "credentials.json", "config.json"])
        }
    }

    private var cacheCandidatePaths: [String] {
        QuotaProviderSupport.prefixedPaths(
            override: quotaCachePath,
            roots: candidateRootDirectories,
            components: ["quota.json", "usage.json", "account.json"]
        )
    }

    private func loadCredentials() -> QuotaCredentials? {
        QuotaProviderSupport.credential(
            fileSystem: fileSystem,
            paths: credentialCandidatePaths,
            accessTokenKeys: ["access_token", "accessToken", "api_key", "apiKey", "token", "service_key", "serviceKey"],
            refreshTokenKeys: [],
            expiryKeys: ["expires_at", "expiresAt", "expiry"]
        )
    }
}
