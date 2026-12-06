import Foundation

struct QuotaCredentials: Sendable {
    let accessToken: String
    let expiresAt: Date?
    let secrets: [String]
    var accountID: String?
    var refreshTokenPresent = false

    func isExpired(now: Date) -> Bool {
        expiresAt.map { $0 <= now } ?? false
    }
}

struct QuotaCacheScan {
    var windows: [AgentQuotaWindow]?
    var observedAt: Date?
    var sawUnreadable = false
}

enum QuotaProviderSupport {
    static func credential(
        fileSystem: any QuotaFileSystem,
        paths: [String],
        containerKeys: [String] = [],
        accessTokenKeys: [String],
        refreshTokenKeys: [String] = ["refresh_token", "refreshToken"],
        expiryKeys: [String] = ["expires_at", "expiresAt", "expiry", "expires"]
    ) -> QuotaCredentials? {
        for path in paths {
            guard let text = fileSystem.readText(atPath: path, maxBytes: 128 * 1024),
                  let root = QuotaJSON.object(from: text) else { continue }
            let container = containerKeys.lazy.compactMap { QuotaJSON.dictionary(root[$0]) }.first ?? root
            guard let token = QuotaJSON.firstString(in: container, keys: accessTokenKeys) else { continue }
            var secrets = [token]
            let refreshToken = QuotaJSON.firstString(in: container, keys: refreshTokenKeys)
            if let refreshToken { secrets.append(refreshToken) }
            let expiry = expiryKeys.lazy.compactMap { QuotaDateParser.parse(container[$0]) }.first
                ?? QuotaJWTParser.expirationDate(for: token)
            return QuotaCredentials(
                accessToken: token,
                expiresAt: expiry,
                secrets: secrets,
                refreshTokenPresent: refreshToken != nil
            )
        }
        return nil
    }

    static func scanWindowCaches(
        fileSystem: any QuotaFileSystem,
        paths: [String],
        parse: (Data) -> [AgentQuotaWindow]
    ) -> QuotaCacheScan {
        var scan = QuotaCacheScan()
        for path in paths where fileSystem.fileExists(atPath: path) {
            guard let data = fileSystem.readFile(atPath: path, maxBytes: 512 * 1024) else {
                scan.sawUnreadable = true
                continue
            }
            let windows = parse(data)
            if !windows.isEmpty {
                scan.windows = windows
                scan.observedAt = fileSystem.modificationDate(atPath: path)
                return scan
            }
            scan.sawUnreadable = true
        }
        return scan
    }

    static func snapshot(
        for provider: any AgentQuotaProvider,
        windows: [AgentQuotaWindow],
        now: Date,
        prefix: String? = nil,
        note: String? = nil,
        secrets: [String] = [],
        updatedAt: Date
    ) -> AgentQuotaSnapshot? {
        guard let window = AgentQuotaWindow.mostConstrained(windows) else { return nil }
        let status = QuotaStatusPolicy.status(forRemainingPercent: window.remainingPercent)
        let summary = QuotaSecretRedactor.redact(
            QuotaFormatting.summary(for: window, now: now, prefix: prefix, note: note),
            secrets: secrets
        )
        return provider.snapshot(
            status: status,
            remainingPercent: window.remainingPercent,
            summary: summary,
            resetsAt: window.resetsAt,
            updatedAt: updatedAt,
            windows: AgentQuotaWindow.redacting(windows, secrets: secrets)
        )
    }

    static func responseProblem(
        statusCode: Int,
        providerName: String,
        rateLimitedSummary: String? = nil
    ) -> (status: QuotaStatus, summary: String)? {
        if (200..<300).contains(statusCode) { return nil }
        if statusCode == 401 {
            return (.signedOut, "\(providerName) 登录状态已过期，请重新登录")
        }
        if statusCode == 403 {
            return (.unavailable, "当前 \(providerName) 账号无权访问用量接口")
        }
        if statusCode == 429, let rateLimitedSummary {
            return (.unavailable, rateLimitedSummary)
        }
        return (.unavailable, "\(providerName) 用量接口暂时不可用（HTTP \(statusCode)）")
    }

    static func failureSummary(_ error: QuotaHTTPFailure, providerName: String, timeoutSuffix: String = "，请稍后刷新") -> String {
        switch error {
        case .timeout:
            "\(providerName) 用量查询超时\(timeoutSuffix)"
        case .unreachable:
            "网络不可达，暂时无法查询 \(providerName) 额度"
        case .cancelled:
            "\(providerName) 用量查询已取消"
        case .invalidURL, .invalidResponse, .transportFailure:
            "\(providerName) 用量接口暂时不可用"
        }
    }

