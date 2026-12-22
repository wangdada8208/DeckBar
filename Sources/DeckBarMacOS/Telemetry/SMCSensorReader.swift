#if os(macOS)
import Foundation
import IOKit

private typealias SMCBytes = (
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
)

private struct SMCVersion {
    var major: UInt8 = 0
    var minor: UInt8 = 0
    var build: UInt8 = 0
    var reserved: UInt8 = 0
    var release: UInt16 = 0
}

private struct SMCPLimitData {
    var version: UInt16 = 0
    var length: UInt16 = 0
    var cpuPLimit: UInt32 = 0
    var gpuPLimit: UInt32 = 0
    var memPLimit: UInt32 = 0
}

private struct SMCKeyInfoData {
    var dataSize: IOByteCount32 = 0
    var dataType: UInt32 = 0
    var dataAttributes: UInt8 = 0
}

private struct SMCParamStruct {
    var key: UInt32 = 0
    var vers = SMCVersion()
    var pLimitData = SMCPLimitData()
    var keyInfo = SMCKeyInfoData()
    var padding: UInt16 = 0
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: SMCBytes = (
        0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0
    )
}

final class SMCSensorReader: @unchecked Sendable {
    private var connection: io_connect_t = 0
    private var didRetryOpen = false

    init() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != IO_OBJECT_NULL else { return }
        defer { IOObjectRelease(service) }
        var connect: io_connect_t = 0
        if IOServiceOpen(service, mach_task_self_, 0, &connect) == kIOReturnSuccess {
            connection = connect
        }
    }

    deinit {
        if connection != 0 {
            IOServiceClose(connection)
        }
    }

    func fanRPMs() -> [Int] {
        guard ensureConnection() else { return [] }
        let count = Int(readNumber(key: "FNum", validRange: 0...16) ?? 0)
        guard count > 0 else { return [] }
        return (0..<min(count, 8)).compactMap { index in
            readNumber(key: "F\(index)Ac", validRange: 0...20_000).map { Int($0.rounded()) }
        }
    }

    func systemPowerWatts() -> Double? {
        guard ensureConnection() else { return nil }
        return readNumber(key: "PSTR", validRange: 0.1...500)
    }

    func temperatureCelsius() -> Double? {
        guard ensureConnection() else { return nil }
        for key in ["TC0P", "TC0p", "Tp01", "Tp05", "TB0T"] {
            if let value = readNumber(key: key, validRange: 0.1...150) {
                return value
            }
        }
        return nil
    }

    /// Lazily (re)opens the SMC connection. The init-time open failing
    /// used to leave the reader permanently dead; one retry on first
    /// use recovers from transient early-boot failures. Callers are
    /// the serial telemetry actor, which is what makes the unsynchronised
    /// `connection` safe here (documented `@unchecked Sendable` boundary).
    private func ensureConnection() -> Bool {
        if connection != 0 { return true }
        guard !didRetryOpen else { return false }
        didRetryOpen = true
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != IO_OBJECT_NULL else { return false }
        defer { IOObjectRelease(service) }
        var connect: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &connect) == kIOReturnSuccess else { return false }
        connection = connect
        return true
    }

    private func readNumber(key: String, validRange: ClosedRange<Double>) -> Double? {
        guard let keyInfo = readKeyInfo(key: key) else { return nil }
        guard let bytes = readBytes(key: key, size: keyInfo.dataSize) else { return nil }
        return decode(bytes: bytes, dataType: keyInfo.dataType, validRange: validRange)
    }

    private func readKeyInfo(key: String) -> (dataType: UInt32, dataSize: UInt32)? {
        var input = SMCParamStruct()
        input.key = fourCC(key)
        input.data8 = 9
        guard let output = call(input) else { return nil }
        guard output.keyInfo.dataSize > 0, output.keyInfo.dataSize <= 32 else { return nil }
        return (output.keyInfo.dataType, UInt32(output.keyInfo.dataSize))
    }

    private func readBytes(key: String, size: UInt32) -> [UInt8]? {
        var input = SMCParamStruct()
        input.key = fourCC(key)
        input.data8 = 5
        input.keyInfo.dataSize = IOByteCount32(size)
        guard let output = call(input) else { return nil }
        var bytes = output.bytes
        let allBytes = withUnsafeBytes(of: &bytes) { Array($0) }
        return Array(allBytes.prefix(Int(size)))
    }

    private func call(_ input: SMCParamStruct) -> SMCParamStruct? {
        var inputCopy = input
        var output = SMCParamStruct()
        var outputSize = MemoryLayout<SMCParamStruct>.stride
        let result = IOConnectCallStructMethod(
            connection,
            2,
            &inputCopy,
            MemoryLayout<SMCParamStruct>.stride,
            &output,
            &outputSize
        )
        guard result == kIOReturnSuccess, output.result == 0 else { return nil }
        return output
    }

    private func decode(bytes: [UInt8], dataType: UInt32, validRange: ClosedRange<Double>) -> Double? {
        let type = fourCCString(dataType)
        var candidates: [Double] = []

        switch type {
        case "flt " where bytes.count >= 4:
            #if arch(arm64)
            // Apple Silicon SMC stores `flt ` as little-endian IEEE 754 float.
            // Verified on MacBookAir10,1 (macOS 27.3): `PSTR` reads 11.235 W LE
            // vs 0.000 W BE; `PDTR` reads 25.929 W LE matching PowerTelemetryData.SystemPowerIn.
            let bits = bytes[0...3].enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << UInt32($1.offset * 8) }
            #else
            // Intel SMC stores `flt ` big-endian.
            let bits = bytes[0...3].enumerated().reduce(UInt32(0)) {
                $0 | UInt32($1.element) << UInt32((3 - $1.offset) * 8)
            }
            #endif
            candidates.append(Double(Float(bitPattern: bits)))
        case "sp78" where bytes.count >= 2:
            let raw = Int16(bitPattern: UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
            candidates.append(Double(raw) / 256)
        case "fpe2" where bytes.count >= 2:
            let raw = UInt16(bytes[0]) << 8 | UInt16(bytes[1])
            candidates.append(Double(raw) / 4)
        case "ui8 " where !bytes.isEmpty:
            candidates.append(Double(bytes[0]))
        case "ui16" where bytes.count >= 2:
            candidates.append(Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])))
        case "ui32" where bytes.count >= 4:
            let raw = UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3])
            candidates.append(Double(raw))
        default:
            return nil
        }

        for candidate in candidates where candidate.isFinite && validRange.contains(candidate) {
            return candidate
        }
        return nil
    }

    private func fourCC(_ string: String) -> UInt32 {
        string.padding(toLength: 4, withPad: " ", startingAt: 0).utf8.prefix(4).reduce(UInt32(0)) { partial, byte in
            partial << 8 | UInt32(byte)
        }
    }

    private func fourCCString(_ value: UInt32) -> String {
        let bytes = [
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF)
        ]
        return String(bytes: bytes, encoding: .ascii) ?? ""
    }
}
#endif
