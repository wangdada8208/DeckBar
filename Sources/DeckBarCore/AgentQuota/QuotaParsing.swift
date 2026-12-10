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
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return parseISO8601(trimmed) ?? Double(trimmed).flatMap(dateFromEpochNumber)
        }
        return QuotaJSON.number(value).flatMap(dateFromEpochNumber)
    }

    private static func parseISO8601(_ string: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: string) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: string)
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
