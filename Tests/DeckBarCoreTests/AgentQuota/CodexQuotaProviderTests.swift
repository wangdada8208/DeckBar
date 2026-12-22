import Foundation
import XCTest
@testable import DeckBarCore

final class CodexQuotaProviderTests: XCTestCase, @unchecked Sendable {
    private let token = "codex-access-secret-token"
    private let authPath = "/home/tester/.codex/auth.json"

    func testLiveUsageChoosesTighterWeeklyWindow() async {
        let http = MockQuotaHTTPClient(result: .success(quotaResponse(primaryUsed: 20, secondaryUsed: 81)))
        let snapshot = await makeProvider(http: http).fetchQuota()

        XCTAssertEqual(snapshot.status, .warning)
        XCTAssertEqual(snapshot.remainingPercent ?? -1, 19, accuracy: 0.001)
        XCTAssertTrue(snapshot.usageSummary.contains("周额度"))
        XCTAssertEqual(snapshot.windows.map(\.label), ["5 小时额度", "周额度"])
        XCTAssertEqual(snapshot.windows.map(\.remainingPercent), [80, 19])
        XCTAssertEqual(snapshot.windows.map(\.resetsAt), [
            TestClock.date(secondsFromNow: 3600), TestClock.date(secondsFromNow: 7 * 24 * 3600)
        ])
    }

    func testLimitReachedWithoutPercentagesMapsToExhausted() async {
        let response = jsonData([
            "rate_limit": [
                "allowed": true,
                "limit_reached": true
            ]
        ])
        let http = MockQuotaHTTPClient(result: .success(QuotaHTTPResponse(statusCode: 200, data: response)))
        let snapshot = await makeProvider(http: http).fetchQuota()

        XCTAssertEqual(snapshot.status, .exhausted)
        XCTAssertEqual(snapshot.remainingPercent ?? -1, 0, accuracy: 0.001)
    }

    func testAdditionalModelWindowCanBeMostConstrained() async {
        let response = jsonData([
            "rate_limit": [
                "primary_window": window(used: 10, seconds: 18_000, resetOffset: 3600)
            ],
            "additional_rate_limits": [
                [
                    "title": "Spark 5-hour",
                    "primary_window": window(used: 96, seconds: 18_000, resetOffset: 1800)
                ]
            ]
        ])
        let http = MockQuotaHTTPClient(result: .success(QuotaHTTPResponse(statusCode: 200, data: response)))
        let snapshot = await makeProvider(http: http).fetchQuota()

        XCTAssertEqual(snapshot.status, .warning)
        XCTAssertEqual(snapshot.remainingPercent ?? -1, 4, accuracy: 0.001)
        XCTAssertTrue(snapshot.usageSummary.contains("Spark"))
    }

    func testMissingAuthReturnsSignedOut() async {
        let fs = FakeQuotaFileSystem(files: [
            "/home/tester/.codex/sessions/session.jsonl": sessionLine(used: 50)
        ])
        let snapshot = await CodexQuotaProvider(fileSystem: fs, now: { TestClock.now }).fetchQuota()
        XCTAssertEqual(snapshot.status, .signedOut)
    }

    func testExpiredAuthReturnsSignedOutWithoutNetworkRequest() async {
        let fs = authFileSystem(expiresAt: TestClock.now.addingTimeInterval(-60))
        let http = MockQuotaHTTPClient(result: .success(quotaResponse()))
        let provider = CodexQuotaProvider(fileSystem: fs, httpClient: http, now: { TestClock.now })

        let snapshot = await provider.fetchQuota()

        XCTAssertEqual(snapshot.status, .signedOut)
        let requests = await http.requests()
        XCTAssertTrue(requests.isEmpty)
    }

    func testUnauthorizedLiveResponseReturnsSignedOut() async {
        let http = MockQuotaHTTPClient(result: .success(QuotaHTTPResponse(statusCode: 401, data: Data("{}".utf8))))
        let snapshot = await makeProvider(http: http).fetchQuota()
        XCTAssertEqual(snapshot.status, .signedOut)
    }

