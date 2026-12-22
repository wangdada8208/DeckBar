import Foundation
import XCTest

@testable import DeckBarCore

final class DevinQuotaProviderTests: XCTestCase {
    private let token = "devin-secret-token"
    private let cachePath = "/home/tester/.devin/quota.json"
    private let authPath = "/home/tester/.devin/auth.json"

    func testACUUsedAndLimitProduceRemainingPercent() async {
        let fs = cacheFileSystem(json: acuJSON(used: 120, limit: 200, plan: "Pro"))
        let snapshot = await DevinQuotaProvider(fileSystem: fs, now: { TestClock.now }).fetchQuota()

        XCTAssertEqual(snapshot.status, .ok)
        XCTAssertEqual(snapshot.remainingPercent ?? -1, 40, accuracy: 0.001)
        XCTAssertTrue(snapshot.usageSummary.contains("ACU"))
        XCTAssertTrue(snapshot.usageSummary.contains("套餐：Pro"))
    }

    func testLowACURemainingMapsToWarning() async {
        let fs = cacheFileSystem(json: acuJSON(used: 190, limit: 200))
        let snapshot = await DevinQuotaProvider(fileSystem: fs, now: { TestClock.now }).fetchQuota()
        XCTAssertEqual(snapshot.status, .warning)
        XCTAssertEqual(snapshot.remainingPercent ?? -1, 5, accuracy: 0.001)
    }

    func testConsumedACUMapsToExhausted() async {
        let fs = cacheFileSystem(json: acuJSON(used: 200, limit: 200))
        let snapshot = await DevinQuotaProvider(fileSystem: fs, now: { TestClock.now }).fetchQuota()
        XCTAssertEqual(snapshot.status, .exhausted)
        XCTAssertEqual(snapshot.remainingPercent ?? -1, 0, accuracy: 0.001)
    }

    func testExplicitlyFreeSWEModelWithoutNumericQuotaIsHonestUnlimitedStyleOK() async {
        let json = """
            {
              "plan": "Pro",
              "model": {"name":"SWE-2.1", "free": true}
            }
            """
        let fs = cacheFileSystem(json: json)
        let snapshot = await DevinQuotaProvider(fileSystem: fs, now: { TestClock.now }).fetchQuota()

        XCTAssertEqual(snapshot.status, .ok)
        XCTAssertNil(snapshot.remainingPercent)
        XCTAssertTrue(snapshot.usageSummary.contains("SWE-2.1"))
        XCTAssertTrue(snapshot.usageSummary.contains("不计入套餐额度"))
    }

    func testFreeModelAnnotationAndPaidACUCanCoexist() async {
        let json = """
            {
              "plan": "Pro",
              "model": {"name":"SWE-2.1", "free": true},
              "acu": {"used": 80, "limit": 200, "resets_at":"\(iso8601String(TestClock.date(secondsFromNow: 86400)))"}
            }
            """
        let fs = cacheFileSystem(json: json)
        let snapshot = await DevinQuotaProvider(fileSystem: fs, now: { TestClock.now }).fetchQuota()

        XCTAssertEqual(snapshot.status, .ok)
        XCTAssertEqual(snapshot.remainingPercent ?? -1, 60, accuracy: 0.001)
        XCTAssertTrue(snapshot.usageSummary.contains("ACU"))
        XCTAssertTrue(snapshot.usageSummary.contains("SWE-2.1"))
    }

    func testSWE21WithoutExplicitFreeUntilGetsNoPromotionNote() async {
        let json = """
            {"plan":"Pro","selected_model":"SWE-2.1","free_until":"\(iso8601String(TestClock.date(secondsFromNow: 86400)))"}
            """
        let fs = cacheFileSystem(json: json)
        let snapshot = await DevinQuotaProvider(fileSystem: fs, now: { TestClock.now }).fetchQuota()

        XCTAssertEqual(snapshot.status, .ok)
        XCTAssertTrue(snapshot.usageSummary.contains("促销期内"))
    }

