#if os(macOS)
import CoreGraphics
import DeckBarCore
import Foundation
import XCTest
@testable import DeckBarMacOS

final class MacDisplayBackendDDCTests: XCTestCase {
    func testCollectDisplaysSkipsAudioVCPReadsWhenNoMatchingAudioOutputExists() async throws {
        let mockDDC = MockDDCController(
            services: [101],
            readResults: [
                ReadKey(displayID: 101, code: VCPCode.brightness.rawValue): .success(
                    DDCVCPFeatureReply(
                        result: .noError,
                        vcpCode: VCPCode.brightness.rawValue,
                        featureType: .setParameter,
                        maximumValue: 100,
                        currentValue: 50
                    )
                ),
                ReadKey(displayID: 101, code: VCPCode.speakerVolume.rawValue): .success(
                    DDCVCPFeatureReply(
                        result: .noError,
                        vcpCode: VCPCode.speakerVolume.rawValue,
                        featureType: .setParameter,
                        maximumValue: 100,
                        currentValue: 40
                    )
                )
            ]
        )

        let backend = MacDisplayBackend(
            ddcController: mockDDC,
            onlineDisplayIDsProvider: { [101] },
            isBuiltInProvider: { _ in false },
            screenNamesProvider: { [101: "Speakerless Office Monitor"] },
            audioOutputDevicesProvider: { [] },
            reconcileOverlaysHandler: { _ in }
        )

        let displays = try await backend.listDisplays()
        XCTAssertEqual(displays.count, 1)
        XCTAssertNil(displays[0].volume)
        XCTAssertFalse(displays[0].isMuted)

        let recordedReads = await mockDDC.recordedReads
        XCTAssertEqual(recordedReads, [ReadKey(displayID: 101, code: VCPCode.brightness.rawValue)])
    }

    func testCollectDisplaysPreservesVolumeAndMuteWhenAudioOutputMatchesAndDDCWorks() async throws {
        let mockDDC = MockDDCController(
            services: [101],
            readResults: [
                ReadKey(displayID: 101, code: VCPCode.brightness.rawValue): .success(
                    DDCVCPFeatureReply(
                        result: .noError,
                        vcpCode: VCPCode.brightness.rawValue,
                        featureType: .setParameter,
                        maximumValue: 100,
                        currentValue: 80
                    )
                ),
                ReadKey(displayID: 101, code: VCPCode.speakerVolume.rawValue): .success(
                    DDCVCPFeatureReply(
                        result: .noError,
                        vcpCode: VCPCode.speakerVolume.rawValue,
                        featureType: .setParameter,
                        maximumValue: 100,
                        currentValue: 60
                    )
                ),
                ReadKey(displayID: 101, code: VCPCode.audioMute.rawValue): .success(
                    DDCVCPFeatureReply(
                        result: .noError,
                        vcpCode: VCPCode.audioMute.rawValue,
                        featureType: .setParameter,
                        maximumValue: 2,
                        currentValue: 1
                    )
                )
            ]
        )

        let matchingAudio = [
            DisplayAudioOutputDevice(name: "DELL U2723QE", transport: .displayPort, outputChannelCount: 2)
        ]
        let backend = MacDisplayBackend(
            ddcController: mockDDC,
            onlineDisplayIDsProvider: { [101] },
            isBuiltInProvider: { _ in false },
            screenNamesProvider: { [101: "DELL U2723QE"] },
            audioOutputDevicesProvider: { matchingAudio },
            reconcileOverlaysHandler: { _ in }
        )

        let displays = try await backend.listDisplays()
        XCTAssertEqual(displays.count, 1)
        XCTAssertEqual(displays[0].volume, NormalizedLevel(0.6))
        XCTAssertTrue(displays[0].isMuted)

        let recordedReads = await mockDDC.recordedReads
        XCTAssertEqual(recordedReads, [
            ReadKey(displayID: 101, code: VCPCode.brightness.rawValue),
            ReadKey(displayID: 101, code: VCPCode.speakerVolume.rawValue),
            ReadKey(displayID: 101, code: VCPCode.audioMute.rawValue)
        ])
    }

