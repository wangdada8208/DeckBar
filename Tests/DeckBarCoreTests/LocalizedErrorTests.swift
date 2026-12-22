import Foundation
import XCTest
@testable import DeckBarCore

private struct OpaqueTestError: Error {}

private actor FailingDisplayBackend: DisplayBackend {
    let error: Error
    init(error: Error) { self.error = error }
    func listDisplays() async throws -> [DisplayItem] { throw error }
    func setBrightness(_ level: NormalizedLevel, for displayID: DisplayID) async throws { throw error }
    func setVolume(_ level: NormalizedLevel, for displayID: DisplayID) async throws { throw error }
    func setMuted(_ muted: Bool, for displayID: DisplayID) async throws { throw error }
    func setBuiltInPanelSuppressed(_ suppressed: Bool) async throws { throw error }
}

private actor FailingTelemetryBackend: TelemetryBackend {
    let error: Error
    init(error: Error) { self.error = error }
    func captureSnapshot(using profile: TelemetryRateProfile) async throws -> SystemSnapshot { throw error }
}

private actor FailingPowerBackend: PowerBackend {
    let error: Error
    init(error: Error) { self.error = error }
    func setSleepPrevention(_ mode: SleepKeepMode) async throws { throw error }
    func sleepDisplaysKeepingSystemAwake() async throws { throw error }
    func batteryStatus() async throws -> BatteryStatus { throw error }
    func releaseAllAssertions() async throws { throw error }
}

private actor FailingUsbCBackend: UsbCBackend {
    let error: Error
    let hardwareEvents: AsyncStream<UsbCHardwareEvent> = AsyncStream { $0.finish() }
    init(error: Error) { self.error = error }
    func collectSnapshot() async throws -> UsbCInspectionInput { throw error }
}

final class LocalizedErrorTests: XCTestCase {
    private func containsChinese(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
    }

    private func assertNoOpaqueFoundationText(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let lower = text.lowercased()
        XCTAssertFalse(lower.contains("error domain="), "Unexpected Foundation domain in: \(text)", file: file, line: line)
        XCTAssertFalse(lower.contains("deckbarerror"), "Unexpected Swift type name in: \(text)", file: file, line: line)
        XCTAssertFalse(lower.contains("the operation couldn’t be completed"), "Unexpected Foundation text in: \(text)", file: file, line: line)
        XCTAssertFalse(lower.contains("the operation couldn't be completed"), "Unexpected Foundation text in: \(text)", file: file, line: line)
    }

    func testEveryDeckBarErrorCaseProvidesLocalizedChineseDescriptionAndRecoverySuggestion() throws {
        let allCases: [DeckBarError] = [
            .backendUnavailable("DDC"),
            .backendUnavailable(""),
            .operationFailed("I2C timeout"),
            .operationFailed(""),
            .unsupported("HDMI audio"),
            .unsupported(""),
            .displayNotFound(DisplayID(42)),
            .invalidPowerMode
        ]

        for error in allCases {
            let description = try XCTUnwrap(error.errorDescription)
            let suggestion = try XCTUnwrap(error.recoverySuggestion)

            XCTAssertFalse(description.isEmpty)
            XCTAssertFalse(suggestion.isEmpty)
            XCTAssertTrue(containsChinese(description), "Expected Chinese errorDescription: \(description)")
            XCTAssertTrue(containsChinese(suggestion), "Expected Chinese recoverySuggestion: \(suggestion)")
            assertNoOpaqueFoundationText(description)
            assertNoOpaqueFoundationText(error.localizedDescription)
            XCTAssertEqual(error.localizedDescription, description)
            XCTAssertEqual(error.description, description)
        }
    }

    func testErrorFormatterTranslatesOpaqueErrorsToLocalizedChinese() {
        let opaque = OpaqueTestError()
        let domains: [DeckBarErrorFormatter.Domain] = [
            .display, .telemetry, .usbC, .clamshell, .power, .agentQuota, .general
        ]

        for domain in domains {
            let formatted = DeckBarErrorFormatter.message(for: opaque, domain: domain)
            XCTAssertFalse(formatted.isEmpty)
            XCTAssertTrue(containsChinese(formatted), "Expected Chinese fallback for \(domain): \(formatted)")
            assertNoOpaqueFoundationText(formatted)
        }

        let nsError = NSError(domain: "DeckBarCore.DeckBarError", code: 1, userInfo: nil)
        let formattedNS = DeckBarErrorFormatter.message(for: nsError, domain: .display)
        XCTAssertTrue(containsChinese(formattedNS))
        assertNoOpaqueFoundationText(formattedNS)

        let domainError = DeckBarError.displayNotFound(DisplayID(7))
        XCTAssertEqual(
            DeckBarErrorFormatter.message(for: domainError, domain: .display),
            domainError.errorDescription
        )
    }

    func testCoordinatorStoresLocalizedErrorsAndSupportsClearingThem() async throws {
        let coordinator = DeckBarCoordinator(
            displayBackend: FailingDisplayBackend(error: OpaqueTestError()),
            telemetryBackend: FailingTelemetryBackend(error: OpaqueTestError()),
            powerBackend: FailingPowerBackend(error: OpaqueTestError()),
            usbCInspector: UsbCInspectorService(backend: FailingUsbCBackend(error: OpaqueTestError())),
            clamshellBackend: nil,
            agentQuotaHub: nil
        )

        _ = await coordinator.refreshDisplays()
        await coordinator.refreshTelemetry()
        _ = await coordinator.refreshUsbCPorts(force: true)
        await coordinator.refreshPowerSource()
        _ = await coordinator.refreshAgentQuota(force: true)
        _ = await coordinator.installClamshellHelper()

        let populated = await coordinator.state
        for message in [
            populated.displayError,
            populated.telemetryError,
            populated.usbCError,
            populated.powerError,
            populated.agentQuotaError,
            populated.clamshellError
        ] {
            let text = try XCTUnwrap(message)
            XCTAssertTrue(containsChinese(text), "Expected Chinese error message, got: \(text)")
            assertNoOpaqueFoundationText(text)
        }

        await coordinator.clearDisplayError()
        await coordinator.clearTelemetryError()
        await coordinator.clearUsbCError()
        await coordinator.clearPowerError()
        await coordinator.clearAgentQuotaError()
        await coordinator.clearClamshellError()

        let cleared = await coordinator.state
        XCTAssertNil(cleared.displayError)
        XCTAssertNil(cleared.telemetryError)
        XCTAssertNil(cleared.usbCError)
        XCTAssertNil(cleared.powerError)
        XCTAssertNil(cleared.agentQuotaError)
        XCTAssertNil(cleared.clamshellError)
    }
}