    func testCorruptCacheDoesNotBlockLiveQuery() async {
        var files = [cachePath: "{ broken"]
        files[authPath] =
            "{\"access_token\":\"\(token)\",\"expires_at\":\(Int(TestClock.date(secondsFromNow: 3600).timeIntervalSince1970))}"
        let fs = FakeQuotaFileSystem(files: files)
        let http = MockQuotaHTTPClient(
            result: .success(
                QuotaHTTPResponse(
                    statusCode: 200,
                    data: jsonData(["addOnCreditsAvailable": 8000, "addOnCreditsUsed": 2000])
                )))
        let snapshot = await DevinQuotaProvider(
            fileSystem: fs,
            httpClient: http,
            usageEndpoint: URL(string: "https://example.invalid/devin-quota")!,
            now: { TestClock.now }
        ).fetchQuota()
        XCTAssertEqual(snapshot.status, .ok)
        XCTAssertEqual(snapshot.remainingPercent ?? -1, 80, accuracy: 0.001)
    }

    func testMalformedCacheReturnsUnavailableInsteadOfFabricatingQuota() async {
        let fs = cacheFileSystem(json: "{ broken")
        let snapshot = await DevinQuotaProvider(fileSystem: fs, now: { TestClock.now }).fetchQuota()
        XCTAssertNil(snapshot.remainingPercent)
        XCTAssertTrue(snapshot.status == .signedOut || snapshot.status == .unavailable)
    }

    func testNoCacheAndNoCredentialsReturnsSignedOut() async {
        let fs = FakeQuotaFileSystem(files: [
            "/home/tester/.devin/settings.json": "{}"
        ])
        let snapshot = await DevinQuotaProvider(fileSystem: fs, now: { TestClock.now }).fetchQuota()
        XCTAssertEqual(snapshot.status, .signedOut)
    }

    func testCredentialsWithoutConfiguredEndpointReturnUnavailable() async {
        let fs = authFileSystem()
        let snapshot = await DevinQuotaProvider(fileSystem: fs, now: { TestClock.now }).fetchQuota()
        XCTAssertEqual(snapshot.status, .unavailable)
        XCTAssertTrue(snapshot.usageSummary.contains("未配置"))
    }

    func testDocumentedCreditBalanceShapeProducesRemainingPercent() async {
        let json = """
            {
              "promptCreditsPerSeat": 500,
              "numSeats": 2,
              "addOnCreditsAvailable": 6500,
              "addOnCreditsUsed": 3500,
              "billingCycleEnd": "\(iso8601String(TestClock.date(secondsFromNow: 86400)))"
            }
            """
        let fs = cacheFileSystem(json: json)
        let snapshot = await DevinQuotaProvider(fileSystem: fs, now: { TestClock.now }).fetchQuota()

        XCTAssertEqual(snapshot.status, .ok)
        XCTAssertEqual(snapshot.remainingPercent ?? -1, 65, accuracy: 0.001)
        XCTAssertTrue(snapshot.usageSummary.contains("附加额度"))
    }

    func testCodeiumServiceKeyEndpointUsesReadOnlyPostBody() async {
        let response = jsonData([
            "addOnCreditsAvailable": 8000,
            "addOnCreditsUsed": 2000,
            "billingCycleEnd": iso8601String(TestClock.date(secondsFromNow: 86400))
        ])
        let http = MockQuotaHTTPClient(result: .success(QuotaHTTPResponse(statusCode: 200, data: response)))
        let endpoint = URL(string: "https://server.codeium.com/api/v1/GetTeamCreditBalance")!
        let snapshot = await DevinQuotaProvider(
            fileSystem: authFileSystem(),
            httpClient: http,
            usageEndpoint: endpoint,
            now: { TestClock.now }
        ).fetchQuota()
        let requests = await http.requests()

        XCTAssertEqual(snapshot.status, .ok)
        XCTAssertEqual(requests.first?.method, .post)
        XCTAssertNil(requests.first?.headers["Authorization"])
        XCTAssertTrue((String(data: requests.first?.body ?? Data(), encoding: .utf8) ?? "").contains("service_key"))
        XCTAssertFalse(snapshot.usageSummary.contains(token))
    }

