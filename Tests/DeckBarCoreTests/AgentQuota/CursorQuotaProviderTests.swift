import Foundation
import XCTest
@testable import DeckBarCore

final class CursorQuotaProviderTests: XCTestCase {
    private let token = "cursor-secret-token"
    private let cursorRoot = "/home/tester/Library/Application Support/Cursor"
    private let cachePath = "/home/tester/Library/Application Support/Cursor/usage.json"

    func testLegacyRequestUsageParsesRemainingPercent() async {
        let http = MockQuotaHTTPClient(result: .success(legacyResponse(numRequests: 150, maxRequests: 500)))
        let snapshot = await makeProvider(http: http).fetchQuota()

        XCTAssertEqual(snapshot.status, .ok)
        XCTAssertEqual(snapshot.remainingPercent ?? -1, 70, accuracy: 0.001)
        XCTAssertTrue(snapshot.usageSummary.contains("GPT-4"))
    }

    func testLowLegacyRemainingMapsToWarning() async {
        let http = MockQuotaHTTPClient(result: .success(legacyResponse(numRequests: 490, maxRequests: 500)))
        let snapshot = await makeProvider(http: http).fetchQuota()
        XCTAssertEqual(snapshot.status, .warning)
        XCTAssertEqual(snapshot.remainingPercent ?? -1, 2, accuracy: 0.001)
    }

    func testFullyUsedLegacyRequestsMapToExhausted() async {
        let http = MockQuotaHTTPClient(result: .success(legacyResponse(numRequests: 500, maxRequests: 500)))
        let snapshot = await makeProvider(http: http).fetchQuota()
        XCTAssertEqual(snapshot.status, .exhausted)
        XCTAssertEqual(snapshot.remainingPercent ?? -1, 0, accuracy: 0.001)
    }

    func testStartOfMonthDerivesNextBillingResetDate() async {
        let response = legacyResponse(numRequests: 100, maxRequests: 500)
        let windows = CursorQuotaProvider.parseUsageWindows(from: response.data)
        XCTAssertEqual(windows.first?.resetsAt, expectedNextMonthReset())
    }

    func testUsageBasedCreditModelParsesAmountUsedAndLimit() async {
        let response = jsonData([
            "planUsage": [
                "amountUsed": 10,
                "amountLimit": 40,
                "endOfPeriod": iso8601String(TestClock.date(secondsFromNow: 5 * 86400))
            ]
        ])
        let http = MockQuotaHTTPClient(result: .success(QuotaHTTPResponse(statusCode: 200, data: response)))
        let snapshot = await makeProvider(http: http).fetchQuota()

        XCTAssertEqual(snapshot.status, .ok)
        XCTAssertEqual(snapshot.remainingPercent ?? -1, 75, accuracy: 0.001)
        XCTAssertTrue(snapshot.usageSummary.contains("Plan"))
    }

    func testDirectAPIPercentUsedIsAccepted() async {
        let response = jsonData(["apiPercentUsed": 90])
        let http = MockQuotaHTTPClient(result: .success(QuotaHTTPResponse(statusCode: 200, data: response)))
        let snapshot = await makeProvider(http: http).fetchQuota()
        XCTAssertEqual(snapshot.status, .warning)
        XCTAssertEqual(snapshot.remainingPercent ?? -1, 10, accuracy: 0.001)
    }

    func testBadLiveJSONReturnsUnavailable() async {
        let http = MockQuotaHTTPClient(result: .success(QuotaHTTPResponse(statusCode: 200, data: Data("bad".utf8))))
        let snapshot = await makeProvider(http: http).fetchQuota()
        XCTAssertEqual(snapshot.status, .unavailable)
        XCTAssertNil(snapshot.remainingPercent)
    }

    func testMissingCredentialsReturnsSignedOut() async {
        let fs = installedFileSystem()
        let snapshot = await CursorQuotaProvider(fileSystem: fs, now: { TestClock.now }).fetchQuota()
        XCTAssertEqual(snapshot.status, .signedOut)
    }

