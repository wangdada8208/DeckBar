import Foundation
import XCTest

@testable import DeckBarCore

final class InvocationCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() {
        lock.lock()
        value += 1
        lock.unlock()
    }

    func current() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

final class QuotaMutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date

    init(_ date: Date) {
        self.date = date
    }

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return date
    }

    func advance(by interval: TimeInterval) {
        lock.lock()
        date = date.addingTimeInterval(interval)
        lock.unlock()
    }
}

struct CountingQuotaProvider: AgentQuotaProvider {
    let providerID: String
    let displayName: String
    let counter: InvocationCounter
    let installed: Bool

    func isInstalledLocally() -> Bool {
        installed
    }

    func fetchQuota() async -> AgentQuotaSnapshot {
        counter.increment()
        return AgentQuotaSnapshot(
            id: providerID,
            displayName: displayName,
            status: .ok,
            remainingPercent: 80,
            usageSummary: "测试",
            resetsAt: nil,
            updatedAt: TestClock.now
        )
    }
}

final class AgentQuotaHubTests: XCTestCase {
    func testRefreshCachesBothWindowsAndKeepsTightestMenuSummary() async throws {
        let windows = [
            AgentQuotaWindow(label: "5 小时额度", remainingPercent: 84, resetsAt: TestClock.date(secondsFromNow: 7200)),
            AgentQuotaWindow(label: "周额度", remainingPercent: 40, resetsAt: TestClock.date(secondsFromNow: 345600))
        ]
        let hub = AgentQuotaHub(providers: [
            StubQuotaProvider(providerID: "codex", remainingPercent: 40, windows: windows)
        ])
        let fetched = await hub.refresh()
        let cached = await hub.cachedSnapshotList()
        let summary = await hub.menuBarSummary()
        XCTAssertEqual(fetched.first?.windows, windows)
        XCTAssertEqual(cached.first?.windows, windows)
        XCTAssertEqual(summary?.lowestRemainingPercent, 40)
        let data = try JSONEncoder().encode(XCTUnwrap(cached.first))
        XCTAssertEqual(try JSONDecoder().decode(AgentQuotaSnapshot.self, from: data).windows, windows)

        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy.removeValue(forKey: "windows")
        let legacyData = try JSONSerialization.data(withJSONObject: legacy)
        XCTAssertEqual(try JSONDecoder().decode(AgentQuotaSnapshot.self, from: legacyData).windows, [])
    }

    func testSortOrderIsExhaustedWarningOKSignedOutUnavailable() {
        let snapshots = [
            makeSnapshot(id: "unavailable", status: .unavailable),
            makeSnapshot(id: "ok", status: .ok, remainingPercent: 90),
            makeSnapshot(id: "signedout", status: .signedOut),
            makeSnapshot(id: "warning", status: .warning, remainingPercent: 10),
            makeSnapshot(id: "exhausted", status: .exhausted, remainingPercent: 0)
        ]

        let sorted = AgentQuotaHub.sorted(snapshots)
        XCTAssertEqual(sorted.map(\.id), ["exhausted", "warning", "ok", "signedout", "unavailable"])
    }

    func testUninstalledProvidersAreFilteredByDefault() async {
        let hub = AgentQuotaHub(
            providers: [
                StubQuotaProvider(providerID: "installed", installed: true),
                StubQuotaProvider(providerID: "missing", installed: false)
            ],
            now: { TestClock.now }
        )

        let snapshots = await hub.refresh()
        XCTAssertEqual(snapshots.map(\.id), ["installed"])
    }

    func testShowUninstalledIncludesMissingProviders() async {
        let hub = AgentQuotaHub(
            providers: [
                StubQuotaProvider(providerID: "installed", installed: true),
                StubQuotaProvider(providerID: "missing", installed: false, status: .unavailable, remainingPercent: nil)
            ],
            showUninstalled: true,
            now: { TestClock.now }
        )

        let snapshots = await hub.refresh()
        XCTAssertEqual(Set(snapshots.map(\.id)), Set(["installed", "missing"]))
    }

    func testMenuSummaryUsesLowestRemainingPercentAcrossActiveStatuses() async {
        let hub = AgentQuotaHub(
            providers: [
                StubQuotaProvider(providerID: "high", displayName: "High", status: .ok, remainingPercent: 80),
                StubQuotaProvider(providerID: "low", displayName: "Low", status: .warning, remainingPercent: 18),
                StubQuotaProvider(providerID: "out", displayName: "Out", status: .signedOut, remainingPercent: 1)
            ],
            now: { TestClock.now }
        )
        _ = await hub.refresh()

        let summary = await hub.menuBarSummary()
        XCTAssertEqual(summary?.providerID, "low")
        XCTAssertEqual(summary?.text, "🤖 18%")
    }

