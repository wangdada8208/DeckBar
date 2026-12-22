import Foundation
import XCTest

@testable import DeckBarCore

final class ClaudeCodeQuotaProviderTests: XCTestCase, @unchecked Sendable {
    private let token = "sk-ant-oat01-test-secret-token"
    private let credentialsPath = "/home/tester/.claude/.credentials.json"

    func testValidUsageChoosesTighterWeeklyWindow() async {
        let response = jsonData([
            "five_hour": [
                "utilization": 25,
                "resets_at": iso8601String(TestClock.date(secondsFromNow: 2 * 3600))
            ],
            "seven_day_sonnet": [
                "utilization": 30,
                "resets_at": iso8601String(TestClock.date(secondsFromNow: 48 * 3600))
            ],
            "seven_day": [
                "utilization": 74,
                "resets_at": iso8601String(TestClock.date(secondsFromNow: 24 * 3600))
            ]
        ])
        let http = MockQuotaHTTPClient(result: .success(QuotaHTTPResponse(statusCode: 200, data: response)))
        let provider = makeProvider(http: http)

        let snapshot = await provider.fetchQuota()

        XCTAssertEqual(snapshot.status, .ok)
        XCTAssertEqual(snapshot.remainingPercent ?? -1, 26, accuracy: 0.001)
        XCTAssertTrue(snapshot.usageSummary.contains("周额度"))
        XCTAssertEqual(snapshot.resetsAt, TestClock.date(secondsFromNow: 24 * 3600))
        XCTAssertEqual(snapshot.windows.map(\.label), ["5 小时额度", "周额度", "Sonnet 周额度"])
        XCTAssertEqual(snapshot.windows.map(\.remainingPercent), [75, 26, 70])
        XCTAssertEqual(
            snapshot.windows.map(\.resetsAt),
            [
                TestClock.date(secondsFromNow: 2 * 3600),
                TestClock.date(secondsFromNow: 24 * 3600),
                TestClock.date(secondsFromNow: 48 * 3600)
            ])
    }

    func testLowRemainingMapsToWarning() async {
        let http = MockQuotaHTTPClient(result: .success(quotaResponse(fiveHourUtilization: 85, weeklyUtilization: 20)))
        let snapshot = await makeProvider(http: http).fetchQuota()
        XCTAssertEqual(snapshot.status, .warning)
        XCTAssertEqual(snapshot.remainingPercent ?? -1, 15, accuracy: 0.001)
    }

    func testFullyUsedWindowMapsToExhausted() async {
        let http = MockQuotaHTTPClient(result: .success(quotaResponse(fiveHourUtilization: 100, weeklyUtilization: 10)))
        let snapshot = await makeProvider(http: http).fetchQuota()
        XCTAssertEqual(snapshot.status, .exhausted)
        XCTAssertEqual(snapshot.remainingPercent ?? -1, 0, accuracy: 0.001)
    }

    func testMissingCredentialsReturnsSignedOut() async {
        let fs = FakeQuotaFileSystem(files: [
            "/home/tester/.claude/settings.json": "{}"
        ])
        let snapshot = await ClaudeCodeQuotaProvider(fileSystem: fs, now: { TestClock.now }).fetchQuota()
        XCTAssertEqual(snapshot.status, .signedOut)
        XCTAssertNil(snapshot.remainingPercent)
    }

    func testExpiredCredentialReturnsSignedOutWithoutNetworkRequest() async {
        let expiredAt = TestClock.now.addingTimeInterval(-60)
        let fs = credentialFileSystem(expiresAt: expiredAt)
        let http = MockQuotaHTTPClient(result: .success(quotaResponse()))
        let provider = ClaudeCodeQuotaProvider(fileSystem: fs, httpClient: http, now: { TestClock.now })

        let snapshot = await provider.fetchQuota()

        XCTAssertEqual(snapshot.status, .signedOut)
        let requests = await http.requests()
        XCTAssertTrue(requests.isEmpty)
    }

    func testNonFiniteUtilizationIsIgnoredInsteadOfFabricatingExhaustion() async {
        for payload in ["nan", "inf", "-inf", "1e400"] {
            let body =
                "{\"five_hour\":{\"utilization\":\"\(payload)\",\"resets_at\":\"\(iso8601String(TestClock.now.addingTimeInterval(3600)))\"},\"seven_day\":{\"utilization\":30}}"
            let http = MockQuotaHTTPClient(result: .success(QuotaHTTPResponse(statusCode: 200, data: Data(body.utf8))))
            let snapshot = await makeProvider(http: http).fetchQuota()
            XCTAssertEqual(snapshot.remainingPercent ?? -1, 70, accuracy: 0.001, "payload \(payload)")
            XCTAssertEqual(snapshot.windows.count, 1, "payload \(payload)")
        }
        // Raw JSON 1e400 must not fabricate 0% exhaustion either.
        let raw = Data("{\"five_hour\":{\"utilization\":1e400},\"seven_day\":{\"utilization\":30}}".utf8)
        let http = MockQuotaHTTPClient(result: .success(QuotaHTTPResponse(statusCode: 200, data: raw)))
        let snapshot = await makeProvider(http: http).fetchQuota()
        XCTAssertNotEqual(snapshot.remainingPercent ?? -1, 0, accuracy: 0.001)
        XCTAssertNotEqual(snapshot.status, .exhausted)
    }

