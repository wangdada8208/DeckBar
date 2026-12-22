import Foundation

struct QuotaCredentials: Sendable {
    let accessToken: String
    let expiresAt: Date?
    var secrets: [String]
    var accountID: String?
    var refreshTokenPresent = false

    func isExpired(now: Date) -> Bool {
        expiresAt.map { $0 <= now } ?? false
    }
}

struct QuotaCacheScan<Payload> {
    var payload: Payload?
    var observedAt: Date?
    var sawUnreadable = false
    var corruptCacheDiagnostic: String { payload == nil && sawUnreadable ? QuotaProviderSupport.corruptCacheDiagnostic : "" }
}

enum QuotaProviderSupport {
    static let localCachePrefix = "本地缓存"
    static let corruptCacheDiagnostic = "，且本地额度缓存损坏"

    static func isInstalled(fileSystem: any QuotaFileSystem, directories: [String], files: [String]) -> Bool {
        directories.contains { fileSystem.directoryExists(atPath: $0) } || files.contains { fileSystem.fileExists(atPath: $0) }
    }

    /// Shared fetch guards: not-installed / no-credentials / expired-credentials.
    static func guardSnapshot(
        for provider: any AgentQuotaProvider,
        credentials: QuotaCredentials?,
        now: Date
    ) -> AgentQuotaSnapshot? {
        if credentials == nil {
            return provider.snapshot(status: .signedOut, summary: "未找到 \(provider.displayName) 登录凭证，请先登录", updatedAt: now)
        }
        if credentials!.isExpired(now: now) {
            return provider.snapshot(status: .signedOut, summary: "\(provider.displayName) 登录凭证已过期，请重新登录", updatedAt: now)
        }
        return nil
    }

    static func unavailableSnapshot(for provider: any AgentQuotaProvider, now: Date) -> AgentQuotaSnapshot {
        provider.snapshot(status: .unavailable, summary: "未检测到 \(provider.displayName) 本地安装", updatedAt: now)
    }

