import Foundation
import XCTest

@testable import DeckBarCore

final class AntigravityQuotaProviderTests: XCTestCase {
    private let token = "google-oauth-secret-token"
    private let cachePath = "/home/tester/.gemini/quota_cache.json"
    private let credentialsPath = "/home/tester/.gemini/oauth_creds.json"

    func testCacheUsesMostConstrainedModelGroup() async {
        let fs = FakeQuotaFileSystem(files: [
            cachePath: cacheText(groups: [
                ("gemini-pro", 0.82),
                ("claude-and-gpt", 0.18)
            ])
        ])
        let snapshot = await AntigravityQuotaProvider(fileSystem: fs, now: { TestClock.now }).fetchQuota()

        XCTAssertEqual(snapshot.status, .warning)
        XCTAssertEqual(snapshot.remainingPercent ?? -1, 18, accuracy: 0.001)
        XCTAssertTrue(snapshot.usageSummary.contains("本地缓存"))
        XCTAssertTrue(snapshot.usageSummary.contains("claude-and-gpt"))
    }

    func testFullQuotaBucketWithoutRemainingAmountStillParsesAsFull() async {
        let fs = FakeQuotaFileSystem(files: [
            cachePath: cacheText(groups: [("gemini-pro", 1.0)])
        ])
        let snapshot = await AntigravityQuotaProvider(fileSystem: fs, now: { TestClock.now }).fetchQuota()

        XCTAssertEqual(snapshot.status, .ok)
        XCTAssertEqual(snapshot.remainingPercent ?? -1, 100, accuracy: 0.001)
    }

    func testAgentTankStyleUsageModelsAreParsed() async {
        let json = """
            {
              "usage": {
                "models": [
                  {"model":"Gemini · Five Hour Limit Remaining","usageLeft":90.3,"resetsAt":"\(iso8601String(TestClock.date(secondsFromNow: 3600)))"},
                  {"model":"Claude and GPT · Weekly Limit Remaining","usageLeft":12.5,"resetsAt":"\(iso8601String(TestClock.date(secondsFromNow: 86400)))"}
                ]
              }
            }
            """
        let fs = FakeQuotaFileSystem(files: [cachePath: json])
        let snapshot = await AntigravityQuotaProvider(fileSystem: fs, now: { TestClock.now }).fetchQuota()

        XCTAssertEqual(snapshot.status, .warning)
        XCTAssertEqual(snapshot.remainingPercent ?? -1, 12.5, accuracy: 0.001)
        XCTAssertTrue(snapshot.usageSummary.contains("Claude and GPT"))
    }

    func testContextWindowPercentOutsideQuotaSectionIsNotMisreadAsAccountQuota() async {
        let json = """
            {"contextWindow":{"remaining_percent":3},"session":{"percentUsed":90}}
            """
        let fs = FakeQuotaFileSystem(files: [cachePath: json])
        let snapshot = await AntigravityQuotaProvider(fileSystem: fs, now: { TestClock.now }).fetchQuota()
        XCTAssertNil(snapshot.remainingPercent)
        XCTAssertTrue(snapshot.status == .signedOut || snapshot.status == .unavailable)
    }

    func testCorruptCacheDoesNotBlockLiveQuery() async {
        let fs = FakeQuotaFileSystem(files: [
            cachePath: "{ broken json",
            credentialsPath: credentialText()
        ])
        let http = MockQuotaHTTPClient(
            result: .success(
                QuotaHTTPResponse(
                    statusCode: 200,
                    data: jsonData(["buckets": [["modelId": "gemini-pro", "remainingFraction": 0.44]]])
                )))
        let snapshot = await AntigravityQuotaProvider(fileSystem: fs, httpClient: http, now: { TestClock.now })
            .fetchQuota()
        XCTAssertEqual(snapshot.status, .ok)
        XCTAssertEqual(snapshot.remainingPercent ?? -1, 44, accuracy: 0.001)
    }

    func testMalformedCacheReturnsUnavailableInsteadOfFabricatingQuota() async {
        let fs = FakeQuotaFileSystem(files: [cachePath: "{ broken json"])
        let snapshot = await AntigravityQuotaProvider(fileSystem: fs, now: { TestClock.now }).fetchQuota()
        XCTAssertNil(snapshot.remainingPercent)
        XCTAssertTrue(snapshot.status == .signedOut || snapshot.status == .unavailable)
    }

    func testNoCacheAndNoCredentialsReturnsSignedOut() async {
        let fs = FakeQuotaFileSystem(files: [
            "/home/tester/.gemini/settings.json": "{}"
        ])
        let snapshot = await AntigravityQuotaProvider(fileSystem: fs, now: { TestClock.now }).fetchQuota()
        XCTAssertEqual(snapshot.status, .signedOut)
    }

