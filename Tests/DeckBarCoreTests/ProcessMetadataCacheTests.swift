import DeckBarCore
import Foundation
import XCTest

final class ProcessMetadataCacheTests: XCTestCase {
    func testColdRankAndEnrichQueriesAtMostTopLimitAndNeverNonVisiblePIDs() {
        let totalProcesses = 360
        let entries = makeMockEntries(count: totalProcesses)
        let expectedTopPIDs = Set(
            ProcessMetricsCalculator.rankedEntries(from: entries, category: .cpu).map(\.pid)
        )
        XCTAssertEqual(expectedTopPIDs.count, ProcessMetricsCalculator.defaultTopLimit)

        var cache = ProcessMetadataCache<String>()
        var queriedPIDs: [Int32] = []
        let now = ContinuousClock.now

        let result = ProcessMetricsCalculator.rankAndEnrich(
            from: entries,
            category: .cpu,
            cache: &cache,
            now: now
        ) { entry in
            queriedPIDs.append(entry.pid)
            return ProcessAppMetadata(
                localizedName: "App \(entry.pid)",
                bundleIdentifier: "com.example.app.\(entry.pid)",
                icon: "icon-\(entry.pid)"
            )
        }

        XCTAssertEqual(result.entries.count, ProcessMetricsCalculator.defaultTopLimit)
        XCTAssertLessThanOrEqual(queriedPIDs.count, ProcessMetricsCalculator.defaultTopLimit)
        XCTAssertEqual(Set(queriedPIDs), expectedTopPIDs, "Enrichment must never scan non-visible PIDs")
        XCTAssertEqual(result.rawNamesByPID.count, ProcessMetricsCalculator.defaultTopLimit)
        for entry in result.entries {
            XCTAssertEqual(cache.icon(for: entry.pid, now: now), "icon-\(entry.pid)")
            XCTAssertNotNil(result.rawNamesByPID[entry.pid])
        }
    }

    func testMetadataCacheReusesValidEntriesAndEvictsOnPIDReuseOrTTLExpiry() {
        var cache = ProcessMetadataCache<String>(capacity: 128, ttl: .seconds(300))
        let t0 = ContinuousClock.now

        let originalEntry = ProcessUsageEntry(
            pid: 4242,
            name: "demo_worker",
            startAbsTime: 100_000,
            cpuPercent: 55.0,
            memoryBytes: 512_000_000,
            isCurrentUserOwned: true
        )

        var lookupCount = 0
        let first = ProcessMetricsCalculator.rankAndEnrich(
            from: [originalEntry],
            category: .cpu,
            cache: &cache,
            now: t0
        ) { _ in
            lookupCount += 1
            return ProcessAppMetadata(
                localizedName: "Demo Worker v1",
                bundleIdentifier: "com.example.demo1",
                icon: "icon-v1"
            )
        }
        XCTAssertEqual(lookupCount, 1)
        XCTAssertEqual(first.entries.first?.name, "Demo Worker v1")
        XCTAssertEqual(cache.icon(for: 4242, now: t0), "icon-v1")

        // Within TTL with identical (pid, rawName, startAbsTime) -> 0 lookups.
        let t1 = t0.advanced(by: .seconds(60))
        let second = ProcessMetricsCalculator.rankAndEnrich(
            from: [originalEntry],
            category: .cpu,
            cache: &cache,
            now: t1
        ) { _ in
            lookupCount += 1
            return ProcessAppMetadata(localizedName: "ShouldNotBeCalled", icon: "wrong")
        }
        XCTAssertEqual(lookupCount, 1)
        XCTAssertEqual(second.entries.first?.name, "Demo Worker v1")
        XCTAssertEqual(cache.icon(for: 4242, now: t1), "icon-v1")

        // Reused PID with different startAbsTime (even same rawName) -> evicts and re-fetches.
        let reusedPIDStartTime = ProcessUsageEntry(
            pid: 4242,
            name: "demo_worker",
            startAbsTime: 200_000,
            cpuPercent: 55.0,
            memoryBytes: 512_000_000,
            isCurrentUserOwned: true
        )
        let third = ProcessMetricsCalculator.rankAndEnrich(
            from: [reusedPIDStartTime],
            category: .cpu,
            cache: &cache,
            now: t1
        ) { _ in
            lookupCount += 1
            return ProcessAppMetadata(
                localizedName: "Demo Worker v2",
                bundleIdentifier: "com.example.demo2",
                icon: "icon-v2"
            )
        }
        XCTAssertEqual(lookupCount, 2)
        XCTAssertEqual(third.entries.first?.name, "Demo Worker v2")
        XCTAssertEqual(cache.icon(for: 4242, now: t1), "icon-v2")

        // Reused PID with different rawName -> evicts and re-fetches.
        let reusedPIDRawName = ProcessUsageEntry(
            pid: 4242,
            name: "other_binary",
            startAbsTime: 200_000,
            cpuPercent: 55.0,
            memoryBytes: 512_000_000,
            isCurrentUserOwned: true
        )
        let fourth = ProcessMetricsCalculator.rankAndEnrich(
            from: [reusedPIDRawName],
            category: .cpu,
            cache: &cache,
            now: t1
        ) { _ in
            lookupCount += 1
            return ProcessAppMetadata(
                localizedName: "Other App",
                bundleIdentifier: "com.example.other",
                icon: "icon-other"
            )
        }
        XCTAssertEqual(lookupCount, 3)
        XCTAssertEqual(fourth.entries.first?.name, "Other App")
        XCTAssertEqual(cache.icon(for: 4242, now: t1), "icon-other")

        // After TTL expires -> icon(for:) returns nil and rankAndEnrich re-fetches.
        let tExpired = t1.advanced(by: .seconds(301))
        XCTAssertNil(cache.icon(for: 4242, now: tExpired))
        let fifth = ProcessMetricsCalculator.rankAndEnrich(
            from: [reusedPIDRawName],
            category: .cpu,
            cache: &cache,
            now: tExpired
        ) { _ in
            lookupCount += 1
            return ProcessAppMetadata(
                localizedName: "Other App Refreshed",
                bundleIdentifier: "com.example.other",
                icon: "icon-refreshed"
            )
        }
        XCTAssertEqual(lookupCount, 4)
        XCTAssertEqual(fifth.entries.first?.name, "Other App Refreshed")
        XCTAssertEqual(cache.icon(for: 4242, now: tExpired), "icon-refreshed")
    }