    static func credential(
        fileSystem: any QuotaFileSystem,
        paths: [String],
        containerKeys: [String] = [],
        accessTokenKeys: [String],
        refreshTokenKeys: [String] = ["refresh_token", "refreshToken"],
        expiryKeys: [String] = ["expires_at", "expiresAt", "expiry", "expires"],
        enrich: ((inout QuotaCredentials, [String: Any]) -> Void)? = nil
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
            var credentials = QuotaCredentials(
                accessToken: token,
                expiresAt: expiry,
                secrets: secrets,
                refreshTokenPresent: refreshToken != nil
            )
            enrich?(&credentials, container)
            return credentials
        }
        return nil
    }

    static func scanCaches<Payload>(fileSystem: any QuotaFileSystem, paths: [String], parse: (Data) -> Payload?) -> QuotaCacheScan<Payload> {
        var scan = QuotaCacheScan<Payload>()
        for path in paths where fileSystem.fileExists(atPath: path) {
            guard let data = fileSystem.readFile(atPath: path, maxBytes: 512 * 1024), let payload = parse(data) else {
                scan.sawUnreadable = true
                continue
            }
            return QuotaCacheScan(payload: payload, observedAt: fileSystem.modificationDate(atPath: path), sawUnreadable: scan.sawUnreadable)
        }
        return scan
    }

    static func localCacheSnapshot(for provider: any AgentQuotaProvider, scan: QuotaCacheScan<[AgentQuotaWindow]>, now: Date) -> AgentQuotaSnapshot? {
        scan.payload.flatMap { snapshot(for: provider, windows: $0, now: now, prefix: localCachePrefix, updatedAt: scan.observedAt ?? now) }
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

    /// Terminal online snapshot for providers without a local fallback (Claude/Antigravity/Devin):
    /// maps status codes via `responseProblem`, parses 2xx windows, appends a diagnostic suffix.
    static func onlineSnapshot(
        for provider: any AgentQuotaProvider,
        result: Result<QuotaHTTPResponse, QuotaHTTPFailure>,
        now: Date,
        secrets: [String] = [],
        rateLimitedSummary: String? = nil,
        suffix: String = "",
        parseWindows: (Data) -> [AgentQuotaWindow],
        makeSnapshot: ((Data, [AgentQuotaWindow]) -> AgentQuotaSnapshot?)? = nil
    ) -> AgentQuotaSnapshot {
        switch result {
        case let .failure(error):
            let summary = failureSummary(error, providerName: provider.displayName) + suffix
            return provider.snapshot(status: .unavailable, summary: summary, updatedAt: now)
        case let .success(response):
            if let problem = responseProblem(statusCode: response.statusCode, providerName: provider.displayName, rateLimitedSummary: rateLimitedSummary) {
                return provider.snapshot(status: problem.status, summary: problem.summary + suffix, updatedAt: now)
            }
            let windows = parseWindows(response.data)
            if let custom = makeSnapshot?(response.data, windows) {
                return custom
            }
            if let live = snapshot(for: provider, windows: windows, now: now, secrets: secrets, updatedAt: now) {
                return live
            }
            return provider.snapshot(status: .unavailable, summary: "\(provider.displayName) 用量接口返回格式无法识别" + suffix, updatedAt: now)
        }
    }

    static func fetchOnlineOrFallback(
        for provider: any AgentQuotaProvider, httpClient: any QuotaHTTPClient, request: QuotaHTTPRequest,
        secrets: [String], now: @Sendable () -> Date, parseWindows: @Sendable (Data) -> [AgentQuotaWindow]
    ) async -> (snapshot: AgentQuotaSnapshot?, problem: String?) {
        let result = await httpClient.send(request)
        if case .success(let response) = result, response.statusCode == 401 {
            return (provider.snapshot(status: .signedOut, summary: "\(provider.displayName) 登录状态已过期，请重新登录", updatedAt: now()), nil)
        }
        let online = onlineProblem(result: result, providerName: provider.displayName, parseWindows: parseWindows)
        if let live = snapshot(for: provider, windows: online.windows, now: now(), secrets: secrets, updatedAt: now()) { return (live, nil) }
        return (nil, online.problem)
    }

    /// Shared online-response handling for providers with a local fallback:
    /// 2xx parses windows (nil parse = format problem), 401 is terminal signedOut,
    /// 403/429/other become a fallback problem string, transport failure uses `failureSummary`.
    static func onlineProblem(
        result: Result<QuotaHTTPResponse, QuotaHTTPFailure>,
        providerName: String,
        parseWindows: (Data) -> [AgentQuotaWindow]
    ) -> (windows: [AgentQuotaWindow], problem: String?) {
        switch result {
        case let .success(response):
            if let problem = responseProblem(
                statusCode: response.statusCode,
                providerName: providerName,
                rateLimitedSummary: "\(providerName) 用量接口暂时限流"
            ) {
                return ([], problem.summary)
            }
            let windows = parseWindows(response.data)
            return windows.isEmpty ? ([], "\(providerName) 用量接口返回格式无法识别") : (windows, nil)
        case let .failure(error):
            return ([], failureSummary(error, providerName: providerName, timeoutSuffix: ""))
        }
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

    static func findFirstString(in value: Any, keys: [String], maximumDepth: Int = 5) -> String? {
        var found: String?
        walkObjects(in: value, maximumDepth: maximumDepth) { object, _, _, _ in
            if found == nil { found = QuotaJSON.firstString(in: object, keys: keys) }
        }
        return found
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
        labelKeys: [String] = ["label", "title", "name", "type"],
        usedFirst: Bool = false
    ) -> AgentQuotaWindow? {
        let direct = QuotaJSON.firstNumber(in: object, keys: directKeys)
        let fraction = QuotaJSON.firstNumber(in: object, keys: fractionKeys)
        let used = QuotaJSON.firstNumber(in: object, keys: usedPercentKeys)
        let remainingPercent: Double?
        if usedFirst, let used {
            remainingPercent = 100 - clampPercent(used)
        } else if let direct {
            remainingPercent = clampPercent(direct)
        } else if let fraction {
            remainingPercent = fraction <= 1 ? clampPercent(fraction * 100) : clampPercent(fraction)
        } else if let used {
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
        body: ([String: Any]) -> Void
    ) {
        walkObjects(in: value, maximumDepth: maximumDepth, skippedKeys: skippedKeys) { object, _, _, _ in body(object) }
    }

    static func firstObject(
        in value: Any,
        maximumDepth: Int,
        matching predicate: ([String: Any]) -> Bool
    ) -> [String: Any]? {
        var found: [String: Any]?
        walkObjects(in: value, maximumDepth: maximumDepth) { object, _, _, _ in
            if found == nil, predicate(object) { found = object }
        }
        return found
    }

    /// Depth-limited walker carrying a parent key hint and an inherited reset date;
    /// shared by the Antigravity/Cursor recursive collectors.
    static func walkObjects(
        in value: Any,
        maximumDepth: Int,
        depth: Int = 0,
        keyHint: String? = nil,
        inheritedReset: Date? = nil,
        childReset: (Date?) -> Date? = { $0 },
        childContext: (Bool, String?) -> Bool = { context, _ in context },
        context: Bool = false,
        skippedKeys: Set<String> = [],
        body: (_ object: [String: Any], _ keyHint: String?, _ inheritedReset: Date?, _ context: Bool) -> Void
    ) {
        guard depth <= maximumDepth else { return }
        if let object = QuotaJSON.dictionary(value) {
            body(object, keyHint, inheritedReset, context)
            for (key, nested) in object where !skippedKeys.contains(key) {
                walkObjects(
                    in: nested, maximumDepth: maximumDepth, depth: depth + 1,
                    keyHint: key, inheritedReset: childReset(inheritedReset),
                    childReset: childReset, childContext: childContext,
                    context: childContext(context, key), skippedKeys: skippedKeys, body: body
                )
            }
        } else if let array = QuotaJSON.array(value) {
            for nested in array {
                walkObjects(
                    in: nested, maximumDepth: maximumDepth, depth: depth + 1,
                    keyHint: keyHint, inheritedReset: inheritedReset,
                    childReset: childReset, childContext: childContext,
                    context: context, skippedKeys: skippedKeys, body: body
                )
            }
        }
    }

    static func paths(root: String, components: [String]) -> [String] {
        components.map { joinPath(root, $0) }
    }

    static func prefixedPaths(override: String?, roots: [String], components: [String]) -> [String] {
        (override.map { [$0] } ?? []) + roots.flatMap { paths(root: $0, components: components) }
    }
}