    func testCollectDisplaysCachesUnsupportedSpeakerVolumeUntilTopologyChanges() async throws {
        let onlineIDs = LockedBox<[CGDirectDisplayID]>([101])
        let mockDDC = MockDDCController(
            services: [101, 102],
            readResults: [
                ReadKey(displayID: 101, code: VCPCode.brightness.rawValue): .success(
                    DDCVCPFeatureReply(
                        result: .noError,
                        vcpCode: VCPCode.brightness.rawValue,
                        featureType: .setParameter,
                        maximumValue: 100,
                        currentValue: 50
                    )
                ),
                ReadKey(displayID: 101, code: VCPCode.speakerVolume.rawValue): .success(
                    DDCVCPFeatureReply(
                        result: .unsupportedVCPCode,
                        vcpCode: VCPCode.speakerVolume.rawValue,
                        featureType: .setParameter,
                        maximumValue: 0,
                        currentValue: 0
                    )
                ),
                ReadKey(displayID: 102, code: VCPCode.brightness.rawValue): .success(
                    DDCVCPFeatureReply(
                        result: .noError,
                        vcpCode: VCPCode.brightness.rawValue,
                        featureType: .setParameter,
                        maximumValue: 100,
                        currentValue: 50
                    )
                )
            ]
        )

        let matchingAudio = [
            DisplayAudioOutputDevice(name: "LG UltraFine", transport: .hdmi, outputChannelCount: 2)
        ]
        let backend = MacDisplayBackend(
            ddcController: mockDDC,
            onlineDisplayIDsProvider: { onlineIDs.get() },
            isBuiltInProvider: { _ in false },
            screenNamesProvider: { [101: "LG UltraFine", 102: "Secondary Monitor"] },
            audioOutputDevicesProvider: { matchingAudio },
            reconcileOverlaysHandler: { _ in }
        )

        // First refresh probes speakerVolume and caches it as unsupported.
        let first = try await backend.listDisplays()
        XCTAssertNil(first[0].volume)
        let firstReads = await mockDDC.recordedReads
        XCTAssertEqual(firstReads, [
            ReadKey(displayID: 101, code: VCPCode.brightness.rawValue),
            ReadKey(displayID: 101, code: VCPCode.speakerVolume.rawValue)
        ])

        // Second refresh with unchanged topology skips speakerVolume.
        await mockDDC.clearRecordedReads()
        let second = try await backend.listDisplays()
        XCTAssertNil(second[0].volume)
        let secondReads = await mockDDC.recordedReads
        XCTAssertEqual(secondReads, [
            ReadKey(displayID: 101, code: VCPCode.brightness.rawValue)
        ])

        // Plugging in another monitor changes topology and clears cached unsupported codes.
        await mockDDC.clearRecordedReads()
        onlineIDs.set([101, 102])
        _ = try await backend.listDisplays()
        let thirdReads = await mockDDC.recordedReads
        XCTAssertTrue(thirdReads.contains(ReadKey(displayID: 101, code: VCPCode.speakerVolume.rawValue)))
    }

    func testCollectDisplaysCachesFailedSpeakerVolumeAfterValidBrightnessRead() async throws {
        let mockDDC = MockDDCController(
            services: [101],
            readResults: [
                ReadKey(displayID: 101, code: VCPCode.brightness.rawValue): .success(
                    DDCVCPFeatureReply(
                        result: .noError,
                        vcpCode: VCPCode.brightness.rawValue,
                        featureType: .setParameter,
                        maximumValue: 100,
                        currentValue: 50
                    )
                ),
                ReadKey(displayID: 101, code: VCPCode.speakerVolume.rawValue): .failure(
                    DeckBarError.operationFailed("DDC read failed")
                )
            ]
        )

        let matchingAudio = [
            DisplayAudioOutputDevice(name: "LG UltraFine", transport: .hdmi, outputChannelCount: 2)
        ]
        let backend = MacDisplayBackend(
            ddcController: mockDDC,
            onlineDisplayIDsProvider: { [101] },
            isBuiltInProvider: { _ in false },
            screenNamesProvider: { [101: "LG UltraFine"] },
            audioOutputDevicesProvider: { matchingAudio },
            reconcileOverlaysHandler: { _ in }
        )

        _ = try await backend.listDisplays()
        await mockDDC.clearRecordedReads()

        _ = try await backend.listDisplays()
        let secondReads = await mockDDC.recordedReads
        XCTAssertEqual(secondReads, [
            ReadKey(displayID: 101, code: VCPCode.brightness.rawValue)
        ])
    }

    func testAppleSiliconDDCControllerKeepsHandleOnUnsupportedVCPCodeReply() async throws {
        let handleAAddress: UInt = 0x1001
        let enumerateCount = LockedBox<Int>(0)
        let releasedAddresses = LockedBox<[UInt]>([])
        let unsupportedReplyBytes: [UInt8] = [0x6E, 0x88, 0x02, 0x01, 0x62, 0x00, 0x00, 0x00, 0x00, 0x00, 0xD7]

        let controller = AppleSiliconDDCController(
            enumerateServices: {
                enumerateCount.withLock { $0 += 1 }
                return [101: UnsafeMutableRawPointer(bitPattern: handleAAddress)!]
            },
            writePayload: { _, _ in },
            readReply: { _ in unsupportedReplyBytes },
            releaseService: { service in
                let address = UInt(bitPattern: service)
                releasedAddresses.withLock { $0.append(address) }
            },
            retryWaitsMicroseconds: [0, 0, 0]
        )

        let reply1 = try await controller.readVCP(displayID: 101, code: VCPCode.speakerVolume.rawValue)
        XCTAssertEqual(reply1.result, .unsupportedVCPCode)
        XCTAssertEqual(enumerateCount.get(), 1)
        XCTAssertEqual(releasedAddresses.get(), [])

        let reply2 = try await controller.readVCP(displayID: 101, code: VCPCode.speakerVolume.rawValue)
        XCTAssertEqual(reply2.result, .unsupportedVCPCode)
        XCTAssertEqual(enumerateCount.get(), 1)
        XCTAssertEqual(releasedAddresses.get(), [])
    }