    func testUnauthorizedResponseReturnsSignedOut() async {
        let http = MockQuotaHTTPClient(result: .success(QuotaHTTPResponse(statusCode: 401, data: Data("{}".utf8))))
        let snapshot = await makeProvider(http: http).fetchQuota()
        XCTAssertEqual(snapshot.status, .signedOut)
    }

    func testForbiddenResponseReturnsUnavailable() async {
        let http = MockQuotaHTTPClient(result: .success(QuotaHTTPResponse(statusCode: 403, data: Data("{}".utf8))))
        let snapshot = await makeProvider(http: http).fetchQuota()
        XCTAssertEqual(snapshot.status, .unavailable)
        XCTAssertTrue(snapshot.usageSummary.contains("无权访问"))
    }

    func testBadJSONReturnsUnavailable() async {
        let http = MockQuotaHTTPClient(
            result: .success(QuotaHTTPResponse(statusCode: 200, data: Data("not-json".utf8))))
        let snapshot = await makeProvider(http: http).fetchQuota()
        XCTAssertEqual(snapshot.status, .unavailable)
        XCTAssertNil(snapshot.remainingPercent)
    }

    func testNetworkTimeoutReturnsUnavailable() async {
        let http = MockQuotaHTTPClient(result: .failure(.timeout))
        let snapshot = await makeProvider(http: http).fetchQuota()
        XCTAssertEqual(snapshot.status, .unavailable)
        XCTAssertTrue(snapshot.usageSummary.contains("超时"))
    }

    func testUsageSummaryNeverContainsAccessToken() async {
        let http = MockQuotaHTTPClient(result: .success(quotaResponse()))
        let snapshot = await makeProvider(http: http).fetchQuota()
        XCTAssertFalse(snapshot.usageSummary.contains(token))
        XCTAssertFalse(QuotaSecretRedactor.containsAnySecret(snapshot.usageSummary, secrets: [token]))
    }

    func testRequestUsesOAuthHeadersWithoutChangingFiles() async {
        let http = MockQuotaHTTPClient(result: .success(quotaResponse()))
        _ = await makeProvider(http: http).fetchQuota()
        let requests = await http.requests()
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.method, .get)
        XCTAssertEqual(requests.first?.headers["anthropic-beta"], "oauth-2025-04-20")
        XCTAssertEqual(requests.first?.headers["Authorization"], "Bearer \(token)")
    }

    // v0.6.0 cefb0e1: a provider must preserve both usage windows and their separate reset times.
    @MainActor
    func testIndependentQuotaWindowsThroughProviderProperty() async {
        await assertAsyncProperty(
            generator: { ($0.int(-20...120), $0.int(-20...120)) },
            shrink: { input in
                PropertyShrink.int(input.0).map { ($0, input.1) }
                    + PropertyShrink.int(input.1).map { (input.0, $0) }
            },
            check: { [self] primary, secondary in
                let response = quotaResponse(fiveHourUtilization: Double(primary), weeklyUtilization: Double(secondary))
                let provider = makeProvider(http: MockQuotaHTTPClient(result: .success(response)))
                let snapshot = await provider.fetchQuota()
                let remaining = [primary, secondary].map { Double(min(100, max(0, 100 - $0))) }
                return snapshot.windows.map(\.label) == ["5 小时额度", "周额度"]
                    && snapshot.windows.map(\.remainingPercent) == remaining
                    && snapshot.windows.map(\.resetsAt) == [
                        TestClock.date(secondsFromNow: 3600),
                        TestClock.date(secondsFromNow: 86400)
                    ]
                    && snapshot.remainingPercent == remaining.min()
            }
        )
    }

    private func makeProvider(http: MockQuotaHTTPClient) -> ClaudeCodeQuotaProvider {
        ClaudeCodeQuotaProvider(fileSystem: credentialFileSystem(), httpClient: http, now: { TestClock.now })
    }

    private func credentialFileSystem(expiresAt: Date? = nil) -> FakeQuotaFileSystem {
        let expiry = expiresAt ?? TestClock.now.addingTimeInterval(3600)
        let expiresMilliseconds = Int(expiry.timeIntervalSince1970 * 1000)
        return FakeQuotaFileSystem(files: [
            credentialsPath: """
            {
              "claudeAiOauth": {
                "accessToken": "\(token)",
                "refreshToken": "refresh-secret",
                "expiresAt": \(expiresMilliseconds)
              }
            }
            """
        ])
    }

    private func quotaResponse(fiveHourUtilization: Double = 20, weeklyUtilization: Double = 30) -> QuotaHTTPResponse {
        QuotaHTTPResponse(
            statusCode: 200,
            data: jsonData([
                "five_hour": [
                    "utilization": fiveHourUtilization,
                    "resets_at": iso8601String(TestClock.date(secondsFromNow: 3600))
                ],
                "seven_day": [
                    "utilization": weeklyUtilization,
                    "resets_at": iso8601String(TestClock.date(secondsFromNow: 24 * 3600))
                ]
            ])
        )
    }
}
