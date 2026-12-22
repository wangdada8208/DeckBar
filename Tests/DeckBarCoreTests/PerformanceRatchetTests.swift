import DeckBarCore
import Foundation
#if os(macOS)
import Observation
#endif
import XCTest

final class PerformanceRatchetTests: XCTestCase, @unchecked Sendable {
    func testHotPaths() throws {
        let metrics = Set(MenuBarMetric.allCases)
        let previous = (0..<16).map { CPUCoreTicks(coreID: $0, cluster: .performance, user: 100, system: 100, idle: 200, nice: 0) }
        let current = (0..<16).map { CPUCoreTicks(coreID: $0, cluster: .performance, user: 110, system: 100, idle: 210, nice: 0) }
        let usb = Data(#"{"SPUSBDataType":[{"_items":[{"_name":"Disk","location_id":"0x00100000","device_speed":"Up to 10 Gb/s"}]}]}"#.utf8)
        try measurePath("menu", count: 3000, limit: .milliseconds(100), expected: "CPU 50% ↓1.5K MEM 40% 52° AI 80%".utf8.count * 3000) { _ in
            MenuBarSummaryFormatter.text(input: .init(cpuFraction: 0.5, networkDownBytesPerSecond: 1500, memoryFraction: 0.4, temperatureCelsius: 52, quotaRemainingPercent: 80), enabledMetrics: metrics).utf8.count
        }
        try measurePath("cpu", count: 3000, limit: .milliseconds(100), expected: 16 * 3000) { _ in
            CPUUsageCalculator.calculate(previous: previous, current: current)?.perCore.count ?? 0
        }
        try measurePath("format", count: 3000, limit: .milliseconds(100), expected: 8 * 3000) { _ in
            TelemetryFormatting.bytesPerSecond(1500).utf8.count
        }
        try measurePath("usb", count: 400, limit: .milliseconds(200), expected: 400) { _ in
            try UsbCSystemProfilerParser.parse(data: usb).usbDevices.count
        }
    }

    func testIORegistryAndHIDParserHotPaths() throws {
        let ioRegistryTree = Self.makeLargeIORegistryTree()
        let hidDevices = Self.makeLargeHIDDeviceList()

        try measurePath("ioreg-parse", count: 10, limit: .milliseconds(500), expected: 10 * 13) { _ in
            let parsed = UsbCIORegistryParser.parseProperties(ioRegistryTree)
            return parsed.powerAdapters.count
                + parsed.usbDevices.count
                + parsed.typeCPhys.count
                + parsed.thunderboltPorts.count
        }

        try measurePath("hid-parse", count: 80, limit: .milliseconds(500), expected: 80 * 4) { _ in
            BluetoothBatteryParser.parseIOKitHIDDevices(hidDevices).count
        }
    }

    @MainActor
    func testBrightnessRespondsWhileUSBAndQuotaAreCollecting() async throws {
        let display = sampleDisplay()
        let backend = MockDisplayBackend(displays: [display])
        let usbStarted = AsyncStream<Void>.makeStream()
        let quotaStarted = AsyncStream<Void>.makeStream()
        let usb = SlowUSB(started: usbStarted.continuation)
        let quota = SlowQuota(started: quotaStarted.continuation)
        let coordinator = DeckBarCoordinator(
            displayBackend: backend,
            telemetryBackend: MockTelemetryBackend(snapshot: telemetrySample()),
            powerBackend: MockPowerBackend(battery: BatteryStatus(percentage: nil, isCharging: false, isOnACPower: true)),
            usbCInspector: UsbCInspectorService(backend: usb),
            agentQuotaHub: AgentQuotaHub(providers: [quota]),
            initialState: DeckBarState(displays: [display])
        )
        async let ports = coordinator.refreshUsbCPorts()
        async let quotas = coordinator.refreshAgentQuota()
        var usbIterator = usbStarted.stream.makeAsyncIterator()
        var quotaIterator = quotaStarted.stream.makeAsyncIterator()
        _ = await usbIterator.next()
        _ = await quotaIterator.next()

        let start = ContinuousClock.now
        try await coordinator.setBrightness(.one, for: display.id)
        let elapsed = start.duration(to: .now)
        XCTAssertLessThan(elapsed, .milliseconds(20))
        let writes = await backend.brightnessWrites
        XCTAssertEqual(writes.map { $0.1 }, [.one])
        let parts = elapsed.components
        print("PERF interaction \(Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15) \(writes.count)")
        let (_, results) = await (ports, quotas)
        XCTAssertEqual(results.map(\.id), ["fixture"])
    }

    #if !DECKBAR_BASELINE
    @MainActor
    func testRapidBrightnessDragCoalescesAndWritesFinalValue() async {
        let writer = LatestValueWriter<DisplayID, NormalizedLevel>()
        let display = sampleDisplay()
        var writes: [NormalizedLevel] = []

        let writeStarted = AsyncStream<Void>.makeStream()
        let dragCompleted = AsyncStream<Void>.makeStream()
        let write: @MainActor (DisplayID, NormalizedLevel) async -> Bool = { _, value in
            if writes.isEmpty {
                writeStarted.continuation.yield(())
                writeStarted.continuation.finish()
                var completion = dragCompleted.stream.makeAsyncIterator()
                _ = await completion.next()
            }
            try? await Task.sleep(for: .milliseconds(20))
            writes.append(value)
            return true
        }
        writer.submit(NormalizedLevel(0.02), for: display.id, write: write)
        var started = writeStarted.stream.makeAsyncIterator()
        _ = await started.next()
        for index in 2...50 {
            writer.submit(NormalizedLevel(Double(index) / 50), for: display.id, write: write)
        }
        dragCompleted.continuation.yield(())
        dragCompleted.continuation.finish()

        await writer.waitUntilIdle()
        XCTAssertLessThanOrEqual(writes.count, 5)
        XCTAssertEqual(writes.last, .one)
        XCTAssertTrue(zip(writes, writes.dropFirst()).allSatisfy { $0.0.value < $0.1.value })
        print("RATCHET brightness writes \(writes.count)/50")
    }

    @MainActor
    func testTelemetryLeavesDisplayAndStableMenuTitleAlone() async {
        let displays = DisplayPresentationList()
        let title = MenuBarTitle()
        let display = sampleDisplay()
        displays.apply([display])
        title.apply("CPU 42%")
        let originalCard = displays.cards[0]
        var displayChanges = 0
        var titleChanges = 0
        #if os(macOS)
        let observedDisplayChanges = ObservationCount()
        let observedTitleChanges = ObservationCount()
        withObservationTracking {
            _ = displays.cards[0].item
        } onChange: { observedDisplayChanges.record() }
        withObservationTracking {
            _ = title.text
        } onChange: { observedTitleChanges.record() }

        #endif

        for offset in 0..<20 {
            let snapshot = telemetrySample(offset: offset)
            displays.apply([display])
            if originalCard !== displays.cards[0] || originalCard.item != display { displayChanges += 1 }
            if title.apply(MenuBarSummaryFormatter.text(input: .init(cpuFraction: snapshot.cpuTotal), enabledMetrics: [.cpu])) {
                titleChanges += 1
            }
        }
        XCTAssertEqual(displayChanges, 0)
        XCTAssertEqual(titleChanges, 0)
        #if os(macOS)
        XCTAssertEqual(observedDisplayChanges.value, 0)
        XCTAssertEqual(observedTitleChanges.value, 0)
        #endif
        XCTAssertEqual(title.text, "CPU 42%")
        print("RATCHET stable title \(titleChanges)/20 display \(displayChanges)/20")
    }

    #endif

    private func sampleDisplay() -> DisplayItem {
        DisplayItem(id: DisplayID(1), name: "Display", isBuiltIn: true, isOnline: true,
                    controlMode: .appleNative, brightness: .zero, volume: nil, isMuted: false)
    }

    private func telemetrySample(offset: Int = 0) -> SystemSnapshot {
        SystemSnapshot(timestamp: Date(timeIntervalSince1970: Double(offset)), cpuTotal: 0.42,
                       cpuPerformanceCores: nil, cpuEfficiencyCores: nil, memoryUsedBytes: 4,
                       memoryTotalBytes: 8, memoryPressure: .normal, diskFreeBytes: 0,
                       diskReadBytesPerSec: 0, diskWriteBytesPerSec: 0, cpuTempCelsius: nil,
                       fanRpm: [], systemPowerWatts: nil, netDownBytesPerSec: 0, netUpBytesPerSec: 0)
    }

    private func measurePath(_ name: String, count: Int, limit: Duration, expected: Int, work: (Int) throws -> Int) throws {
        _ = try work(0)
        let start = ContinuousClock.now
        var checksum = 0
        for index in 0..<count { checksum += try work(index) }
        let elapsed = start.duration(to: .now)
        XCTAssertEqual(checksum, expected, name)
        XCTAssertLessThan(elapsed, limit, name)
        let parts = elapsed.components
        print("PERF \(name) \(Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15) \(checksum)")
    }

    private static func makeLargeIORegistryTree() -> [[String: Any]] {
        var nodes: [[String: Any]] = [
            [
                "IOServiceClass": "AppleARMPMUCharger",
                "PortNumber": 1,
                "AdapterDetails": [
                    "Watts": 100,
                    "Voltage": 20000,
                    "Current": 5000,
                    "Description": "100W USB-C Power Adapter",
                    "IsWireless": false
                ]
            ]
        ]

        for port in 1...4 {
            nodes.append([
                "IOServiceClass": "IOUSBHostDevice",
                "USB Product Name": "USB-C External SSD \(port)",
                "Device Speed": 4,
                "locationID": (port << 20) | 0x00100000,
                "idVendor": "0x04e8",
                "idProduct": "0x61f\(port)",
                "bcdDevice": 256,
                "bDeviceClass": 0,
                "bMaxPacketSize0": 9,
                "kUSBCurrentConfiguration": 1
            ])
            nodes.append([
                "IOServiceClass": "AppleT8132TypeCPhy",
                "IORegistryEntryName": "AppleT8132TypeCPhy@\(port - 1)",
                "SupportedProtocols": "USB4, Thunderbolt 4",
                "PowerRole": port == 1 ? "Source" : "Sink",
                "IOMatchCategory": "IODefaultMatchCategory",
                "IOProviderClass": "AppleARMIODevice"
            ])
            nodes.append([
                "IOServiceClass": "IOThunderboltPort",
                "receptacle_id": "\(port)",
                "current_speed_key": "40Gb/s",
                "link_status": "connected",
                "device_name": "Thunderbolt Dock \(port)",
                "ThunderboltVersion": "Thunderbolt 4",
                "Adapter Type": 1
            ])
        }

        for index in 0..<80 {
            var dict: [String: Any] = [
                "IOServiceClass": "IOPlatformExpertDevice",
                "IORegistryEntryName": "UnrelatedNode\(index)",
                "IOProviderClass": "IOService",
                "IOMatchCategory": "IODefaultMatchCategory",
                "CFBundleIdentifier": "com.apple.driver.AppleSynthetic\(index)",
                "IOProbeScore": 1000 + index,
                "IORegistryEntryID": 4_294_967_296 + index
            ]
            for prop in 0..<18 {
                dict["SyntheticProperty_\(prop)_Key"] = "value-\(index)-\(prop)"
            }
            nodes.append(dict)
        }

        return nodes
    }

    private static func makeLargeHIDDeviceList() -> [[String: Any]] {
        var devices: [[String: Any]] = [
            [
                "Product": "Magic Mouse",
                "Transport": "Bluetooth",
                "DeviceAddress": "AA-BB-CC-DD-EE-01",
                "BatteryPercent": 72,
                "BatteryStatusFlags": 0,
                "PrimaryUsagePage": 0x01,
                "PrimaryUsage": 0x02
            ],
            [
                "Product": "Magic Keyboard",
                "Transport": "Bluetooth Low Energy",
                "DeviceAddress": "AA-BB-CC-DD-EE-02",
                "BatteryPercent": 45,
                "BatteryStatusFlags": 1,
                "PrimaryUsagePage": 0x01,
                "PrimaryUsage": 0x06
            ],
            [
                "Product": "Magic Trackpad",
                "Transport": "Bluetooth",
                "DeviceAddress": "AA-BB-CC-DD-EE-03",
                "BatteryPercent": 88,
                "Charging": false,
                "PrimaryUsagePage": 0x0D,
                "PrimaryUsage": 0x05
            ],
            [
                "Product": "TrackBall",
                "SerialNumber": "SN-9X2-QP11",
                "BatteryPercent": 61,
                "PrimaryUsagePage": 0x01,
                "PrimaryUsage": 0x02
            ]
        ]

        for index in 0..<40 {
            var usbDict: [String: Any] = [
                "Transport": "USB",
                "Product": "USB Receiver \(index)",
                "VendorID": 0x046d,
                "ProductID": 0xc52b + index,
                "LocationID": 0x14100000 + index,
                "PrimaryUsagePage": 0x01,
                "PrimaryUsage": 0x06,
                "SerialNumber": "001122334455",
                "BatteryPercent": 90
            ]
            for prop in 0..<14 {
                usbDict["HIDReportDescriptorProp_\(prop)"] = prop * index
            }
            devices.append(usbDict)
        }

        for index in 0..<30 {
            var internalDict: [String: Any] = [
                "Transport": index.isMultiple(of: 2) ? "SPI" : "I2C",
                "Product": "Apple Internal Sensor \(index)",
                "Built-In": true,
                "PrimaryUsagePage": 0xFF00,
                "PrimaryUsage": index + 1
            ]
            for prop in 0..<14 {
                internalDict["InternalHIDAttribute_\(prop)"] = "attr-\(prop)"
            }
            devices.append(internalDict)
        }

        for index in 0..<10 {
            devices.append([
                "Product": index.isMultiple(of: 2) ? "USB Dock Audio \(index)" : "Generic HID \(index)",
                "SerialNumber": "SN-\(index)-ZZ",
                "BatteryPercent": index.isMultiple(of: 2) ? 80 : 255
            ])
        }

        return devices
    }
}


private struct SlowUSB: UsbCBackend {
    let started: AsyncStream<Void>.Continuation
    let hardwareEvents = AsyncStream<UsbCHardwareEvent> { $0.finish() }

    func collectSnapshot() async throws -> UsbCInspectionInput {
        started.yield(())
        started.finish()
        try await Task.sleep(for: .milliseconds(300))
        return UsbCInspectionInput()
    }
}

private struct SlowQuota: AgentQuotaProvider {
    let started: AsyncStream<Void>.Continuation
    let providerID = "fixture"
    let displayName = "Fixture"
    func isInstalledLocally() -> Bool { true }

    func fetchQuota() async -> AgentQuotaSnapshot {
        started.yield(())
        started.finish()
        try? await Task.sleep(for: .milliseconds(300))
        return AgentQuotaSnapshot(id: providerID, displayName: displayName, status: .ok,
                                  remainingPercent: 80, usageSummary: "80%", resetsAt: nil, updatedAt: Date())
    }
}

#if os(macOS)
private final class ObservationCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func record() { lock.withLock { count += 1 } }
}
#endif