    func testMetadataCacheEnforcesBoundedLRUCapacity() {
        var cache = ProcessMetadataCache<String>(capacity: 3, ttl: .seconds(300))
        let now = ContinuousClock.now

        cache.store(ProcessAppMetadata(localizedName: "One", icon: "1"), pid: 1, rawName: "p1", startAbsTime: 1, now: now)
        cache.store(ProcessAppMetadata(localizedName: "Two", icon: "2"), pid: 2, rawName: "p2", startAbsTime: 2, now: now)
        cache.store(ProcessAppMetadata(localizedName: "Three", icon: "3"), pid: 3, rawName: "p3", startAbsTime: 3, now: now)
        XCTAssertEqual(cache.count, 3)

        // Touch PID 1 so PID 2 becomes least recently used.
        XCTAssertEqual(cache.lookup(pid: 1, rawName: "p1", startAbsTime: 1, now: now)?.localizedName, "One")

        // Inserting PID 4 must evict PID 2, keeping 1, 3, 4.
        cache.store(ProcessAppMetadata(localizedName: "Four", icon: "4"), pid: 4, rawName: "p4", startAbsTime: 4, now: now)
        XCTAssertEqual(cache.count, 3)
        XCTAssertNil(cache.lookup(pid: 2, rawName: "p2", startAbsTime: 2, now: now))
        XCTAssertEqual(cache.lookup(pid: 1, rawName: "p1", startAbsTime: 1, now: now)?.localizedName, "One")
        XCTAssertEqual(cache.lookup(pid: 3, rawName: "p3", startAbsTime: 3, now: now)?.localizedName, "Three")
        XCTAssertEqual(cache.lookup(pid: 4, rawName: "p4", startAbsTime: 4, now: now)?.localizedName, "Four")
    }

    func testRankAndEnrichPreservesDeterministicTieBreakingAfterLocalization() {
        let entries = [
            ProcessUsageEntry(pid: 102, name: "a_raw_binary", startAbsTime: 10, cpuPercent: 25.0),
            ProcessUsageEntry(pid: 101, name: "b_raw_binary", startAbsTime: 20, cpuPercent: 25.0)
        ]

        var cache = ProcessMetadataCache<String>()
        let result = ProcessMetricsCalculator.rankAndEnrich(
            from: entries,
            category: .cpu,
            cache: &cache
        ) { entry in
            switch entry.pid {
            case 101:
                ProcessAppMetadata(localizedName: "Alpha App", bundleIdentifier: "com.example.alpha")
            case 102:
                ProcessAppMetadata(localizedName: "Zeta App", bundleIdentifier: "com.example.zeta")
            default:
                ProcessAppMetadata()
            }
        }

        XCTAssertEqual(result.entries.map(\.pid), [101, 102])
        XCTAssertEqual(result.entries.map(\.name), ["Alpha App", "Zeta App"])
        XCTAssertEqual(result.rawNamesByPID[101], "b_raw_binary")
        XCTAssertEqual(result.rawNamesByPID[102], "a_raw_binary")
    }

