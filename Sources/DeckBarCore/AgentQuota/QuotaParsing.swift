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

    static func dictionary(_ value: Any?) -> [String: Any]? {
        value as? [String: Any]
    }

    static func array(_ value: Any?) -> [Any]? {
        value as? [Any]
    }

    static func string(_ value: Any?) -> String? {
        if let string = value as? String, !string.isEmpty {
            return string
        }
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
        if let number = value as? NSNumber {
            guard !isBooleanNSNumber(number) else { return nil }
            return number.doubleValue
        }
        if let string = value as? String {
            return Double(string.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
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
        for key in keys {
            if let value = number(object[key]) {
                return value
            }
        }
        return nil
    }

    static func firstString(in object: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = string(object[key]) {
                return value
            }
        }
        return nil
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

    private static func parseISO8601(_ string: String) -> Date? {
        let fractionalFormatter = ISO8601DateFormatter()
        fractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractionalFormatter.date(from: string) {
            return date
        }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: string)
    }

    private static func dateFromEpochNumber(_ number: Double) -> Date {
        if abs(number) > 100_000_000_000 {
            return Date(timeIntervalSince1970: number / 1_000)
        }
        return Date(timeIntervalSince1970: number)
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

func clampPercent(_ value: Double) -> Double {
    min(100, max(0, value))
}
