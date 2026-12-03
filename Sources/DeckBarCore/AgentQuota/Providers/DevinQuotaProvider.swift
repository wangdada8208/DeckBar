import Foundation

private struct DevinCredentials: Sendable {
    let accessToken: String
    let expiresAt: Date?
    let secrets: [String]

    func isExpired(now: Date) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= now
    }
}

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
        let method: QuotaHTTPMethod = usesCodeiumServiceKey ? .post : .get
        var headers = [
            "Accept": "application/json",
            "Content-Type": "application/json"
        ]
        var body: Data?
        if usesCodeiumServiceKey {
            body = try? JSONSerialization.data(withJSONObject: ["service_key": credentials.accessToken])
        } else {
            headers["Authorization"] = "Bearer \(credentials.accessToken)"
        }

        let request = QuotaHTTPRequest(
            url: usageEndpoint,
            method: method,
            headers: headers,
            body: body,
            timeout: 8
        )

        switch await httpClient.send(request) {
        case let .success(response):
            if response.statusCode == 401 {
                return snapshot(status: .signedOut, summary: "Devin 登录状态已过期，请重新登录", updatedAt: now())
            }
            if response.statusCode == 403 {
                return snapshot(status: .unavailable, summary: "当前 Devin 账号无权访问用量接口", updatedAt: now())
            }
            guard (200..<300).contains(response.statusCode) else {
                return snapshot(status: .unavailable, summary: "Devin 用量接口暂时不可用（HTTP \(response.statusCode)）", updatedAt: now())
            }
            guard let parsed = Self.parseUsage(from: response.data, now: now()), parsed.hasUsableData else {
                return snapshot(status: .unavailable, summary: "Devin 用量接口返回格式无法识别", updatedAt: now())
            }
            return snapshot(for: parsed, prefix: nil, secrets: credentials.secrets, updatedAt: now())
        case let .failure(error):
            return snapshot(status: .unavailable, summary: failureSummary(error), updatedAt: now())
        }
    }

    static func parseUsage(from data: Data, now: Date) -> DevinParsedUsage? {
        guard let root = QuotaJSON.object(from: data) else { return nil }
        var windows: [AgentQuotaWindow] = []
        var notes: [String] = []
        var unlimited = false

        let planName = findFirstString(in: root, keys: ["plan", "planName", "plan_name", "plan_type", "tier", "subscriptionPlan"], depth: 0)

        appendNamedPercentageWindows(from: root, into: &windows)
        appendACUWindows(from: root, into: &windows)
        appendCreditBalanceWindow(from: root, into: &windows)
        collectGenericWindows(from: root, depth: 0, into: &windows)

        if QuotaJSON.bool(root["unlimited"] ?? root["isUnlimited"] ?? root["quota_unlimited"]) == true {
            unlimited = true
            notes.append("当前套餐不限量")
        }

        if let freeModelNote = detectFreeModelNote(in: root, planName: planName, now: now) {
            notes.append(freeModelNote)
        }

        var uniqueWindows: [AgentQuotaWindow] = []
        for window in windows where !uniqueWindows.contains(window) {
            uniqueWindows.append(window)
        }
        var uniqueNotes: [String] = []
        for note in notes where !note.isEmpty && !uniqueNotes.contains(note) {
            uniqueNotes.append(note)
        }

        return DevinParsedUsage(
            windows: uniqueWindows,
            notes: uniqueNotes,
            planName: planName,
            unlimited: unlimited
        )
    }

    private static func appendNamedPercentageWindows(from root: [String: Any], into windows: inout [AgentQuotaWindow]) {
        let containers: [[String: Any]?] = [
            root,
            QuotaJSON.dictionary(root["quota"]),
            QuotaJSON.dictionary(root["quotas"]),
            QuotaJSON.dictionary(root["usage"]),
            QuotaJSON.dictionary(root["account"])
        ]
        let names: [(key: String, label: String)] = [
            ("daily", "每日额度"),
            ("daily_quota", "每日额度"),
            ("dailyQuota", "每日额度"),
            ("weekly", "每周额度"),
            ("weekly_quota", "每周额度"),
            ("weeklyQuota", "每周额度")
        ]

        for container in containers {
            guard let container else { continue }
            for name in names {
                if let object = QuotaJSON.dictionary(container[name.key]),
                   let window = percentageWindow(from: object, fallbackLabel: name.label) {
                    windows.append(window)
                }
            }
        }
    }

    private static func appendACUWindows(from root: [String: Any], into windows: inout [AgentQuotaWindow]) {
        let candidateObjects: [[String: Any]?] = [
            QuotaJSON.dictionary(root["acu"]),
            QuotaJSON.dictionary(root["acu_usage"]),
            QuotaJSON.dictionary(root["acuUsage"]),
            QuotaJSON.dictionary(QuotaJSON.value(atPath: ["usage", "acu"], in: root)),
            QuotaJSON.dictionary(QuotaJSON.value(atPath: ["account", "acu"], in: root))
        ]

        for object in candidateObjects {
            guard let object else { continue }
            if QuotaJSON.bool(object["unlimited"] ?? object["isUnlimited"]) == true {
                continue
            }
            if let direct = percentageWindow(from: object, fallbackLabel: "ACU 余额") {
                windows.append(direct)
                continue
            }

            let used = QuotaJSON.firstNumber(in: object, keys: ["used_acus", "usedAcus", "acuUsed", "billed_acus", "used", "consumed"])
            let remaining = QuotaJSON.firstNumber(in: object, keys: ["remaining_acus", "remainingAcus", "acuRemaining", "remaining"])
            let limit = QuotaJSON.firstNumber(in: object, keys: ["acu_limit", "acuLimit", "quota_acus", "quotaAcus", "allowance", "limit"])

            let remainingPercent: Double?
            if let limit, limit > 0, let used {
                remainingPercent = clampPercent((limit - used) / limit * 100)
            } else if let limit, limit > 0, let remaining {
                remainingPercent = clampPercent(remaining / limit * 100)
            } else {
                remainingPercent = nil
            }
            guard let remainingPercent else { continue }

            let resetsAt = QuotaDateParser.parse(object["resets_at"] ?? object["reset_at"] ?? object["resetsAt"] ?? object["resetAt"])
            windows.append(AgentQuotaWindow(label: "ACU 余额", remainingPercent: remainingPercent, resetsAt: resetsAt))
        }
    }

    private static func appendCreditBalanceWindow(from root: [String: Any], into windows: inout [AgentQuotaWindow]) {
        guard let available = QuotaJSON.firstNumber(in: root, keys: ["addOnCreditsAvailable", "add_on_credits_available"]),
              let used = QuotaJSON.firstNumber(in: root, keys: ["addOnCreditsUsed", "add_on_credits_used"]) else {
            return
        }
        let total = available + used
        guard total > 0 else { return }
        let resetsAt = QuotaDateParser.parse(root["billingCycleEnd"] ?? root["billing_cycle_end"] ?? root["resetAt"])
        windows.append(
            AgentQuotaWindow(
                label: "附加额度余额",
                remainingPercent: clampPercent(available / total * 100),
                resetsAt: resetsAt
            )
        )
    }

    private static func collectGenericWindows(from value: Any, depth: Int, into windows: inout [AgentQuotaWindow]) {
        guard depth <= 6 else { return }
        if let object = QuotaJSON.dictionary(value) {
            if let window = percentageWindow(from: object, fallbackLabel: "账号额度") {
                windows.append(window)
            }
            let namedWindowKeys: Set<String> = ["acu", "acu_usage", "acuUsage", "daily", "daily_quota", "dailyQuota", "weekly", "weekly_quota", "weeklyQuota"]
            for (key, nested) in object where !namedWindowKeys.contains(key) {
                collectGenericWindows(from: nested, depth: depth + 1, into: &windows)
            }
        } else if let array = QuotaJSON.array(value) {
            for nested in array {
                collectGenericWindows(from: nested, depth: depth + 1, into: &windows)
            }
        }
    }

    private static func percentageWindow(from object: [String: Any], fallbackLabel: String) -> AgentQuotaWindow? {
        let remainingPercent: Double?
        if let direct = QuotaJSON.firstNumber(
            in: object,
            keys: ["remaining_percent", "remainingPercent", "quota_remaining_percent", "quotaRemainingPercent"]
        ) {
            remainingPercent = clampPercent(direct)
        } else if let fraction = QuotaJSON.firstNumber(in: object, keys: ["remaining_fraction", "remainingFraction"]) {
            remainingPercent = fraction <= 1 ? clampPercent(fraction * 100) : clampPercent(fraction)
        } else if let used = QuotaJSON.firstNumber(in: object, keys: ["used_percent", "usedPercent", "percentUsed", "utilization"]) {
            remainingPercent = 100 - clampPercent(used)
        } else {
            remainingPercent = nil
        }
        guard let remainingPercent else { return nil }

        let label = QuotaJSON.firstString(in: object, keys: ["label", "title", "name", "type"]) ?? fallbackLabel
        let resetsAt = QuotaDateParser.parse(
            object["resets_at"] ?? object["reset_at"] ?? object["resetsAt"] ?? object["resetAt"] ?? object["resetTime"]
        )
        return AgentQuotaWindow(label: label, remainingPercent: remainingPercent, resetsAt: resetsAt)
    }

    private static func findFirstString(in value: Any, keys: [String], depth: Int) -> String? {
        guard depth <= 5 else { return nil }
        if let object = QuotaJSON.dictionary(value) {
            for key in keys {
                if let result = QuotaJSON.string(object[key]) { return result }
            }
            for nested in object.values {
                if let result = findFirstString(in: nested, keys: keys, depth: depth + 1) {
                    return result
                }
            }
        } else if let array = QuotaJSON.array(value) {
            for nested in array {
                if let result = findFirstString(in: nested, keys: keys, depth: depth + 1) {
                    return result
                }
            }
        }
        return nil
    }

    private static func detectFreeModelNote(in root: [String: Any], planName: String?, now: Date) -> String? {
        if let explicit = explicitFreeModel(in: root, depth: 0) {
            return "\(explicit) 当前为免费模型，不计入套餐额度"
        }

        guard let model = findFirstString(in: root, keys: ["selected_model", "selectedModel", "default_model", "defaultModel", "model", "modelName"], depth: 0),
              model.localizedCaseInsensitiveContains("swe-2.1") else {
            return nil
        }

        if let freeUntilText = findFirstString(in: root, keys: ["free_until", "freeUntil", "freeThrough"], depth: 0),
           let freeUntil = QuotaDateParser.parse(freeUntilText),
           freeUntil > now {
            return "SWE-2.1 促销期内不计入套餐额度"
        }

        let isEnterprise = planName?.localizedCaseInsensitiveContains("enterprise") == true
            || planName?.localizedCaseInsensitiveContains("acu") == true
        let promotionDeadline = QuotaDateParser.parse("2026-12-09T08:00:00Z")
        if !isEnterprise,
           planName != nil,
           let promotionDeadline,
           now < promotionDeadline {
            return "SWE-2.1 促销期内对自助套餐免费，不计入套餐额度"
        }
        return nil
    }

    private static func explicitFreeModel(in value: Any, depth: Int) -> String? {
        guard depth <= 6 else { return nil }
        if let object = QuotaJSON.dictionary(value) {
            let model = QuotaJSON.firstString(in: object, keys: ["model", "modelName", "name", "id", "selected_model", "selectedModel"])
            let markedFree = QuotaJSON.bool(
                object["free"] ?? object["isFree"] ?? object["unlimited"] ?? object["isUnlimited"] ?? object["freeUnlimited"]
            ) == true
            if markedFree, let model {
                return model
            }
            for nested in object.values {
                if let result = explicitFreeModel(in: nested, depth: depth + 1) {
                    return result
                }
            }
        } else if let array = QuotaJSON.array(value) {
            for nested in array {
                if let result = explicitFreeModel(in: nested, depth: depth + 1) {
                    return result
                }
            }
        }
        return nil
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

        if let window = AgentQuotaWindow.mostConstrained(parsed.windows) {
            let status = QuotaStatusPolicy.status(forRemainingPercent: window.remainingPercent)
            let summary = QuotaSecretRedactor.redact(
                QuotaFormatting.summary(for: window, now: now(), prefix: prefix, note: note),
                secrets: secrets
            )
            return snapshot(
                status: status,
                remainingPercent: window.remainingPercent,
                summary: summary,
                resetsAt: window.resetsAt,
                updatedAt: updatedAt,
                windows: AgentQuotaWindow.redacting(parsed.windows, secrets: secrets)
            )
        }

        var parts: [String] = []
        if let prefix { parts.append(prefix) }
        if !notes.isEmpty {
            parts.append(contentsOf: notes)
        } else {
            parts.append("Devin 暂未返回可用额度百分比")
        }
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
        [
            joinPath(devinDirectoryPath, "auth.json"),
            joinPath(devinDirectoryPath, "credentials.json"),
            joinPath(devinDirectoryPath, "config.json"),
            joinPath(configDirectoryPath, "auth.json"),
            joinPath(configDirectoryPath, "credentials.json"),
            joinPath(configDirectoryPath, "config.json")
        ]
    }

    private var cacheCandidatePaths: [String] {
        var paths: [String] = []
        if let quotaCachePath { paths.append(quotaCachePath) }
        paths.append(contentsOf: [
            joinPath(devinDirectoryPath, "quota.json"),
            joinPath(devinDirectoryPath, "usage.json"),
            joinPath(devinDirectoryPath, "account.json"),
            joinPath(configDirectoryPath, "quota.json"),
            joinPath(configDirectoryPath, "usage.json"),
            joinPath(configDirectoryPath, "account.json")
        ])
        return paths
    }

    private func loadCredentials() -> DevinCredentials? {
        for path in credentialCandidatePaths {
            guard let text = fileSystem.readText(atPath: path, maxBytes: 128 * 1024),
                  let root = QuotaJSON.object(from: text) else {
                continue
            }
            guard let token = QuotaJSON.firstString(
                in: root,
                keys: ["access_token", "accessToken", "api_key", "apiKey", "token", "service_key", "serviceKey"]
            ) else {
                continue
            }
            let expiresAt = QuotaDateParser.parse(root["expires_at"] ?? root["expiresAt"] ?? root["expiry"])
                ?? QuotaJWTParser.expirationDate(for: token)
            return DevinCredentials(accessToken: token, expiresAt: expiresAt, secrets: [token])
        }
        return nil
    }

    private func failureSummary(_ error: QuotaHTTPFailure) -> String {
        switch error {
        case .timeout:
            return "Devin 用量查询超时，请稍后刷新"
        case .unreachable:
            return "网络不可达，暂时无法查询 Devin 额度"
        case .cancelled:
            return "Devin 用量查询已取消"
        case .invalidURL, .invalidResponse, .transportFailure:
            return "Devin 用量接口暂时不可用"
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