    func testAppleSiliconDDCControllerScopesFailureInvalidationToFailedDisplay() async throws {
        let handleA1Address: UInt = 0x2001
        let handleB1Address: UInt = 0x2002
        let handleA2Address: UInt = 0x3001
        let handleB2Address: UInt = 0x3002
        let validBrightnessReply: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x32, 0xF2]

        let enumerateCount = LockedBox<Int>(0)
        let releasedAddresses = LockedBox<[UInt]>([])
        let readHandles = LockedBox<[UInt]>([])

        let controller = AppleSiliconDDCController(
            enumerateServices: {
                let count = enumerateCount.withLock { value -> Int in
                    value += 1
                    return value
                }
                if count == 1 {
                    return [
                        101: UnsafeMutableRawPointer(bitPattern: handleA1Address)!,
                        102: UnsafeMutableRawPointer(bitPattern: handleB1Address)!
                    ]
                }
                return [
                    101: UnsafeMutableRawPointer(bitPattern: handleA2Address)!,
                    102: UnsafeMutableRawPointer(bitPattern: handleB2Address)!
                ]
            },
            writePayload: { _, _ in },
            readReply: { service in
                let address = UInt(bitPattern: service)
                readHandles.withLock { $0.append(address) }
                if address == handleA1Address {
                    throw DeckBarError.operationFailed("DDC read failed")
                }
                return validBrightnessReply
            },
            releaseService: { service in
                let address = UInt(bitPattern: service)
                releasedAddresses.withLock { $0.append(address) }
            },
            retryWaitsMicroseconds: [0]
        )

        // Display 101 fails and drops only its own cached handle.
        do {
            _ = try await controller.readVCP(displayID: 101, code: VCPCode.brightness.rawValue)
            XCTFail("Expected readVCP to fail for display 101")
        } catch {
            // Expected failure.
        }
        XCTAssertEqual(enumerateCount.get(), 1)
        XCTAssertEqual(releasedAddresses.get(), [handleA1Address])

        // Display 102 reuses its existing handle without triggering re-enumeration.
        let replyB = try await controller.readVCP(displayID: 102, code: VCPCode.brightness.rawValue)
        XCTAssertEqual(replyB.result, .noError)
        XCTAssertEqual(enumerateCount.get(), 1)
        XCTAssertEqual(readHandles.get().last, handleB1Address)

        // Subsequent read on dropped display 101 triggers scoped recovery, restores
        // display 101 with handleA2, keeps handleB1 for display 102, and releases duplicate handleB2.
        let replyA = try await controller.readVCP(displayID: 101, code: VCPCode.brightness.rawValue)
        XCTAssertEqual(replyA.result, .noError)
        XCTAssertEqual(enumerateCount.get(), 2)
        XCTAssertEqual(readHandles.get().last, handleA2Address)
        XCTAssertEqual(releasedAddresses.get(), [handleA1Address, handleB2Address])
    }
}

private struct ReadKey: Hashable, Sendable {
    let displayID: CGDirectDisplayID
    let code: UInt8
}

private actor MockDDCController: DDCControlling {
    private let services: Set<CGDirectDisplayID>
    private let readResults: [ReadKey: Result<DDCVCPFeatureReply, Error>]
    private(set) var recordedReads: [ReadKey] = []
    private(set) var invalidateCount = 0

    init(
        services: Set<CGDirectDisplayID>,
        readResults: [ReadKey: Result<DDCVCPFeatureReply, Error>]
    ) {
        self.services = services
        self.readResults = readResults
    }

    func clearRecordedReads() {
        recordedReads.removeAll()
    }

    func hasService(for displayID: CGDirectDisplayID) async -> Bool {
        services.contains(displayID)
    }

    func invalidate() async {
        invalidateCount += 1
    }

    func writeVCP(displayID: CGDirectDisplayID, code: UInt8, value: UInt16) async throws {}

    func readVCP(displayID: CGDirectDisplayID, code: UInt8) async throws -> DDCVCPFeatureReply {
        let key = ReadKey(displayID: displayID, code: code)
        recordedReads.append(key)
        guard let result = readResults[key] else {
            throw DeckBarError.operationFailed("No mocked reply for \(displayID) code \(code)")
        }
        return try result.get()
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func get() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: Value) {
        lock.lock()
        defer { lock.unlock() }
        value = newValue
    }

    @discardableResult
    func withLock<Result>(_ body: (inout Value) -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}
#endif