    func testLiveEndpointCanSupplyDailyAndWeeklyQuota() async {
        let response = jsonData([
            "plan": "Max",
            "daily": [
                "used_percent": 30,
                "resets_at": iso8601String(TestClock.date(secondsFromNow: 3600))
            ],
            "weekly": [
                "used_percent": 84,
                "resets_at": iso8601String(TestClock.date(secondsFromNow: 86400))
            ]
        ])
        let http = MockQuotaHTTPClient(result: .success(QuotaHTTPResponse(statusCode: 200, data: response)))
        let endpoint = URL(string: "https://example.invalid/devin-quota")!
        let provider = DevinQuotaProvider(
            fileSystem: authFileSystem(),
            httpClient: http,
            usageEndpoint: endpoint,
            now: { TestClock.now }
        )

        let snapshot = await provider.fetchQuota()

        XCTAssertEqual(snapshot.status, .warning)
        XCTAssertEqual(snapshot.remainingPercent ?? -1, 16, accuracy: 0.001)
        XCTAssertTrue(snapshot.usageSummary.contains("每周") || snapshot.usageSummary.contains("weekly"))
    }

    func testBadLiveJSONReturnsUnavailable() async {
        let http = MockQuotaHTTPClient(result: .success(QuotaHTTPResponse(statusCode: 200, data: Data("bad".utf8))))
        let endpoint = URL(string: "https://example.invalid/devin-quota")!
        let snapshot = await DevinQuotaProvider(
            fileSystem: authFileSystem(),
            httpClient: http,
            usageEndpoint: endpoint,
            now: { TestClock.now }
        ).fetchQuota()
        XCTAssertEqual(snapshot.status, .unavailable)
    }

    func testNetworkTimeoutReturnsUnavailable() async {
        let http = MockQuotaHTTPClient(result: .failure(.timeout))
        let endpoint = URL(string: "https://example.invalid/devin-quota")!
        let snapshot = await DevinQuotaProvider(
            fileSystem: authFileSystem(),
            httpClient: http,
            usageEndpoint: endpoint,
            now: { TestClock.now }
        ).fetchQuota()
        XCTAssertEqual(snapshot.status, .unavailable)
        XCTAssertTrue(snapshot.usageSummary.contains("超时"))
    }

    func testLiveSummaryDoesNotLeakToken() async {
        let response = jsonData(["daily": ["used_percent": 30]])
        let http = MockQuotaHTTPClient(result: .success(QuotaHTTPResponse(statusCode: 200, data: response)))
        let endpoint = URL(string: "https://example.invalid/devin-quota")!
        let snapshot = await DevinQuotaProvider(
            fileSystem: authFileSystem(),
            httpClient: http,
            usageEndpoint: endpoint,
            now: { TestClock.now }
        ).fetchQuota()
        XCTAssertFalse(snapshot.usageSummary.contains(token))
    }

    private func cacheFileSystem(json: String) -> FakeQuotaFileSystem {
        FakeQuotaFileSystem(files: [cachePath: json])
    }

    private func authFileSystem() -> FakeQuotaFileSystem {
        FakeQuotaFileSystem(files: [
            authPath:
                "{\"access_token\":\"\(token)\",\"expires_at\":\(Int(TestClock.date(secondsFromNow: 3600).timeIntervalSince1970))}"
        ])
    }

    private func acuJSON(used: Double, limit: Double, plan: String? = nil) -> String {
        let planPart = plan.map { "\"plan\":\"\($0)\"," } ?? ""
        return """
            {\(planPart)"acu":{"used":\(used),"limit":\(limit),"resets_at":"\(iso8601String(TestClock.date(secondsFromNow: 86400)))"}}
            """
    }
}
