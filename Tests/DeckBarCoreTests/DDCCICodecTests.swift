import XCTest

@testable import DeckBarCore

final class DDCCICodecTests: XCTestCase {
    func testEncodeSetBrightness100UsesCanonicalPacket() {
        XCTAssertEqual(
            DDCCICodec.encodeSetVCP(code: VCPCode.brightness.rawValue, value: 100),
            [0x51, 0x84, 0x03, 0x10, 0x00, 0x64, 0xCC]
        )
    }

    func testEncodeSetBrightness10UsesCanonicalPacket() {
        XCTAssertEqual(
            DDCCICodec.encodeSetVCP(code: VCPCode.brightness.rawValue, value: 10),
            [0x51, 0x84, 0x03, 0x10, 0x00, 0x0A, 0xA2]
        )
    }

    func testEncodeGetBrightnessUsesCanonicalPacket() {
        XCTAssertEqual(
            DDCCICodec.encodeGetVCP(code: VCPCode.brightness.rawValue),
            [0x51, 0x82, 0x01, 0x10, 0xAC]
        )
    }

    func testChecksumIsXorSeededWithDestinationAddress() {
        XCTAssertEqual(DDCCICodec.checksum(seed: 0x6E, bytes: [0x51, 0x84, 0x03]), 0xB8)
    }

    func testIOAVPayloadDropsSourceByteBecauseAPIReceivesItSeparately() throws {
        let packet = DDCCICodec.encodeSetVCP(code: VCPCode.contrast.rawValue, value: 55)
        XCTAssertEqual(try DDCCICodec.ioavPayload(fromPacket: packet), Array(packet.dropFirst()))
    }

    func testIOAVPayloadRejectsPacketWithoutHostSourceByte() {
        XCTAssertThrowsError(try DDCCICodec.ioavPayload(fromPacket: [0x84, 0x03])) { error in
            XCTAssertEqual(error as? DDCCodecError, .malformedPacket)
        }
    }

    func testDecodeValidBrightnessReply() throws {
        let reply = try DDCCICodec.decodeGetVCPReply([0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x32, 0xF2])
        XCTAssertEqual(reply.result, .noError)
        XCTAssertEqual(reply.vcpCode, 0x10)
        XCTAssertEqual(reply.featureType, .setParameter)
        XCTAssertEqual(reply.maximumValue, 100)
        XCTAssertEqual(reply.currentValue, 50)
    }

    func testDecodeUnsupportedVCPReplyKeepsTypedResult() throws {
        let reply = try DDCCICodec.decodeGetVCPReply([0x6E, 0x88, 0x02, 0x01, 0x10, 0x00, 0x00, 0x64, 0x00, 0x32, 0xF3])
        XCTAssertEqual(reply.result, .unsupportedVCPCode)
    }

    func testDecodeMomentaryVolumeReply() throws {
        let reply = try DDCCICodec.decodeGetVCPReply([0x6E, 0x88, 0x02, 0x00, 0x62, 0x01, 0x00, 0x64, 0x00, 0x32, 0x81])
        XCTAssertEqual(reply.vcpCode, VCPCode.speakerVolume.rawValue)
        XCTAssertEqual(reply.featureType, .momentary)
    }

    func testDecodeRejectsChecksumMismatch() {
        XCTAssertThrowsError(
            try DDCCICodec.decodeGetVCPReply([0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x32, 0x00])
        ) { error in
            XCTAssertEqual(error as? DDCCodecError, .checksumMismatch(expected: 0xF2, actual: 0x00))
        }
    }

    func testDecodeRejectsShortPacketWithSmallPayloadLengthInsteadOfCrashing() {
        // payloadLength=2 with a matching total length (5) used to reach
        // bytes[5] before the payloadLength==8 check and trap.
        XCTAssertThrowsError(try DDCCICodec.decodeGetVCPReply([0x6E, 0x82, 0x02, 0x00, 0x10])) { error in
            XCTAssertEqual(error as? DDCCodecError, .unexpectedLength(expected: 11, actual: 5))
        }
    }

    func testDecodeRejectsTruncatedPacket() {
        XCTAssertThrowsError(try DDCCICodec.decodeGetVCPReply([0x6E, 0x88, 0x02])) { error in
            XCTAssertEqual(error as? DDCCodecError, .truncatedPacket)
        }
    }

    func testDecodeRejectsLengthMismatch() {
        XCTAssertThrowsError(
            try DDCCICodec.decodeGetVCPReply([0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x32])
        ) { error in
            XCTAssertEqual(error as? DDCCodecError, .unexpectedLength(expected: 11, actual: 10))
        }
    }

    func testMuteUsesMCCSOnOffValues() {
        XCTAssertEqual(VCPValueConverter.muteValue(isMuted: true), 1)
        XCTAssertEqual(VCPValueConverter.muteValue(isMuted: false), 2)
    }

    func testNormalizedValueConversionRoundsAndClamps() {
        XCTAssertEqual(VCPValueConverter.vcpValue(for: NormalizedLevel(0.505), maximum: 100), 51)
        XCTAssertEqual(VCPValueConverter.normalizedLevel(for: 120, maximum: 100), .one)
        XCTAssertEqual(VCPValueConverter.normalizedLevel(for: 20, maximum: 0), .zero)
    }
}