    func testNetworkFailureFallsBackToLocalUsageCache() async {
        let response = legacyResponse(numRequests: 450, maxRequests: 500)
        let fs = FakeQuotaFileSystem(files: [
            cachePath: String(data: response.data, encoding: .utf8) ?? "{}"
        ])
        let http = MockQuotaHTTPClient(result: .failure(.unreachable))
        let snapshot = await makeProvider(http: http, fileSystem: fs).fetchQuota()

        XCTAssertEqual(snapshot.status, .warning)
        XCTAssertEqual(snapshot.remainingPercent ?? -1, 10, accuracy: 0.001)
        XCTAssertTrue(snapshot.usageSummary.contains("Local Cache"))
    }

    func testMalformedCacheReturnsUnavailableInsteadOfFabricatingQuota() async {
        let fs = FakeQuotaFileSystem(files: [cachePath: "{ broken"])
        let snapshot = await CursorQuotaProvider(
            fileSystem: fs,
            accessTokenProvider: { nil },
            now: { TestClock.now }
        ).fetchQuota()
        XCTAssertNil(snapshot.remainingPercent)
        XCTAssertTrue(snapshot.status == .signedOut || snapshot.status == .unavailable)
    }

    func testCorruptCacheDoesNotMaskLiveSuccess() async {
        let fs = FakeQuotaFileSystem(files: [cachePath: "{ broken"])
        let http = MockQuotaHTTPClient(result: .success(legacyResponse(numRequests: 100, maxRequests: 500)))
        let snapshot = await makeProvider(http: http, fileSystem: fs).fetchQuota()
        XCTAssertEqual(snapshot.status, .ok)
        XCTAssertEqual(snapshot.remainingPercent ?? -1, 80, accuracy: 0.001)
    }

    func testNetworkTimeoutWithoutCacheReturnsUnavailable() async {
        let http = MockQuotaHTTPClient(result: .failure(.timeout))
        let snapshot = await makeProvider(http: http).fetchQuota()
        XCTAssertEqual(snapshot.status, .unavailable)
        XCTAssertTrue(snapshot.usageSummary.contains("timed out"))
    }

    func testUsageSummaryNeverContainsAccessToken() async {
        let http = MockQuotaHTTPClient(result: .success(legacyResponse(numRequests: 100, maxRequests: 500)))
        let snapshot = await makeProvider(http: http).fetchQuota()
        XCTAssertFalse(snapshot.usageSummary.contains(token))
    }

    func testRequestSendsBearerToken() async {
        let http = MockQuotaHTTPClient(result: .success(legacyResponse(numRequests: 100, maxRequests: 500)))
        _ = await makeProvider(http: http).fetchQuota()
        let requests = await http.requests()
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.headers["Authorization"], "Bearer \(token)")
    }

    private func makeProvider(
        http: MockQuotaHTTPClient,
        fileSystem: FakeQuotaFileSystem? = nil
    ) -> CursorQuotaProvider {
        CursorQuotaProvider(
            fileSystem: fileSystem ?? installedFileSystem(),
            httpClient: http,
            accessTokenProvider: { [token] in token },
            now: { TestClock.now }
        )
    }

    private func installedFileSystem() -> FakeQuotaFileSystem {
        FakeQuotaFileSystem(directories: [cursorRoot])
    }

    private func legacyResponse(numRequests: Double, maxRequests: Double) -> QuotaHTTPResponse {
        QuotaHTTPResponse(
            statusCode: 200,
            data: jsonData([
                "gpt-4": [
                    "numRequests": numRequests,
                    "maxRequestUsage": maxRequests
                ],
                "startOfMonth": "2026-11-01T00:00:00Z"
            ])
        )
    }

    private func expectedNextMonthReset() -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        guard let start = QuotaDateParser.parse("2026-11-01T00:00:00Z") else { return nil }
        return calendar.date(byAdding: .month, value: 1, to: start)
    }
}