    func testNetworkFailureFallsBackToLatestLocalSessionSnapshot() async {
        let observedAt = TestClock.now.addingTimeInterval(-10 * 60)
        let sessionPath = "/home/tester/.codex/sessions/2026/session.jsonl"
        var files = authFiles()
        files[sessionPath] = sessionLine(used: 88, observedAt: observedAt)
        let fs = FakeQuotaFileSystem(
            files: files,
            modificationDates: [sessionPath: observedAt]
        )
        let http = MockQuotaHTTPClient(result: .failure(.unreachable))
        let provider = CodexQuotaProvider(fileSystem: fs, httpClient: http, now: { TestClock.now })

        let snapshot = await provider.fetchQuota()

        XCTAssertEqual(snapshot.status, .warning)
        XCTAssertEqual(snapshot.remainingPercent ?? -1, 12, accuracy: 0.001)
        XCTAssertTrue(snapshot.usageSummary.contains("本地最近会话快照"))
        XCTAssertEqual(snapshot.updatedAt, observedAt)
        XCTAssertEqual(snapshot.windows.map(\.label), ["5 小时额度", "周额度"])
        XCTAssertEqual(snapshot.windows.map(\.remainingPercent), [12, 90])
        XCTAssertEqual(snapshot.windows.map(\.resetsAt), [
            TestClock.date(secondsFromNow: 2 * 3600), observedAt.addingTimeInterval(4 * 24 * 3600)
        ])
    }

    func testStaleLocalSnapshotBeyond24HoursIsIgnored() async {
        let observedAt = TestClock.now.addingTimeInterval(-49 * 3600)
        let sessionPath = "/home/tester/.codex/sessions/2026/stale.jsonl"
        var files = authFiles()
        files[sessionPath] = sessionLine(used: 99, observedAt: observedAt)
        let fs = FakeQuotaFileSystem(files: files, modificationDates: [sessionPath: observedAt])
        let http = MockQuotaHTTPClient(result: .failure(.unreachable))
        let snapshot = await CodexQuotaProvider(fileSystem: fs, httpClient: http, now: { TestClock.now }).fetchQuota()
        XCTAssertEqual(snapshot.status, .unavailable)
        XCTAssertNil(snapshot.remainingPercent)
    }

    func testRelativeResetAlignsToFiveMinuteGrid() {
        let lineA = "{\"timestamp\":\"\(iso8601String(TestClock.now))\",\"payload\":{\"rate_limits\":{\"primary\":{\"used_percent\":99,\"window_minutes\":300,\"reset_after_seconds\":3600}}}}"
        let lineB = "{\"timestamp\":\"\(iso8601String(TestClock.date(secondsFromNow: 300)))\",\"payload\":{\"rate_limits\":{\"primary\":{\"used_percent\":99,\"window_minutes\":300,\"reset_after_seconds\":3300}}}}"
        let a = CodexQuotaProvider.parseSessionEvent(lineA, now: TestClock.now)
        let b = CodexQuotaProvider.parseSessionEvent(lineB, now: TestClock.date(secondsFromNow: 300))
        XCTAssertEqual(a?.windows.first?.resetsAt, TestClock.date(secondsFromNow: 3600))
        XCTAssertEqual(b?.windows.first?.resetsAt, TestClock.date(secondsFromNow: 3600))
        XCTAssertEqual(a?.windows.first?.resetsAt, b?.windows.first?.resetsAt)
    }

    func testNetworkFailureWithoutLocalSnapshotReturnsUnavailable() async {
        let http = MockQuotaHTTPClient(result: .failure(.unreachable))
        let snapshot = await makeProvider(http: http).fetchQuota()
        XCTAssertEqual(snapshot.status, .unavailable)
        XCTAssertNil(snapshot.remainingPercent)
    }

    func testMalformedLocalSessionDoesNotBecomeFakeQuota() async {
        var files = authFiles()
        files["/home/tester/.codex/sessions/bad.jsonl"] = "{\"payload\": broken"
        let fs = FakeQuotaFileSystem(files: files)
        let http = MockQuotaHTTPClient(result: .failure(.timeout))
        let snapshot = await CodexQuotaProvider(fileSystem: fs, httpClient: http, now: { TestClock.now }).fetchQuota()

        XCTAssertEqual(snapshot.status, .unavailable)
        XCTAssertNil(snapshot.remainingPercent)
    }

