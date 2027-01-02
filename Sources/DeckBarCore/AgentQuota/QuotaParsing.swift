import Foundation
#if canImport(CoreFoundation)
import CoreFoundation
#endif

enum QuotaJSON {
    static func object(from data: Data) -> [String: Any]? {
        guard let value = try? JSONSerialization.jsonObject(with: data),
              let object = value as? [String: Any] else {
            return nil
        }
        return object
    }

    static func object(from text: String) -> [String: Any]? {
        guard let data = text.data(using: .utf8) else { return nil }
        return object(from: data)
    }

    static func dictionary(_ value: Any?) -> [String: Any]? { value as? [String: Any] }

    static func array(_ value: Any?) -> [Any]? { value as? [Any] }

    static func string(_ value: Any?) -> String? {
        if let string = value as? String, !string.isEmpty { return string }
        return nil
    }

    static func bool(_ value: Any?) -> Bool? {
        if let number = value as? NSNumber {
            return isBooleanNSNumber(number) ? number.boolValue : nil
        }
        return value as? Bool
    }

    static func number(_ value: Any?) -> Double? {
        guard let value, !(value is NSNull) else { return nil }
        let parsed: Double?
        if let number = value as? NSNumber, !isBooleanNSNumber(number) {
            parsed = number.doubleValue
        } else if let string = value as? String {
            parsed = Double(string.trimmingCharacters(in: .whitespacesAndNewlines))
        } else {
            parsed = nil
        }
        // "nan"/"inf"/"1e400" decode to non-finite values and NSNumber 1e400 becomes infinity;
        // treat them as missing so they become "unknown", never a fabricated 0%/100%.
        return parsed?.isFinite == true ? parsed : nil
    }

    static func value(atPath path: [String], in root: Any?) -> Any? {
        var current = root
        for key in path {
            guard let object = current as? [String: Any], let next = object[key], !(next is NSNull) else {
                return nil
            }
            current = next
        }
        return current
    }

    static func firstNumber(in object: [String: Any], keys: [String]) -> Double? {
        keys.lazy.compactMap { number(object[$0]) }.first
    }

    static func firstString(in object: [String: Any], keys: [String]) -> String? {
        keys.lazy.compactMap { string(object[$0]) }.first
    }

    private static func isBooleanNSNumber(_ number: NSNumber) -> Bool {
        #if canImport(CoreFoundation)
        return CFGetTypeID(number) == CFBooleanGetTypeID()
        #else
        return String(cString: number.objCType) == "c"
        #endif
    }
}

public enum QuotaDateParser {
    public static func parse(_ value: Any?) -> Date? {
        guard let value, !(value is NSNull) else { return nil }

        if let string = value as? String {
            // Hand-written UTC byte fast path (v0.9.0, ~1056x vs ISO8601DateFormatter):
            // restored at integration because the quota slimming branch replaced it
            // with formatter-only parsing. Non-finite guards in QuotaJSON.number /
            // dateFromEpochNumber below are kept intact.
            if let parsed = string.utf8.withContiguousStorageIfAvailable(parseISOBytes) ?? nil {
                return parsed
            }
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            if let numeric = Double(trimmed) {
                return dateFromEpochNumber(numeric)
            }
            return parseISO8601(trimmed)
        }

        if let number = QuotaJSON.number(value) {
            return dateFromEpochNumber(number)
        }

        return nil
    }

    private static func parseISOBytes(_ bytes: UnsafeBufferPointer<UInt8>) -> Date? {
        // Common provider forms are UTC, with optional milliseconds.
        guard bytes.count == 20 || bytes.count == 24,
              bytes[4] == 45, bytes[7] == 45, bytes[10] == 84,
              bytes[13] == 58, bytes[16] == 58, bytes[bytes.count - 1] == 90 else { return nil }

        func digits(at start: Int, count: Int) -> Int? {
            var number = 0
            for i in start..<(start + count) {
                let digit = bytes[i] &- 48
                guard digit < 10 else { return nil }
                number = number * 10 + Int(digit)
            }
            return number
        }

        guard let year = digits(at: 0, count: 4), year >= 1600,
              let month = digits(at: 5, count: 2), (1...12).contains(month),
              let day = digits(at: 8, count: 2), day > 0,
              let hour = digits(at: 11, count: 2), hour < 24,
              let minute = digits(at: 14, count: 2), minute < 60,
              let second = digits(at: 17, count: 2), second < 60 else { return nil }
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let monthDays = switch month {
        case 2: leap ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
        guard day <= monthDays else { return nil }

        var milliseconds = 0
        if bytes.count == 24 {
            guard bytes[19] == 46, let fraction = digits(at: 20, count: 3) else { return nil }
            milliseconds = fraction
        }

        // March-based Gregorian years put leap day at the end of the year.
        let marchYear = month <= 2 ? year - 1 : year
        let marchMonth = month <= 2 ? month + 9 : month - 3
        let dayOfYear = (153 * marchMonth + 2) / 5 + day - 1
        let days = 365 * marchYear + marchYear / 4 - marchYear / 100 + marchYear / 400 + dayOfYear - 719_468
        let seconds = ((days * 24 + hour) * 60 + minute) * 60 + second
        return Date(timeIntervalSince1970: Double(seconds) + Double(milliseconds) / 1_000)
    }

    private final class LockedISO8601Cache: @unchecked Sendable {
        private let lock = NSLock()
        private let fractional: ISO8601DateFormatter = {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return formatter
        }()
        private let plain: ISO8601DateFormatter = {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime]
            return formatter
        }()

        func parse(_ string: String) -> Date? {
            lock.lock()
            defer { lock.unlock() }
            return fractional.date(from: string) ?? plain.date(from: string)
        }
    }

    private static let isoCache = LockedISO8601Cache()

    private static func parseISO8601(_ string: String) -> Date? {
        isoCache.parse(string)
    }

    private static func dateFromEpochNumber(_ number: Double) -> Date? {
        guard number.isFinite else { return nil }
        let seconds = abs(number) > 100_000_000_000 ? number / 1_000 : number
        return Date(timeIntervalSince1970: seconds)
    }
}

enum QuotaJWTParser {
    static func payload(for token: String) -> [String: Any]? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return nil }
        var base64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder != 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        guard let data = Data(base64Encoded: base64) else { return nil }
        return QuotaJSON.object(from: data)
    }

    static func expirationDate(for token: String) -> Date? {
        guard let payload = payload(for: token), let exp = QuotaJSON.number(payload["exp"]) else {
            return nil
        }
        return Date(timeIntervalSince1970: exp)
    }
}

func joinPath(_ base: String, _ component: String) -> String {
    if component.hasPrefix("/") { return component }
    if base.hasSuffix("/") { return base + component }
    return base + "/" + component
}

/// Callers must ensure `value` is finite (see `QuotaJSON.number`); a non-finite value maps to 0.
func clampPercent(_ value: Double) -> Double {
    min(100, max(0, value))
}
