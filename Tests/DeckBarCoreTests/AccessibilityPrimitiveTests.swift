import Foundation
import XCTest
@testable import DeckBarCore

final class AccessibilityPrimitiveTests: XCTestCase {
    func testMemoryBreakdownFormatsAllMemoryCategories() {
        let breakdown = MemoryBreakdown(
            internalPages: 500_000,
            purgeablePages: 100_000,
            wiredPages: 250_000,
            compressedPages: 125_000,
            externalPages: 150_000,
            pageSize: 4096
        )
        let formatted = TelemetryFormatting.memoryBreakdown(breakdown)
        XCTAssertTrue(formatted.contains("应用 "))
        XCTAssertTrue(formatted.contains("固定 "))
        XCTAssertTrue(formatted.contains("压缩 "))
        XCTAssertTrue(formatted.contains("缓存 "))
        XCTAssertEqual(TelemetryFormatting.memoryBreakdown(nil), "")
    }

    func testDiskBreakdownFormatsImmediateAndPurgeableSpace() {
        let withImmediate = SystemSnapshot(
            timestamp: Date(),
            cpuTotal: 0.2,
            cpuPerformanceCores: nil,
            cpuEfficiencyCores: nil,
            memoryUsedBytes: 1_000,
            memoryTotalBytes: 2_000,
            memoryPressure: .normal,
            diskFreeBytes: 120_000_000_000,
            diskReadBytesPerSec: 0,
            diskWriteBytesPerSec: 0,
            cpuTempCelsius: nil,
            fanRpm: [],
            systemPowerWatts: nil,
            netDownBytesPerSec: 0,
            netUpBytesPerSec: 0,
            memoryBreakdown: nil,
            diskImmediatelyAvailableBytes: 80_000_000_000
        )
        XCTAssertEqual(
            TelemetryFormatting.diskBreakdown(withImmediate),
            "立即可用 80.0 GB · 预计额外可用 40.0 GB"
        )

        let withoutImmediate = SystemSnapshot(
            timestamp: Date(),
            cpuTotal: 0.2,
            cpuPerformanceCores: nil,
            cpuEfficiencyCores: nil,
            memoryUsedBytes: 1_000,
            memoryTotalBytes: 2_000,
            memoryPressure: .normal,
            diskFreeBytes: 120_000_000_000,
            diskReadBytesPerSec: 0,
            diskWriteBytesPerSec: 0,
            cpuTempCelsius: nil,
            fanRpm: [],
            systemPowerWatts: nil,
            netDownBytesPerSec: 0,
            netUpBytesPerSec: 0
        )
        XCTAssertEqual(
            TelemetryFormatting.diskBreakdown(withoutImmediate),
            "系统估计可供重要用途使用的空间"
        )
    }

    func testUIPrimitivesEnforceAccessibleLabelsAndNoEmptyToggleLabels() throws {
        let uiDirectory = packageRootURL().appendingPathComponent("Sources/DeckBarMacOS/UI")
        let files = try FileManager.default.contentsOfDirectory(
            at: uiDirectory,
            includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == "swift" }
        XCTAssertFalse(files.isEmpty)

        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(
                source.contains("Toggle(\"\",") || source.contains("Toggle(\"\" ,"),
                "Found unlabeled empty-string Toggle in \(file.lastPathComponent)"
            )
        }

        let themeSource = try String(
            contentsOf: uiDirectory.appendingPathComponent("DeckBarTheme.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(themeSource.contains("struct DeckBarSwitch: View"))
        XCTAssertTrue(themeSource.contains("let accessibilityLabel: String"))
        XCTAssertTrue(themeSource.contains("struct DeckBarIconButton: View"))
        XCTAssertTrue(themeSource.contains(".accessibilityLabel(accessibilityLabel)"))
        XCTAssertTrue(themeSource.contains("struct DeckBarLabeledSlider: View"))
        XCTAssertTrue(themeSource.contains("struct DeckBarLabeledField<Field: View>: View"))

        let drilldownSource = try String(
            contentsOf: uiDirectory.appendingPathComponent("SystemProcessDrilldownView.swift"),
            encoding: .utf8
        )
        XCTAssertFalse(
            drilldownSource.contains("canTerminate && (isHovered || isArmed)"),
            "Process termination button must remain visible without requiring hover"
        )
        XCTAssertTrue(drilldownSource.contains(".accessibilityLabel(isArmed ? \"确认结束 \\(entry.name)\" : \"结束 \\(entry.name)\")"))

        let systemTabSource = try String(
            contentsOf: uiDirectory.appendingPathComponent("SystemTabView.swift"),
            encoding: .utf8
        )
        XCTAssertFalse(systemTabSource.contains(".help(memoryDetails("))
        XCTAssertFalse(systemTabSource.contains(".help(diskDetails("))
        XCTAssertTrue(systemTabSource.contains("accessibilityValueText:"))

        let quotaTabSource = try String(
            contentsOf: uiDirectory.appendingPathComponent("AgentQuotaTabView.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(quotaTabSource.contains("ToggleStyle"))
        XCTAssertTrue(quotaTabSource.contains(".accessibilityRepresentation"))
    }

    private func packageRootURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }
}