    func testLocalFallbackInspectsOnlySixNewestSessionFiles() async {
        var files = authFiles()
        var modificationDates: [String: Date] = [:]
        for index in 1...10 {
            let path = String(format: "/home/tester/.codex/sessions/2026/session-%02d.jsonl", index)
            let date = TestClock.now.addingTimeInterval(TimeInterval(-index * 60))
            modificationDates[path] = date
            if index <= 6 {
                files[path] = "{\"type\":\"other\"}"
            } else {
                files[path] = sessionLine(used: 40, observedAt: date)
            }
        }

        let countingFS = CountingQuotaFileSystem(
            base: FakeQuotaFileSystem(files: files, modificationDates: modificationDates)
        )
        let http = MockQuotaHTTPClient(result: .failure(.unreachable))
        let unavailable = await CodexQuotaProvider(fileSystem: countingFS, httpClient: http, now: { TestClock.now }).fetchQuota()

        XCTAssertEqual(unavailable.status, .unavailable)
        XCTAssertEqual(countingFS.readTailCallCount, 6)

        let sixthPath = "/home/tester/.codex/sessions/2026/session-06.jsonl"
        let sixthDate = modificationDates[sixthPath]!
        files[sixthPath] = sessionLine(used: 75, observedAt: sixthDate)
        let sixthFS = CountingQuotaFileSystem(
            base: FakeQuotaFileSystem(files: files, modificationDates: modificationDates)
        )
        let snapshot = await CodexQuotaProvider(fileSystem: sixthFS, httpClient: http, now: { TestClock.now }).fetchQuota()

        XCTAssertEqual(snapshot.status, .ok)
        XCTAssertEqual(snapshot.remainingPercent ?? -1, 25, accuracy: 0.001)
        XCTAssertEqual(snapshot.updatedAt, sixthDate)
        XCTAssertEqual(sixthFS.readTailCallCount, 6)
    }

    func testLocalFallbackBreaksEqualModificationDateTiesByPathDescending() async {
        let sharedDate = TestClock.now.addingTimeInterval(-120)
        var files = authFiles()
        let pathA = "/home/tester/.codex/sessions/2026/a.jsonl"
        let pathZ = "/home/tester/.codex/sessions/2026/z.jsonl"
        files[pathA] = sessionLine(used: 20, observedAt: sharedDate)
        files[pathZ] = sessionLine(used: 85, observedAt: sharedDate)

        let tiedFS = FakeQuotaFileSystem(
            files: files,
            modificationDates: [pathA: sharedDate, pathZ: sharedDate]
        )
        let http = MockQuotaHTTPClient(result: .failure(.unreachable))
        let tiedSnapshot = await CodexQuotaProvider(fileSystem: tiedFS, httpClient: http, now: { TestClock.now }).fetchQuota()

        XCTAssertEqual(tiedSnapshot.status, .warning)
        XCTAssertEqual(tiedSnapshot.remainingPercent ?? -1, 15, accuracy: 0.001)

        let nilDateFS = FakeQuotaFileSystem(files: files)
        let nilDateSnapshot = await CodexQuotaProvider(fileSystem: nilDateFS, httpClient: http, now: { TestClock.now }).fetchQuota()

        XCTAssertEqual(nilDateSnapshot.status, .warning)
        XCTAssertEqual(nilDateSnapshot.remainingPercent ?? -1, 15, accuracy: 0.001)
    }

