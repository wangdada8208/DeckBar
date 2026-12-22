import DeckBarCore
import Foundation
import XCTest

final class ProcessActivityTests: XCTestCase {
    func testCategoryMetadataAndSymbolsCoverAllFourDimensions() {
        XCTAssertEqual(SystemMetricCategory.allCases, [.cpu, .network, .memory, .disk])
        XCTAssertEqual(SystemMetricCategory.cpu.symbolName, "cpu")
        XCTAssertEqual(SystemMetricCategory.network.symbolName, "network")
        XCTAssertEqual(SystemMetricCategory.memory.symbolName, "memorychip")
        XCTAssertEqual(SystemMetricCategory.disk.symbolName, "internaldrive")

        for category in SystemMetricCategory.allCases {
            XCTAssertFalse(category.detailTitle.isEmpty)
            XCTAssertFalse(category.shortTitle.isEmpty)
            XCTAssertFalse(category.detailTitle.isEmpty)
            XCTAssertFalse(category.samplingMessage.isEmpty)
            XCTAssertFalse(category.emptyStateTitle.isEmpty)
            XCTAssertFalse(category.emptyStateMessage.isEmpty)
        }
    }

    func testRankedEntriesFiltersZeroCapsToTopTwelveAndBreaksTiesDeterministically() {
        var entries: [ProcessUsageEntry] = (1...16).map { (index: Int) -> ProcessUsageEntry in
            let factor = Double(index)
            return ProcessUsageEntry(
                pid: Int32(100 + index),
                name: "App-\(index)",
                cpuPercent: factor * 3.0,
                memoryBytes: UInt64(index) * 10_000_000,
                diskReadBytesPerSec: factor * 1024,
                diskWriteBytesPerSec: factor * 512,
                networkDownBytesPerSec: factor * 2048,
                networkUpBytesPerSec: factor * 256,
                isCurrentUserOwned: true
            )
        }
        entries.append(
            ProcessUsageEntry(pid: 999, name: "IdleApp", cpuPercent: 0, memoryBytes: 0, isCurrentUserOwned: true))
        entries.append(ProcessUsageEntry(pid: 50, name: "beta", cpuPercent: 48.0, isCurrentUserOwned: true))
        entries.append(ProcessUsageEntry(pid: 40, name: "Alpha", cpuPercent: 48.0, isCurrentUserOwned: true))
        entries.append(ProcessUsageEntry(pid: 30, name: "Alpha", cpuPercent: 48.0, isCurrentUserOwned: true))

        for category in SystemMetricCategory.allCases {
            let ranked = ProcessMetricsCalculator.rankedEntries(from: entries, category: category)
            XCTAssertLessThanOrEqual(ranked.count, ProcessMetricsCalculator.defaultTopLimit)
            XCTAssertTrue(ranked.allSatisfy { $0.primaryValue(for: category) > 0 })
            XCTAssertFalse(ranked.contains(where: { $0.pid == 999 }))
            for pair in zip(ranked, ranked.dropFirst()) {
                XCTAssertGreaterThanOrEqual(pair.0.primaryValue(for: category), pair.1.primaryValue(for: category))
            }
        }

        let cpuTop = ProcessMetricsCalculator.rankedEntries(from: entries, category: .cpu)
        XCTAssertEqual(cpuTop.prefix(4).map(\.pid), [30, 40, 116, 50])

        let allZero = [ProcessUsageEntry(pid: 10, name: "Idle", cpuPercent: 0, memoryBytes: 0)]
        XCTAssertTrue(ProcessMetricsCalculator.rankedEntries(from: allZero, category: .cpu).isEmpty)
        XCTAssertTrue(ProcessMetricsCalculator.rankedEntries(from: allZero, category: .network).isEmpty)
        XCTAssertTrue(ProcessMetricsCalculator.rankedEntries(from: allZero, category: .disk).isEmpty)
    }