    func testMenuSummaryIncludesZeroPercentExhaustedProvider() async {
        let hub = AgentQuotaHub(
            providers: [
                StubQuotaProvider(providerID: "ok", status: .ok, remainingPercent: 80),
                StubQuotaProvider(providerID: "empty", status: .exhausted, remainingPercent: 0)
            ],
            now: { TestClock.now }
        )
        _ = await hub.refresh()
        let summary = await hub.menuBarSummary()
        XCTAssertEqual(summary?.text, "🤖 0%")
    }

    func testRefreshThrottlesWithinCacheInterval() async {
        let counter = InvocationCounter()
        let clock = QuotaMutableClock(TestClock.now)
        let provider = CountingQuotaProvider(
            providerID: "counted", displayName: "Counted", counter: counter, installed: true)
        let hub = AgentQuotaHub(providers: [provider], refreshInterval: 60, now: { clock.now() })

        _ = await hub.refresh()
        _ = await hub.refresh()
        XCTAssertEqual(counter.current(), 1)

        clock.advance(by: 61)
        _ = await hub.refresh()
        XCTAssertEqual(counter.current(), 2)
    }

    func testManualForceRefreshBypassesThrottle() async {
        let counter = InvocationCounter()
        let provider = CountingQuotaProvider(
            providerID: "counted", displayName: "Counted", counter: counter, installed: true)
        let hub = AgentQuotaHub(providers: [provider], refreshInterval: 300, now: { TestClock.now })

        _ = await hub.refresh()
        _ = await hub.refresh(force: true)
        XCTAssertEqual(counter.current(), 2)
    }

    func testChangingShowUninstalledInvalidatesCache() async {
        let counter = InvocationCounter()
        let provider = CountingQuotaProvider(
            providerID: "counted", displayName: "Counted", counter: counter, installed: true)
        let hub = AgentQuotaHub(providers: [provider], refreshInterval: 300, now: { TestClock.now })

        _ = await hub.refresh()
        await hub.setShowUninstalled(true)
        _ = await hub.refresh()
        XCTAssertEqual(counter.current(), 2)
    }

    func testProvidersFetchConcurrently() async {
        let hub = AgentQuotaHub(
            providers: [
                StubQuotaProvider(providerID: "a", delay: 0.2),
                StubQuotaProvider(providerID: "b", delay: 0.2)
            ],
            providerTimeout: 1,
            now: { TestClock.now }
        )

        let start = Date()
        let snapshots = await hub.refresh()
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual(snapshots.count, 2)
        XCTAssertLessThan(elapsed, 0.35)
    }

    func testSlowProviderTimesOutWithoutBlockingOtherProviders() async {
        let hub = AgentQuotaHub(
            providers: [
                StubQuotaProvider(providerID: "fast", status: .ok, remainingPercent: 90),
                StubQuotaProvider(providerID: "slow", status: .ok, remainingPercent: 80, delay: 0.4)
            ],
            providerTimeout: 0.05,
            now: { TestClock.now }
        )

        let start = Date()
        let snapshots = await hub.refresh()
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual(snapshots.count, 2)
        XCTAssertLessThan(elapsed, 0.3)
        let slow = snapshots.first { $0.id == "slow" }
        XCTAssertEqual(slow?.status, .unavailable)
        XCTAssertEqual(slow?.usageSummary, "查询超时，暂未获取到额度")
        XCTAssertEqual(snapshots.first { $0.id == "fast" }?.status, .ok)
    }

    func testSharedTypeContractCodableRoundTrip() throws {
        let snapshot = AgentQuotaSnapshot(
            id: "claude-code",
            displayName: "Claude Code",
            status: .warning,
            remainingPercent: 18.5,
            usageSummary: "已用 81.5%",
            resetsAt: TestClock.date(secondsFromNow: 3600),
            updatedAt: TestClock.now
        )

        let encoded = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(AgentQuotaSnapshot.self, from: encoded)
        XCTAssertEqual(decoded, snapshot)
        XCTAssertEqual(
            QuotaStatus.exhausted, try JSONDecoder().decode(QuotaStatus.self, from: Data("\"exhausted\"".utf8)))
    }
}