    func testLocalFallbackStatsEachSessionFileAtMostOnceAndReusesModificationDate() async {
        let totalFiles = 500
        var files = authFiles()
        var modificationDates: [String: Date] = [:]
        let newestDate = TestClock.now.addingTimeInterval(-60)

        for index in 0..<totalFiles {
            let path = String(format: "/home/tester/.codex/sessions/2026/session-%04d.jsonl", index)
            let date = newestDate.addingTimeInterval(TimeInterval(-index * 10))
            modificationDates[path] = date
            if index == 0 {
                let reset = Int(TestClock.date(secondsFromNow: 2 * 3600).timeIntervalSince1970)
                files[path] = """
                {"type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":82,"window_minutes":300,"resets_at":\(reset)}}}}
                """
            } else {
                files[path] = sessionLine(used: 10, observedAt: date)
            }
        }

        let countingFS = CountingQuotaFileSystem(
            base: FakeQuotaFileSystem(files: files, modificationDates: modificationDates)
        )
        let http = MockQuotaHTTPClient(result: .failure(.unreachable))
        let snapshot = await CodexQuotaProvider(fileSystem: countingFS, httpClient: http, now: { TestClock.now }).fetchQuota()

        XCTAssertEqual(snapshot.status, .warning)
        XCTAssertEqual(snapshot.remainingPercent ?? -1, 18, accuracy: 0.001)
        XCTAssertEqual(snapshot.updatedAt, newestDate)
        XCTAssertEqual(countingFS.modificationDateCallCount, totalFiles)
        XCTAssertEqual(countingFS.readTailCallCount, 1)
    }

    func testUsageSummaryNeverContainsAccessToken() async {
        let http = MockQuotaHTTPClient(result: .success(quotaResponse()))
        let snapshot = await makeProvider(http: http).fetchQuota()
        XCTAssertFalse(snapshot.usageSummary.contains(token))
    }

    func testRequestSendsBearerTokenAndAccountID() async {
        let http = MockQuotaHTTPClient(result: .success(quotaResponse()))
        _ = await makeProvider(http: http).fetchQuota()
        let requests = await http.requests()
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.headers["Authorization"], "Bearer \(token)")
        XCTAssertEqual(requests.first?.headers["ChatGPT-Account-Id"], "account-123")
    }

    func testFetchQuotaReadsAuthFileOnlyOnce() async {
        final class CountingFileSystem: QuotaFileSystem, @unchecked Sendable {
            private let base: FakeQuotaFileSystem
            private let lock = NSLock()
            private var reads: [String: Int] = [:]

            init(base: FakeQuotaFileSystem) { self.base = base }

            var homeDirectoryPath: String { base.homeDirectoryPath }
            func fileExists(atPath path: String) -> Bool { base.fileExists(atPath: path) }
            func directoryExists(atPath path: String) -> Bool { base.directoryExists(atPath: path) }
            func readFile(atPath path: String, maxBytes: Int) -> Data? {
                lock.lock()
                reads[path, default: 0] += 1
                lock.unlock()
                return base.readFile(atPath: path, maxBytes: maxBytes)
            }
            func readTail(atPath path: String, maxBytes: Int) -> Data? { base.readTail(atPath: path, maxBytes: maxBytes) }
            func modificationDate(atPath path: String) -> Date? { base.modificationDate(atPath: path) }
            func filesRecursively(inDirectoryAtPath path: String, withExtension pathExtension: String?) -> [String] {
                base.filesRecursively(inDirectoryAtPath: path, withExtension: pathExtension)
            }
            func readCount(for path: String) -> Int {
                lock.lock()
                defer { lock.unlock() }
                return reads[path, default: 0]
            }
        }

        let countingFS = CountingFileSystem(base: authFileSystem())
        let http = MockQuotaHTTPClient(result: .success(quotaResponse()))
        let snapshot = await CodexQuotaProvider(fileSystem: countingFS, httpClient: http, now: { TestClock.now }).fetchQuota()
        let requests = await http.requests()

        XCTAssertEqual(snapshot.status, .ok)
        XCTAssertEqual(requests.first?.headers["ChatGPT-Account-Id"], "account-123")
        XCTAssertEqual(countingFS.readCount(for: authPath), 1)
    }

    // v0.6.0 cefb0e1: a provider must preserve both usage windows and their separate reset times.
    @MainActor
    func testIndependentQuotaWindowsThroughProviderProperty() async {
        await assertAsyncProperty(generator: { ($0.int(-20...120), $0.int(-20...120)) }, shrink: { input in
            PropertyShrink.int(input.0).map { ($0, input.1) }
                + PropertyShrink.int(input.1).map { (input.0, $0) }
        }) { [self] primary, secondary in
            let response = quotaResponse(primaryUsed: Double(primary), secondaryUsed: Double(secondary))
            let provider = makeProvider(http: MockQuotaHTTPClient(result: .success(response)))
            let snapshot = await provider.fetchQuota()
            let remaining = [primary, secondary].map { Double(min(100, max(0, 100 - $0))) }
            return snapshot.windows.map(\.label) == ["5 小时额度", "周额度"]
                && snapshot.windows.map(\.remainingPercent) == remaining
                && snapshot.windows.map(\.resetsAt) == [TestClock.date(secondsFromNow: 3600),
                                                       TestClock.date(secondsFromNow: 604800)]
                && snapshot.remainingPercent == remaining.min()
        }
    }

    private func makeProvider(http: MockQuotaHTTPClient) -> CodexQuotaProvider {
        CodexQuotaProvider(fileSystem: authFileSystem(), httpClient: http, now: { TestClock.now })
    }

    private func authFileSystem(expiresAt: Date? = nil) -> FakeQuotaFileSystem {
        FakeQuotaFileSystem(files: authFiles(expiresAt: expiresAt))
    }

    private func authFiles(expiresAt: Date? = nil) -> [String: String] {
        let expiry = expiresAt ?? TestClock.now.addingTimeInterval(3600)
        return [
            authPath: """
            {
              "tokens": {
                "access_token": "\(token)",
                "refresh_token": "refresh-secret",
                "account_id": "account-123",
                "expires_at": \(Int(expiry.timeIntervalSince1970))
              }
            }
            """
        ]
    }

    private func window(used: Double, seconds: Double, resetOffset: TimeInterval) -> [String: Any] {
        [
            "used_percent": used,
            "limit_window_seconds": seconds,
            "reset_at": TestClock.date(secondsFromNow: resetOffset).timeIntervalSince1970
        ]
    }

    private func quotaResponse(primaryUsed: Double = 20, secondaryUsed: Double = 30) -> QuotaHTTPResponse {
        QuotaHTTPResponse(
            statusCode: 200,
            data: jsonData([
                "rate_limit": [
                    "allowed": true,
                    "limit_reached": false,
                    "primary_window": window(used: primaryUsed, seconds: 18_000, resetOffset: 3600),
                    "secondary_window": window(used: secondaryUsed, seconds: 604_800, resetOffset: 7 * 24 * 3600)
                ]
            ])
        )
    }

    private func sessionLine(used: Double, observedAt: Date = TestClock.now) -> String {
        let reset = Int(TestClock.date(secondsFromNow: 2 * 3600).timeIntervalSince1970)
        return """
        {"timestamp":"\(iso8601String(observedAt))","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":\(used),"window_minutes":300,"resets_at":\(reset)},"seven_day":{"remaining_percent":90,"window_minutes":10080,"reset_after_seconds":345600}}}}
        """
    }
}