    static func deduplicated(_ windows: [AgentQuotaWindow]) -> [AgentQuotaWindow] {
        windows.reduce(into: []) { result, window in
            if !result.contains(window) { result.append(window) }
        }
    }

    static func findFirstString(in value: Any, keys: [String], depth: Int = 0, maximumDepth: Int = 5) -> String? {
        guard depth <= maximumDepth else { return nil }
        if let object = QuotaJSON.dictionary(value) {
            for key in keys {
                if let result = QuotaJSON.string(object[key]) { return result }
            }
            for nested in object.values {
                if let result = findFirstString(in: nested, keys: keys, depth: depth + 1, maximumDepth: maximumDepth) {
                    return result
                }
            }
        } else if let array = QuotaJSON.array(value) {
            for nested in array {
                if let result = findFirstString(in: nested, keys: keys, depth: depth + 1, maximumDepth: maximumDepth) {
                    return result
                }
            }
        }
        return nil
    }

    static func remainingPercent(used: Double?, remaining: Double?, limit: Double?) -> Double? {
        guard let limit, limit > 0 else { return nil }
        if let used { return clampPercent((limit - used) / limit * 100) }
        if let remaining { return clampPercent(remaining / limit * 100) }
        return nil
    }

    static func percentageWindow(
        from object: [String: Any],
        fallbackLabel: String,
        directKeys: [String] = ["remaining_percent", "remainingPercent", "quota_remaining_percent", "quotaRemainingPercent"],
        fractionKeys: [String] = ["remaining_fraction", "remainingFraction"],
        usedPercentKeys: [String] = ["used_percent", "usedPercent", "percentUsed", "utilization"],
        resetKeys: [String] = ["resets_at", "reset_at", "resetsAt", "resetAt", "resetTime"],
        labelKeys: [String] = ["label", "title", "name", "type"]
    ) -> AgentQuotaWindow? {
        let remainingPercent: Double?
        if let direct = QuotaJSON.firstNumber(in: object, keys: directKeys) {
            remainingPercent = clampPercent(direct)
        } else if let fraction = QuotaJSON.firstNumber(in: object, keys: fractionKeys) {
            remainingPercent = fraction <= 1 ? clampPercent(fraction * 100) : clampPercent(fraction)
        } else if let used = QuotaJSON.firstNumber(in: object, keys: usedPercentKeys) {
            remainingPercent = 100 - clampPercent(used)
        } else {
            remainingPercent = nil
        }
        guard let remainingPercent else { return nil }
        let resetsAt = resetKeys.lazy.compactMap { QuotaDateParser.parse(object[$0]) }.first
        let label = QuotaJSON.firstString(in: object, keys: labelKeys) ?? fallbackLabel
        return AgentQuotaWindow(label: label, remainingPercent: remainingPercent, resetsAt: resetsAt)
    }

    static func forEachObject(
        in value: Any,
        maximumDepth: Int,
        skippedKeys: Set<String> = [],
        depth: Int = 0,
        body: ([String: Any]) -> Void
    ) {
        guard depth <= maximumDepth else { return }
        if let object = QuotaJSON.dictionary(value) {
            body(object)
            for (key, nested) in object where !skippedKeys.contains(key) {
                forEachObject(in: nested, maximumDepth: maximumDepth, skippedKeys: skippedKeys, depth: depth + 1, body: body)
            }
        } else if let array = QuotaJSON.array(value) {
            for nested in array {
                forEachObject(in: nested, maximumDepth: maximumDepth, skippedKeys: skippedKeys, depth: depth + 1, body: body)
            }
        }
    }

    static func firstObject(
        in value: Any,
        maximumDepth: Int,
        depth: Int = 0,
        matching predicate: ([String: Any]) -> Bool
    ) -> [String: Any]? {
        guard depth <= maximumDepth else { return nil }
        if let object = QuotaJSON.dictionary(value) {
            if predicate(object) { return object }
            for nested in object.values {
                if let match = firstObject(in: nested, maximumDepth: maximumDepth, depth: depth + 1, matching: predicate) {
                    return match
                }
            }
        } else if let array = QuotaJSON.array(value) {
            for nested in array {
                if let match = firstObject(in: nested, maximumDepth: maximumDepth, depth: depth + 1, matching: predicate) {
                    return match
                }
            }
        }
        return nil
    }

    static func paths(root: String, components: [String]) -> [String] {
        components.map { joinPath(root, $0) }
    }

    static func prefixedPaths(override: String?, roots: [String], components: [String]) -> [String] {
        (override.map { [$0] } ?? []) + roots.flatMap { paths(root: $0, components: components) }
    }
}