    func testLiveQuotaResponseParsesBuckets() async {
        let response = QuotaHTTPResponse(
            statusCode: 200,
            data: jsonData([
                "buckets": [
                    [
                        "modelId": "gemini-pro",
                        "remainingFraction": 0.44,
                        "resetTime": iso8601String(TestClock.date(secondsFromNow: 7200))
                    ]
                ]
            ])
        )
        let http = MockQuotaHTTPClient(result: .success(response))
        let provider = AntigravityQuotaProvider(
            fileSystem: credentialFileSystem(), httpClient: http, now: { TestClock.now })

        let snapshot = await provider.fetchQuota()

        XCTAssertEqual(snapshot.status, .ok)
        XCTAssertEqual(snapshot.remainingPercent ?? -1, 44, accuracy: 0.001)
    }

    func testExpiredAccessTokenWithRefreshTokenReturnsUnavailable() async {
        let fs = credentialFileSystem(expiresAt: TestClock.now.addingTimeInterval(-60), includeRefreshToken: true)
        let snapshot = await AntigravityQuotaProvider(fileSystem: fs, now: { TestClock.now }).fetchQuota()
        XCTAssertEqual(snapshot.status, .unavailable)
        XCTAssertTrue(snapshot.usageSummary.contains("访问令牌已过期"))
    }

    func testExpiredAccessTokenWithoutRefreshTokenReturnsSignedOut() async {
        let fs = credentialFileSystem(expiresAt: TestClock.now.addingTimeInterval(-60), includeRefreshToken: false)
        let snapshot = await AntigravityQuotaProvider(fileSystem: fs, now: { TestClock.now }).fetchQuota()
        XCTAssertEqual(snapshot.status, .signedOut)
    }

    func testBadLiveJSONReturnsUnavailable() async {
        let http = MockQuotaHTTPClient(result: .success(QuotaHTTPResponse(statusCode: 200, data: Data("bad".utf8))))
        let snapshot = await AntigravityQuotaProvider(
            fileSystem: credentialFileSystem(), httpClient: http, now: { TestClock.now }
        ).fetchQuota()
        XCTAssertEqual(snapshot.status, .unavailable)
    }

    func testNetworkTimeoutReturnsUnavailable() async {
        let http = MockQuotaHTTPClient(result: .failure(.timeout))
        let snapshot = await AntigravityQuotaProvider(
            fileSystem: credentialFileSystem(), httpClient: http, now: { TestClock.now }
        ).fetchQuota()
        XCTAssertEqual(snapshot.status, .unavailable)
        XCTAssertTrue(snapshot.usageSummary.contains("超时"))
    }

    func testLiveRequestIsReadOnlyPostAndDoesNotLeakToken() async {
        let response = QuotaHTTPResponse(
            statusCode: 200,
            data: jsonData([
                "buckets": [["modelId": "gemini-pro", "remainingFraction": 0.7]]
            ])
        )
        let http = MockQuotaHTTPClient(result: .success(response))
        let snapshot = await AntigravityQuotaProvider(
            fileSystem: credentialFileSystem(), httpClient: http, now: { TestClock.now }
        ).fetchQuota()
        let requests = await http.requests()

        XCTAssertEqual(requests.first?.method, .post)
        XCTAssertEqual(requests.first?.headers["Authorization"], "Bearer \(token)")
        XCTAssertFalse(snapshot.usageSummary.contains(token))
    }

    private func cacheText(groups: [(String, Double)]) -> String {
        let reset = iso8601String(TestClock.date(secondsFromNow: 3600))
        let buckets = groups.map { model, fraction in
            "{\"modelId\":\"\(model)\",\"remainingFraction\":\(fraction),\"resetTime\":\"\(reset)\"}"
        }.joined(separator: ",")
        return "{\"buckets\":[\(buckets)]}"
    }

    private func credentialText() -> String {
        let expiry = Int(TestClock.date(secondsFromNow: 3600).timeIntervalSince1970 * 1000)
        return "{\"access_token\":\"\(token)\",\"refresh_token\":\"refresh-secret\",\"expiry_date\":\(expiry)}"
    }

    private func credentialFileSystem(expiresAt: Date? = nil, includeRefreshToken: Bool = true) -> FakeQuotaFileSystem {
        let expiry = Int((expiresAt ?? TestClock.now.addingTimeInterval(3600)).timeIntervalSince1970 * 1000)
        let refresh = includeRefreshToken ? ",\"refresh_token\":\"refresh-secret\"" : ""
        return FakeQuotaFileSystem(files: [
            credentialsPath: "{\"access_token\":\"\(token)\"\(refresh),\"expiry_date\":\(expiry)}"
        ])
    }
}