    func testMachTimebaseConversionsHandleIntelAppleSiliconAndLargeTicksSafely() {
        let oneSecondTicks: UInt64 = 1_000_000_000
        XCTAssertEqual(MachTimebase.nanoseconds.seconds(fromTickDelta: oneSecondTicks), 1.0, accuracy: 1e-9)

        // Apple Silicon 24 MHz clock: 24_000_000 ticks * (125 / 3) ns = 1_000_000_000 ns = 1.0 s.
        XCTAssertEqual(MachTimebase.appleSilicon24MHz.seconds(fromTickDelta: 24_000_000), 1.0, accuracy: 1e-9)

        // Guard against invalid timebase denominators and zero ticks.
        XCTAssertEqual(MachTimebase(numer: 125, denom: 0).seconds(fromTickDelta: 1_000), 0)
        XCTAssertEqual(MachTimebase(numer: 0, denom: 3).seconds(fromTickDelta: 1_000), 0)
        XCTAssertEqual(MachTimebase.appleSilicon24MHz.seconds(fromTickDelta: 0), 0)

        // Large UInt64 delta must never trap on integer overflow.
        let hugeDelta = UInt64.max / 2
        let seconds = MachTimebase.appleSilicon24MHz.seconds(fromTickDelta: hugeDelta)
        XCTAssertTrue(seconds.isFinite)
        XCTAssertGreaterThan(seconds, 0)
    }

