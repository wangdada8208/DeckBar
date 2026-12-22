public enum VCPCode: UInt8, Sendable, Codable, CaseIterable {
    case brightness = 0x10
    case contrast = 0x12
    case speakerVolume = 0x62
    case audioMute = 0x8D
}

public enum DDCVCPReplyResult: UInt8, Sendable, Codable {
    case noError = 0x00
    case unsupportedVCPCode = 0x01
}

public enum DDCVCPFeatureType: UInt8, Sendable, Codable {
    case setParameter = 0x00
    case momentary = 0x01
}

public struct DDCVCPFeatureReply: Equatable, Sendable, Codable {
    public let result: DDCVCPReplyResult
    public let vcpCode: UInt8
    public let featureType: DDCVCPFeatureType
    public let maximumValue: UInt16
    public let currentValue: UInt16

    public init(
        result: DDCVCPReplyResult,
        vcpCode: UInt8,
        featureType: DDCVCPFeatureType,
        maximumValue: UInt16,
        currentValue: UInt16
    ) {
        self.result = result
        self.vcpCode = vcpCode
        self.featureType = featureType
        self.maximumValue = maximumValue
        self.currentValue = currentValue
    }
}

public enum DDCCodecError: Error, Equatable, Sendable {
    case truncatedPacket
    case malformedPacket
    case unexpectedLength(expected: Int, actual: Int)
    case checksumMismatch(expected: UInt8, actual: UInt8)
    case unsupportedReplyCommand(UInt8)
    case unknownResultCode(UInt8)
    case unknownFeatureType(UInt8)
}

public enum DDCCICodec {
    public static let displayWriteAddress: UInt8 = 0x6E
    public static let hostSourceAddress: UInt8 = 0x51
    public static let replyVirtualHostAddress: UInt8 = 0x50
    public static let replySourceAddress: UInt8 = 0x6E

    public static func checksum(seed: UInt8, bytes: [UInt8]) -> UInt8 {
        bytes.reduce(seed) { partial, byte in partial ^ byte }
    }

    public static func encodeSetVCP(code: UInt8, value: UInt16) -> [UInt8] {
        var packet: [UInt8] = [
            hostSourceAddress,
            0x84,
            0x03,
            code,
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF)
        ]
        packet.append(checksum(seed: displayWriteAddress, bytes: packet))
        return packet
    }

    public static func encodeGetVCP(code: UInt8) -> [UInt8] {
        var packet: [UInt8] = [hostSourceAddress, 0x82, 0x01, code]
        packet.append(checksum(seed: displayWriteAddress, bytes: packet))
        return packet
    }

    public static func ioavPayload(fromPacket packet: [UInt8]) throws -> [UInt8] {
        guard packet.first == hostSourceAddress, packet.count >= 2 else {
            throw DDCCodecError.malformedPacket
        }
        return Array(packet.dropFirst())
    }

    public static func decodeGetVCPReply(_ bytes: [UInt8]) throws -> DDCVCPFeatureReply {
        guard bytes.count >= 5 else { throw DDCCodecError.truncatedPacket }
        guard bytes[0] == replySourceAddress else { throw DDCCodecError.malformedPacket }

        let payloadLength = Int(bytes[1] & 0x7F)
        // A Get VCP reply always carries an 8-byte payload (11 bytes total).
        // Reject any other declared length before indexing bytes[5] (the
        // feature type) so a short crafted packet cannot trap.
        guard payloadLength == 8 else {
            throw DDCCodecError.unexpectedLength(expected: 11, actual: bytes.count)
        }
        let expectedByteCount = payloadLength + 3
        guard bytes.count == expectedByteCount else {
            throw DDCCodecError.unexpectedLength(expected: expectedByteCount, actual: bytes.count)
        }

        let expectedChecksum = checksum(
            seed: replyVirtualHostAddress,
            bytes: Array(bytes.dropLast())
        )
        let actualChecksum = bytes[bytes.count - 1]
        guard expectedChecksum == actualChecksum else {
            throw DDCCodecError.checksumMismatch(expected: expectedChecksum, actual: actualChecksum)
        }

        guard bytes[2] == 0x02 else {
            throw DDCCodecError.unsupportedReplyCommand(bytes[2])
        }
        guard let result = DDCVCPReplyResult(rawValue: bytes[3]) else {
            throw DDCCodecError.unknownResultCode(bytes[3])
        }
        guard let featureType = DDCVCPFeatureType(rawValue: bytes[5]) else {
            throw DDCCodecError.unknownFeatureType(bytes[5])
        }

        return DDCVCPFeatureReply(
            result: result,
            vcpCode: bytes[4],
            featureType: featureType,
            maximumValue: UInt16(bytes[6]) << 8 | UInt16(bytes[7]),
            currentValue: UInt16(bytes[8]) << 8 | UInt16(bytes[9])
        )
    }
}

public enum VCPValueConverter {
    public static func vcpValue(for level: NormalizedLevel, maximum: UInt16 = 100) -> UInt16 {
        UInt16((level.value * Double(maximum)).rounded())
    }

    public static func normalizedLevel(for value: UInt16, maximum: UInt16) -> NormalizedLevel {
        guard maximum > 0 else { return .zero }
        return NormalizedLevel(Double(min(value, maximum)) / Double(maximum))
    }

    public static func muteValue(isMuted: Bool) -> UInt16 {
        isMuted ? 1 : 2
    }
}