    func testBeforeAndAfterBenchmarkOn500ProcessSnapshot() {
        let entries = makeMockEntries(count: 500)
        let now = ContinuousClock.now

        // Baseline ("before"): enriching every OS PID before ranking.
        var beforeLookupCount = 0
        let beforeStart = ContinuousClock.now
        var beforeEnriched: [ProcessUsageEntry] = []
        beforeEnriched.reserveCapacity(entries.count)
        for entry in entries {
            beforeLookupCount += 1
            let displayName = "Localized \(entry.name)"
            beforeEnriched.append(entry.replacingMetadata(name: displayName, bundleIdentifier: "com.example.\(entry.pid)"))
        }
        let beforeTop = ProcessMetricsCalculator.rankedEntries(from: beforeEnriched, category: .cpu)
        let beforeElapsed = beforeStart.duration(to: .now)

        // Optimized ("after"): rank top 12 first, then bounded cached enrichment.
        var cache = ProcessMetadataCache<String>()
        var afterColdLookupCount = 0
        let afterColdStart = ContinuousClock.now
        let afterColdResult = ProcessMetricsCalculator.rankAndEnrich(
            from: entries,
            category: .cpu,
            cache: &cache,
            now: now
        ) { entry in
            afterColdLookupCount += 1
            return ProcessAppMetadata(
                localizedName: "Localized \(entry.name)",
                bundleIdentifier: "com.example.\(entry.pid)",
                icon: "icon-\(entry.pid)"
            )
        }
        let afterColdElapsed = afterColdStart.duration(to: .now)

        // Warm cache ("after warm"): 0 lookups on reopen/refresh within TTL.
        var afterWarmLookupCount = 0
        let afterWarmResult = ProcessMetricsCalculator.rankAndEnrich(
            from: entries,
            category: .cpu,
            cache: &cache,
            now: now.advanced(by: .seconds(5))
        ) { entry in
            afterWarmLookupCount += 1
            return ProcessAppMetadata(localizedName: "Localized \(entry.name)")
        }

        XCTAssertEqual(beforeLookupCount, 500)
        XCTAssertEqual(afterColdLookupCount, ProcessMetricsCalculator.defaultTopLimit)
        XCTAssertEqual(afterWarmLookupCount, 0)
        XCTAssertEqual(afterColdResult.entries, beforeTop)
        XCTAssertEqual(afterWarmResult.entries, beforeTop)
        print(
            "BENCH process-enrichment-500 before_lookups=\(beforeLookupCount) after_cold_lookups=\(afterColdLookupCount) "
                + "after_warm_lookups=\(afterWarmLookupCount) before_ms=\(milliseconds(beforeElapsed)) "
                + "after_cold_ms=\(milliseconds(afterColdElapsed))"
        )
    }

    private func makeMockEntries(count: Int) -> [ProcessUsageEntry] {
        var result: [ProcessUsageEntry] = []
        result.reserveCapacity(count)
        for index in 1...count {
            let pid = Int32(1000 + index)
            let name = String(format: "proc_%03d", index)
            let startAbsTime = UInt64(index) * 1000
            let cpuPercent = Double(index) * 0.25
            let memoryBytes = UInt64(count - index + 1) * 1_000_000
            let diskRead = Double(index % 25) * 10_000
            let diskWrite = Double(index % 17) * 5_000
            let netDown = Double(index % 30) * 2_000
            let netUp = Double(index % 19) * 1_000
            result.append(
                ProcessUsageEntry(
                    pid: pid,
                    name: name,
                    startAbsTime: startAbsTime,
                    cpuPercent: cpuPercent,
                    memoryBytes: memoryBytes,
                    diskReadBytesPerSec: diskRead,
                    diskWriteBytesPerSec: diskWrite,
                    networkDownBytesPerSec: netDown,
                    networkUpBytesPerSec: netUp,
                    isCurrentUserOwned: true
                )
            )
        }
        return result
    }

    private func milliseconds(_ duration: Duration) -> String {
        let parts = duration.components
        let ms = Double(parts.seconds) * 1000.0 + Double(parts.attoseconds) / 1e15
        return String(format: "%.3f", ms)
    }
}