    func testCPUDiskAndMulticoreCalculationsOnAppleSiliconAndIntel() {
        let prev = [
            RawProcessSample(
                pid: 200,
                name: "Xcode",
                startAbsTime: 1_000,
                cpuUserTicks: 48_000_000,
                cpuSystemTicks: 24_000_000,
                memoryBytes: 2_500_000_000,
                diskReadBytes: 10_000_000,
                diskWriteBytes: 2_000_000,
                isCurrentUserOwned: true
            )
        ]
        // Delta over 2s on Apple Silicon 24MHz:
        // user + system = +72_000_000 ticks = 3.0 CPU seconds over 2.0 wall seconds => 150.0%
        let curr = [
            RawProcessSample(
                pid: 200,
                name: "Xcode",
                startAbsTime: 1_000,
                cpuUserTicks: 96_000_000,
                cpuSystemTicks: 48_000_000,
                memoryBytes: 2_600_000_000,
                diskReadBytes: 58_200_000,
                diskWriteBytes: 8_400_000,
                isCurrentUserOwned: true
            )
        ]

        let entries = ProcessMetricsCalculator.calculateUsageEntries(
            previous: prev,
            current: curr,
            elapsedSeconds: 2.0,
            timebase: .appleSilicon24MHz,
            logicalCPUCount: 8
        )
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].cpuPercent, 150.0, accuracy: 0.001)
        XCTAssertEqual(entries[0].diskReadBytesPerSec, 24_100_000, accuracy: 0.001)
        XCTAssertEqual(entries[0].diskWriteBytesPerSec, 3_200_000, accuracy: 0.001)
        XCTAssertEqual(entries[0].memoryBytes, 2_600_000_000)

        // Single-core cap should clamp to 100%.
        let clamped = ProcessMetricsCalculator.calculateUsageEntries(
            previous: prev,
            current: curr,
            elapsedSeconds: 2.0,
            timebase: .appleSilicon24MHz,
            logicalCPUCount: 1
        )
        XCTAssertEqual(clamped[0].cpuPercent, 100.0, accuracy: 0.001)
    }

    func testCalculateUsageEntriesPropagatesStartAbsTimeIdentity() {
        let sample = RawProcessSample(
            pid: 640,
            name: "Worker",
            startAbsTime: 987_654,
            cpuUserTicks: 0,
            cpuSystemTicks: 0,
            memoryBytes: 123_456,
            diskReadBytes: 0,
            diskWriteBytes: 0,
            isCurrentUserOwned: true
        )
        let entries = ProcessMetricsCalculator.calculateUsageEntries(
            previous: nil,
            current: [sample],
            elapsedSeconds: 1.0,
            timebase: .nanoseconds
        )
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].startAbsTime, 987_654)

        // Enrichment must preserve the identity, and a reused PID
        // (different startAbsTime) must not match the old instance.
        let enriched = entries[0].replacingMetadata(name: "Worker Localized", bundleIdentifier: "com.example.worker")
        XCTAssertEqual(enriched.startAbsTime, 987_654)
        XCTAssertTrue(enriched.hasSameInstanceIdentity(as: entries[0]))

        let reused = ProcessUsageEntry(
            pid: 640,
            name: "Worker",
            startAbsTime: 111_222,
            memoryBytes: 123_456,
            isCurrentUserOwned: true
        )
        XCTAssertFalse(reused.hasSameInstanceIdentity(as: entries[0]))
        XCTAssertFalse(entries[0].hasSameInstanceIdentity(as: reused))

        // No sampled identity on either side: PID equality alone decides.
        let unidentified = ProcessUsageEntry(pid: 640, name: "Worker", isCurrentUserOwned: true)
        XCTAssertNil(unidentified.startAbsTime)
        XCTAssertTrue(unidentified.hasSameInstanceIdentity(as: entries[0]))
    }

    func testPIDReuseCounterRegressionAndInvalidElapsedTimeNeverProduceNegativeOrNaN() {
        let prev = [
            // PID reused via different startAbsTime
            RawProcessSample(
                pid: 301,
                name: "swiftc",
                startAbsTime: 100,
                cpuUserTicks: 100_000_000,
                cpuSystemTicks: 50_000_000,
                memoryBytes: 500_000_000,
                diskReadBytes: 1_000_000,
                diskWriteBytes: 1_000_000
            ),
            // PID reused via name change when startAbsTime is nil
            RawProcessSample(
                pid: 302,
                name: "OldWorker",
                startAbsTime: nil,
                cpuUserTicks: 50_000_000,
                cpuSystemTicks: 0,
                memoryBytes: 100_000_000,
                diskReadBytes: 500_000,
                diskWriteBytes: 500_000
            ),
            // Same process with counter regression / wrap
            RawProcessSample(
                pid: 303,
                name: "WrappedProc",
                startAbsTime: 555,
                cpuUserTicks: 900_000_000,
                cpuSystemTicks: 100_000_000,
                memoryBytes: 200_000_000,
                diskReadBytes: 9_000_000,
                diskWriteBytes: 8_000_000
            )
        ]

        let curr = [
            RawProcessSample(
                pid: 301,
                name: "swiftc",
                startAbsTime: 200,
                cpuUserTicks: 200_000_000,
                cpuSystemTicks: 100_000_000,
                memoryBytes: 64_000_000,
                diskReadBytes: 2_000_000,
                diskWriteBytes: 2_000_000
            ),
            RawProcessSample(
                pid: 302,
                name: "NewWorker",
                startAbsTime: nil,
                cpuUserTicks: 100_000_000,
                cpuSystemTicks: 0,
                memoryBytes: 64_000_000,
                diskReadBytes: 900_000,
                diskWriteBytes: 900_000
            ),
            RawProcessSample(
                pid: 303,
                name: "WrappedProc",
                startAbsTime: 555,
                cpuUserTicks: 100,
                cpuSystemTicks: 50,
                memoryBytes: 200_000_000,
                diskReadBytes: 100,
                diskWriteBytes: 50
            )
        ]

        let entries = ProcessMetricsCalculator.calculateUsageEntries(
            previous: prev,
            current: curr,
            elapsedSeconds: 1.5,
            timebase: .nanoseconds,
            logicalCPUCount: 8
        )
        for entry in entries {
            XCTAssertEqual(entry.cpuPercent, 0)
            XCTAssertEqual(entry.diskReadBytesPerSec, 0)
            XCTAssertEqual(entry.diskWriteBytesPerSec, 0)
            XCTAssertFalse(entry.cpuPercent.isNaN)
        }

        for badDT in [0.0, -1.0, .nan, .infinity] {
            let badEntries = ProcessMetricsCalculator.calculateUsageEntries(
                previous: prev,
                current: prev,
                elapsedSeconds: badDT,
                timebase: .nanoseconds,
                logicalCPUCount: 8
            )
            for entry in badEntries {
                XCTAssertEqual(entry.cpuPercent, 0)
                XCTAssertEqual(entry.diskReadBytesPerSec, 0)
                XCTAssertEqual(entry.diskWriteBytesPerSec, 0)
            }
        }
    }

    func testNettopParserAndNetworkRateDiffIncludingDaemonFallback() {
        let nettopOutput = """
            time,,bytes_in,bytes_out,
            14:00:00.123456,Safari.512,1000,500,
            14:00:00.123456,com.apple.WebKi.513,2000,1000,
            14:00:00.123456,Foo, Bar.514,400,100,
            14:00:00.123456,   192.168.1.1:443<->10.0.0.2:55555,999,999,
            time,,bytes_in,bytes_out,
            14:00:02.123456,Safari.512,1225000,24500,
            14:00:02.123456,com.apple.WebKi.513,1000,2000,
            14:00:02.123456,Foo, Bar.514,1400,500,
            14:00:02.123456,nsurlsessiond.777,409600,20480,
            """

        let snapshots = NettopOutputParser.parseSnapshots(from: nettopOutput)
        XCTAssertEqual(snapshots.count, 2)
        XCTAssertEqual(snapshots[0][512]?.processName, "Safari")
        XCTAssertEqual(snapshots[0][513]?.processName, "com.apple.WebKi")
        XCTAssertEqual(snapshots[0][514]?.processName, "Foo, Bar")
        XCTAssertNil(snapshots[0][443])

        let prevWithDaemon: [Int32: RawProcessNetworkSample] = snapshots[0].merging(
            [777: RawProcessNetworkSample(pid: 777, processName: "nsurlsessiond", bytesIn: 9600, bytesOut: 480)]
        ) { current, _ in current }

        let rates = ProcessMetricsCalculator.calculateNetworkRates(
            previous: prevWithDaemon,
            current: snapshots[1],
            elapsedSeconds: 2.0
        )
        XCTAssertEqual(rates[512]?.downBytesPerSec ?? -1, 612_000, accuracy: 0.001)
        XCTAssertEqual(rates[512]?.upBytesPerSec ?? -1, 12_000, accuracy: 0.001)
        // pid 513 had bytes_in regress (2000 -> 1000), must clamp down to 0 while keeping valid up rate.
        XCTAssertEqual(rates[513]?.downBytesPerSec ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(rates[513]?.upBytesPerSec ?? -1, 500, accuracy: 0.001)
        XCTAssertEqual(rates[777]?.downBytesPerSec ?? -1, 200_000, accuracy: 0.001)

        // Daemon pid 777 missing from libproc user list still surfaces as non-terminatable network entry.
        let usage = ProcessMetricsCalculator.calculateUsageEntries(
            previous: nil,
            current: [
                RawProcessSample(
                    pid: 512,
                    name: "Safari",
                    cpuUserTicks: 0,
                    cpuSystemTicks: 0,
                    memoryBytes: 500_000_000,
                    diskReadBytes: 0,
                    diskWriteBytes: 0,
                    isCurrentUserOwned: true
                )
            ],
            elapsedSeconds: 2.0,
            networkRates: rates,
            networkNames: snapshots[1].mapValues(\.processName)
        )
        let daemon = usage.first(where: { $0.pid == 777 })
        XCTAssertNotNil(daemon)
        XCTAssertEqual(daemon?.name, "nsurlsessiond")
        XCTAssertFalse(daemon?.isCurrentUserOwned ?? true)
        XCTAssertFalse(ProcessSafetyPolicy.canTerminate(daemon!, selfPID: 9999))
    }

    func testNettopParserHandlesNoTimeHeaderAndUnitSuffixes() {
        let text = """
            ,bytes_in,bytes_out
            Dropbox.900,10 KiB,2 MB
            BrokenLine
            Bad.notapid,100,200
            """
        let latest = NettopOutputParser.parseLatestSnapshot(from: text)
        XCTAssertEqual(latest.count, 1)
        XCTAssertEqual(latest[900]?.bytesIn, 10_240)
        XCTAssertEqual(latest[900]?.bytesOut, 2_000_000)
    }

    func testFormattingMatchesDeckBarStandards() {
        XCTAssertEqual(ProcessMetricFormatter.cpuPercent(42.34), "42.3%")
        XCTAssertEqual(ProcessMetricFormatter.cpuPercent(0.04), "<0.1%")
        XCTAssertEqual(ProcessMetricFormatter.cpuPercent(0), "0.0%")
        XCTAssertEqual(ProcessMetricFormatter.cpuPercent(.nan), "0.0%")

        XCTAssertEqual(ProcessMetricFormatter.memoryBytes(1_840_000_000), "1.84 GB")
        XCTAssertEqual(ProcessMetricFormatter.memoryBytes(512_000_000), "512 MB")
        XCTAssertEqual(ProcessMetricFormatter.memoryBytes(850), "850 B")

        XCTAssertEqual(
            ProcessMetricFormatter.diskRates(readBytesPerSec: 24_100_000, writeBytesPerSec: 3_200_000),
            "读 24.1 MB/s · 写 3.2 MB/s"
        )
        XCTAssertEqual(ProcessMetricFormatter.diskRates(readBytesPerSec: 5_000_000, writeBytesPerSec: 0), "读 5.0 MB/s")
        XCTAssertEqual(ProcessMetricFormatter.diskRates(readBytesPerSec: 0, writeBytesPerSec: 3_200_000), "写 3.2 MB/s")
        XCTAssertEqual(ProcessMetricFormatter.diskRates(readBytesPerSec: 0, writeBytesPerSec: 0), "0 B/s")

        XCTAssertEqual(
            ProcessMetricFormatter.networkRates(downBytesPerSec: 612_000, upBytesPerSec: 12_000),
            "↓ 612 KB/s · ↑ 12 KB/s"
        )
        XCTAssertEqual(ProcessMetricFormatter.networkRates(downBytesPerSec: 612_000, upBytesPerSec: 0), "↓ 612 KB/s")
        XCTAssertEqual(ProcessMetricFormatter.networkRates(downBytesPerSec: 0, upBytesPerSec: 12_000), "↑ 12 KB/s")
        XCTAssertEqual(ProcessMetricFormatter.networkRates(downBytesPerSec: 0, upBytesPerSec: 0), "0 B/s")
        XCTAssertEqual(ProcessMetricFormatter.rate(0.2), "1 B/s")
    }

    func testSafetyPolicyProtectsSystemProcessesSelfAndNonOwnedEntries() {
        let selfPID: Int32 = 4242

        XCTAssertFalse(ProcessSafetyPolicy.canTerminate(pid: -1, name: "Any", selfPID: selfPID))
        XCTAssertFalse(ProcessSafetyPolicy.canTerminate(pid: 0, name: "kernel_task", selfPID: selfPID))
        XCTAssertFalse(ProcessSafetyPolicy.canTerminate(pid: 1, name: "launchd", selfPID: selfPID))
        XCTAssertFalse(ProcessSafetyPolicy.canTerminate(pid: selfPID, name: "SomeName", selfPID: selfPID))
        XCTAssertFalse(ProcessSafetyPolicy.canTerminate(pid: 500, name: "  ", selfPID: selfPID))

        let protectedNames = [
            "DeckBar", "DeckBarPowerHelper", "kernel_task", "launchd", "WindowServer",
            "loginwindow", "Finder", "访达", "Dock", "程序坞", "SystemUIServer",
            "bluetoothd", "coreaudiod", "ControlCenter", "NotificationCenter", "mds_stores",
            "WindowManager", "UserNotificationCenter", "pboard", "talagentd", "suggestd",
            "sharingd", "bird", "FileProviderd", "mdworker", "mdworker_shared", "tccd"
        ]
        for name in protectedNames {
            XCTAssertFalse(
                ProcessSafetyPolicy.canTerminate(pid: 500, name: name, selfPID: selfPID),
                "Expected \(name) to be protected"
            )
            XCTAssertFalse(
                ProcessSafetyPolicy.canTerminate(pid: 500, name: "  \(name.uppercased()) ", selfPID: selfPID),
                "Expected case-insensitive \(name) to be protected"
            )
        }

        let protectedBundle = ProcessUsageEntry(
            pid: 601,
            name: "Some Localized App",
            bundleIdentifier: "com.apple.finder",
            isCurrentUserOwned: true
        )
        XCTAssertFalse(ProcessSafetyPolicy.canTerminate(protectedBundle, selfPID: selfPID))

        let otherUserProcess = ProcessUsageEntry(
            pid: 602,
            name: "curl",
            bundleIdentifier: nil,
            isCurrentUserOwned: false
        )
        XCTAssertFalse(ProcessSafetyPolicy.canTerminate(otherUserProcess, selfPID: selfPID))

        let normalUserApp = ProcessUsageEntry(
            pid: 603,
            name: "Safari",
            bundleIdentifier: "com.apple.Safari",
            isCurrentUserOwned: true
        )
        XCTAssertTrue(ProcessSafetyPolicy.canTerminate(normalUserApp, selfPID: selfPID))
    }

    func testSafetyPolicyProtectsNewSessionAgentsByNameBundleAndPath() {
        let selfPID: Int32 = 4242
        for name in ["WindowManager", "pboard", "UserNotificationCenter", "suggestd", "sharingd", "bird"] {
            XCTAssertFalse(
                ProcessSafetyPolicy.canTerminate(pid: 701, name: name, selfPID: selfPID),
                "Expected \(name) to be protected by name"
            )
        }

        let windowManagerBundle = ProcessUsageEntry(
            pid: 702,
            name: "Renamed Helper",
            bundleIdentifier: "com.apple.windowmanager",
            isCurrentUserOwned: true
        )
        XCTAssertFalse(ProcessSafetyPolicy.canTerminate(windowManagerBundle, selfPID: selfPID))

        // Structural fallback: an unknown name/bundle living under
        // /System/Library/ is refused even though no list matches.
        let systemLibraryAgent = ProcessUsageEntry(
            pid: 703,
            name: "SomeAgent",
            bundleIdentifier: nil,
            isCurrentUserOwned: true
        )
        XCTAssertFalse(
            ProcessSafetyPolicy.canTerminate(
                systemLibraryAgent,
                executablePath: "/System/Library/PrivateFrameworks/SomeAgent.framework/SomeAgent",
                selfPID: selfPID
            ))
        XCTAssertTrue(
            ProcessSafetyPolicy.canTerminate(
                systemLibraryAgent,
                executablePath: "/Applications/SomeAgent.app/Contents/MacOS/SomeAgent",
                selfPID: selfPID
            ))
        XCTAssertTrue(
            ProcessSafetyPolicy.canTerminate(
                systemLibraryAgent,
                executablePath: nil,
                selfPID: selfPID
            ))

        // The allowlist keeps genuinely user-quittable system apps viable.
        let safari = ProcessUsageEntry(
            pid: 704,
            name: "Safari",
            bundleIdentifier: "com.apple.Safari",
            isCurrentUserOwned: true
        )
        XCTAssertTrue(
            ProcessSafetyPolicy.canTerminate(
                safari,
                executablePath: "/System/Library/Frameworks/WebKit.framework/.../Safari",
                selfPID: selfPID
            ))

        // P2-6: ordinary system applications and app-bundle binaries are
        // user-quittable even on system volumes; firmlink aliases of
        // /System/Library agents stay refused.
        XCTAssertTrue(
            ProcessSafetyPolicy.canTerminate(
                systemLibraryAgent,
                executablePath: "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal",
                selfPID: selfPID
            ))
        XCTAssertTrue(
            ProcessSafetyPolicy.canTerminate(
                systemLibraryAgent,
                executablePath: "/System/Library/CoreServices/SomeUserApp.app/Contents/MacOS/SomeUserApp",
                selfPID: selfPID
            ))
        XCTAssertFalse(
            ProcessSafetyPolicy.canTerminate(
                systemLibraryAgent,
                executablePath: "/System/Volumes/Data/System/Library/PrivateFrameworks/SomeAgent.framework/SomeAgent",
                selfPID: selfPID
            ))
    }

    func testPropertyInvariantsAcrossRandomizedSamples() {
        var rng = SeededGenerator(seed: 0xD3C4_BA21_2026)
        let selfPID: Int32 = 888

        for _ in 0..<200 {
            let count = Int(rng.nextUInt64() % 24)
            let logicalCores = Int((rng.nextUInt64() % 16) + 1)
            let dt = (Double(rng.nextUInt64() % 5000) / 1000.0) - 0.5  // includes <= 0

            var previous: [RawProcessSample] = []
            var current: [RawProcessSample] = []
            var prevNet: [Int32: RawProcessNetworkSample] = [:]
            var currNet: [Int32: RawProcessNetworkSample] = [:]

            for idx in 0..<count {
                let pid = Int32((rng.nextUInt64() % 200) + 1)
                let names = ["Finder", "Safari", "swift", "DeckBar", "WindowServer", "curl", "Xcode"]
                let prevName = names[Int(rng.nextUInt64() % UInt64(names.count))]
                let currName = names[Int(rng.nextUInt64() % UInt64(names.count))]

                previous.append(
                    RawProcessSample(
                        pid: pid,
                        name: prevName,
                        startAbsTime: rng.nextUInt64() % 3,
                        cpuUserTicks: rng.nextUInt64() % 5_000_000_000,
                        cpuSystemTicks: rng.nextUInt64() % 2_000_000_000,
                        memoryBytes: rng.nextUInt64() % 8_000_000_000,
                        diskReadBytes: rng.nextUInt64() % 1_000_000_000,
                        diskWriteBytes: rng.nextUInt64() % 1_000_000_000,
                        isCurrentUserOwned: (rng.nextUInt64() % 2) == 0
                    )
                )
                current.append(
                    RawProcessSample(
                        pid: pid,
                        name: currName,
                        startAbsTime: rng.nextUInt64() % 3,
                        cpuUserTicks: rng.nextUInt64() % 5_000_000_000,
                        cpuSystemTicks: rng.nextUInt64() % 2_000_000_000,
                        memoryBytes: rng.nextUInt64() % 8_000_000_000,
                        diskReadBytes: rng.nextUInt64() % 1_000_000_000,
                        diskWriteBytes: rng.nextUInt64() % 1_000_000_000,
                        isCurrentUserOwned: (rng.nextUInt64() % 2) == 0
                    )
                )
                prevNet[pid] = RawProcessNetworkSample(
                    pid: pid,
                    processName: prevName,
                    bytesIn: rng.nextUInt64() % 100_000_000,
                    bytesOut: rng.nextUInt64() % 100_000_000
                )
                currNet[pid] = RawProcessNetworkSample(
                    pid: pid,
                    processName: currName,
                    bytesIn: rng.nextUInt64() % 100_000_000,
                    bytesOut: rng.nextUInt64() % 100_000_000
                )
                _ = idx
            }

            let netRates = ProcessMetricsCalculator.calculateNetworkRates(
                previous: prevNet, current: currNet, elapsedSeconds: dt)
            let entries = ProcessMetricsCalculator.calculateUsageEntries(
                previous: previous,
                current: current,
                elapsedSeconds: dt,
                timebase: .appleSilicon24MHz,
                logicalCPUCount: logicalCores,
                networkRates: netRates
            )

            for entry in entries {
                XCTAssertTrue(entry.cpuPercent.isFinite && entry.cpuPercent >= 0)
                XCTAssertLessThanOrEqual(entry.cpuPercent, Double(logicalCores) * 100.0 + 1e-9)
                XCTAssertTrue(entry.diskReadBytesPerSec.isFinite && entry.diskReadBytesPerSec >= 0)
                XCTAssertTrue(entry.diskWriteBytesPerSec.isFinite && entry.diskWriteBytesPerSec >= 0)
                XCTAssertTrue(entry.networkDownBytesPerSec.isFinite && entry.networkDownBytesPerSec >= 0)
                XCTAssertTrue(entry.networkUpBytesPerSec.isFinite && entry.networkUpBytesPerSec >= 0)

                if entry.pid <= 1 || entry.pid == selfPID || !entry.isCurrentUserOwned
                    || ProcessSafetyPolicy.protectedProcessNames.contains(entry.name.lowercased())
                {
                    XCTAssertFalse(ProcessSafetyPolicy.canTerminate(entry, selfPID: selfPID))
                }
            }

            for category in SystemMetricCategory.allCases {
                let ranked = ProcessMetricsCalculator.rankedEntries(from: entries, category: category)
                XCTAssertLessThanOrEqual(ranked.count, ProcessMetricsCalculator.defaultTopLimit)
                for pair in zip(ranked, ranked.dropFirst()) {
                    XCTAssertGreaterThanOrEqual(pair.0.primaryValue(for: category), pair.1.primaryValue(for: category))
                }
                let maxValue = ProcessMetricsCalculator.maxPrimaryValue(in: ranked, category: category)
                for item in ranked {
                    let fraction = ProcessMetricsCalculator.relativeBarFraction(
                        for: item, maxValue: maxValue, category: category)
                    XCTAssertTrue(fraction.isFinite && fraction >= 0 && fraction <= 1)
                }
            }
        }
    }
}

private struct SeededGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func nextUInt64() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