private final class CountingQuotaFileSystem: QuotaFileSystem, @unchecked Sendable {
    private let base: FakeQuotaFileSystem
    private let lock = NSLock()
    private var _modificationDateCallCount = 0
    private var _readTailCallCount = 0

    init(base: FakeQuotaFileSystem) {
        self.base = base
    }

    var homeDirectoryPath: String { base.homeDirectoryPath }

    var modificationDateCallCount: Int {
        lock.withLock { _modificationDateCallCount }
    }

    var readTailCallCount: Int {
        lock.withLock { _readTailCallCount }
    }

    func fileExists(atPath path: String) -> Bool {
        base.fileExists(atPath: path)
    }

    func directoryExists(atPath path: String) -> Bool {
        base.directoryExists(atPath: path)
    }

    func readFile(atPath path: String, maxBytes: Int) -> Data? {
        base.readFile(atPath: path, maxBytes: maxBytes)
    }

    func readTail(atPath path: String, maxBytes: Int) -> Data? {
        lock.withLock { _readTailCallCount += 1 }
        return base.readTail(atPath: path, maxBytes: maxBytes)
    }

    func modificationDate(atPath path: String) -> Date? {
        lock.withLock { _modificationDateCallCount += 1 }
        return base.modificationDate(atPath: path)
    }

    func filesRecursively(inDirectoryAtPath path: String, withExtension pathExtension: String?) -> [String] {
        base.filesRecursively(inDirectoryAtPath: path, withExtension: pathExtension)
    }
}
