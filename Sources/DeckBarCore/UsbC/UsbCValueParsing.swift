import Foundation

public enum UsbCSpeedParser {
    public static func parseSpeedMbps(_ rawValue: String?) -> Int? {
        guard let rawValue else { return nil }
        let original = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !original.isEmpty else { return nil }
        let value = original.lowercased().replacingOccurrences(of: "_", with: " ")

        if value.contains("low speed") || value.contains("lowspeed") {
            return 2
        }
        if value.contains("full speed") || value.contains("fullspeed") {
            return 12
        }
        if value.contains("high speed") || value.contains("highspeed") || value.contains("480 mb") {
            return 480
        }
        if value.contains("superspeedplus") || value.contains("super speed plus") {
            if value.contains("20") { return 20_000 }
            return 10_000
        }
        if value.contains("superspeed") || value.contains("super speed") {
            return 5_000
        }

        guard let number = firstDecimalNumber(in: value) else { return nil }
        if value.contains("gb/s") || value.contains("gbps") || value.contains("gb/sec") || value.contains("gbit") || value.contains("gb") {
            let laneMultiplier: Int
            if value.contains("x4") {
                laneMultiplier = 4
            } else if value.contains("x2") {
                laneMultiplier = 2
            } else {
                laneMultiplier = 1
            }
            return Int((number * 1_000 * Double(laneMultiplier)).rounded())
        }
        if value.contains("mb/s") || value.contains("mbps") || value.contains("mb/sec") || value.contains("mbit") || value.contains("mb") {
            return Int(number.rounded())
        }
        if value.contains("gigabit") {
            return Int((number * 1_000).rounded())
        }
        return nil
    }

    public static func displaySpeed(_ mbps: Int?) -> String? {
        guard let mbps else { return nil }
        if mbps >= 1_000 {
            let gbps = Double(mbps) / 1_000
            return "\(formatNumber(gbps)) Gb/s"
        }
        return "\(mbps) Mb/s"
    }

    public static func formatNumber(_ value: Double) -> String {
        if value.rounded() == value {
            return String(Int(value.rounded()))
        }
        let rounded = (value * 100).rounded() / 100
        if rounded.rounded() == rounded {
            return String(Int(rounded.rounded()))
        }
        return String(format: "%.2f", rounded).replacingOccurrences(of: "0+$", with: "", options: .regularExpression).replacingOccurrences(of: "\\.$", with: "", options: .regularExpression)
    }

    private static func firstDecimalNumber(in value: String) -> Double? {
        var token = ""
        var seenDigit = false
        var seenDot = false

        for character in value {
            if character.isNumber {
                token.append(character)
                seenDigit = true
            } else if character == ".", seenDigit, !seenDot {
                token.append(character)
                seenDot = true
            } else if seenDigit {
                break
            } else {
                token.removeAll(keepingCapacity: true)
                seenDot = false
            }
        }

        guard seenDigit else { return nil }
        return Double(token)
    }
}

public enum UsbCPhysicalPortKey {
    public static func make(fromReceptacleID receptacleID: String) -> String {
        if let numeric = parseInteger(receptacleID) {
            return "port-\(numeric)"
        }
        if let portNumber = trailingPortNumber(in: receptacleID) {
            return "port-\(portNumber)"
        }
        let cleaned = receptacleID.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" }
        return cleaned.hasPrefix("port-") ? cleaned : "tb-\(cleaned)"
    }

    public static func make(fromLocationID locationID: String?) -> String? {
        guard let locationID else { return nil }
        let trimmed = locationID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let firstComponent = trimmed.split(separator: "/").first.map(String.init) ?? trimmed
        if let numeric = parseInteger(firstComponent) {
            let rootPortDigit = (numeric >> 20) & 0xf
            if rootPortDigit > 0 {
                return "port-\(rootPortDigit)"
            }
            if !trimmed.contains("/") {
                return "port-\(numeric)"
            }
        }

        if let portPart = trimmed.split(separator: "/").dropFirst().first {
            let numberText = portPart.trimmingCharacters(in: .whitespaces)
            if let number = Int(numberText) {
                return "port-\(number)"
            }
        }

        if let numeric = parseInteger(firstComponent) {
            return "port-\(numeric)"
        }

        if let portNumber = trailingPortNumber(in: trimmed) {
            return "port-\(portNumber)"
        }
        return nil
    }

    public static func normalize(rawValue: String?) -> String? {
        guard let rawValue else { return nil }
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let numeric = parseInteger(trimmed) {
            return "port-\(numeric)"
        }
        if let portNumber = trailingPortNumber(in: trimmed) {
            return "port-\(portNumber)"
        }
        return make(fromReceptacleID: trimmed)
    }

    public static func sortableComponent(_ key: String) -> (Int, String) {
        if key.hasPrefix("port-"), let number = Int(key.dropFirst(5)) {
            return (number, key)
        }
        return (10_000, key)
    }

    private static func trailingPortNumber(in value: String) -> Int? {
        let lowercased = value.lowercased()
        guard lowercased.contains("port") else { return nil }
        var digits = ""
        var foundPort = false
        for character in lowercased {
            if !foundPort {
                let current = String(character)
                if current == "p" {
                    foundPort = true
                }
                continue
            }
            if character.isNumber {
                digits.append(character)
            } else if !digits.isEmpty {
                break
            }
        }
        return Int(digits)
    }

    private static func parseInteger(_ value: String) -> Int? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.hasPrefix("0x"), let hex = Int(trimmed.dropFirst(2), radix: 16) {
            return hex
        }
        return Int(trimmed)
    }
}

enum UsbCValueExtractor {
    static func normalizedKey(_ key: String) -> String {
        let bytes = key.utf8
        guard bytes.allSatisfy({ $0 < 128 }) else {
            return key.lowercased().filter { $0.isLetter || $0.isNumber }
        }
        return String(decoding: bytes.compactMap { byte -> UInt8? in
            switch byte {
            case 65...90: byte + 32
            case 48...57, 97...122: byte
            default: nil
            }
        }, as: UTF8.self)
    }

    static func string(_ dictionary: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = dictionary[key] as? String, !value.isEmpty {
                return value
            }
        }
        let wanted = Set(keys.map(normalizedKey))
        for (key, value) in dictionary where wanted.contains(normalizedKey(key)) {
            if let string = value as? String, !string.isEmpty {
                return string
            }
            if let number = value as? NSNumber {
                return number.stringValue
            }
        }
        return nil
    }

    static func value(_ dictionary: [String: Any], keys: [String]) -> Any? {
        for key in keys {
            if let value = dictionary[key] {
                return value
            }
        }
        let wanted = Set(keys.map(normalizedKey))
        for (key, value) in dictionary where wanted.contains(normalizedKey(key)) {
            return value
        }
        return nil
    }

    static func int(_ dictionary: [String: Any], keys: [String]) -> Int? {
        guard let value = value(dictionary, keys: keys) else { return nil }
        return int(from: value)
    }

    static func double(_ dictionary: [String: Any], keys: [String]) -> Double? {
        guard let value = value(dictionary, keys: keys) else { return nil }
        return double(from: value)
    }

    static func bool(_ dictionary: [String: Any], keys: [String]) -> Bool? {
        guard let value = value(dictionary, keys: keys) else { return nil }
        return bool(from: value)
    }

    static func int(from value: Any?) -> Int? {
        if let int = value as? Int { return int }
        if let number = value as? NSNumber {
            return number.intValue
        }
        if let string = value as? String {
            let cleaned = string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if cleaned.hasPrefix("0x"), let hex = Int(cleaned.dropFirst(2), radix: 16) {
                return hex
            }
            if let int = Int(cleaned) { return int }
            if let double = firstNumericToken(in: cleaned) { return Int(double.rounded()) }
        }
        return nil
    }

    static func double(from value: Any?) -> Double? {
        if let double = value as? Double { return double }
        if let int = value as? Int { return Double(int) }
        if let number = value as? NSNumber {
            return number.doubleValue
        }
        if let string = value as? String {
            return firstNumericToken(in: string.lowercased())
        }
        return nil
    }

    static func bool(from value: Any?) -> Bool? {
        if let bool = value as? Bool { return bool }
        if let number = value as? NSNumber {
            return number.intValue != 0
        }
        if let string = value as? String {
            let normalized = string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if ["yes", "true", "1", "connected", "active", "enabled"].contains(normalized) { return true }
            if ["no", "false", "0", "disconnected", "inactive", "disabled"].contains(normalized) { return false }
        }
        return nil
    }

    static func recursiveDictionaries(in object: Any) -> [[String: Any]] {
        var result: [[String: Any]] = []
        if let dictionary = object as? [String: Any] {
            result.append(dictionary)
            for value in dictionary.values {
                result.append(contentsOf: recursiveDictionaries(in: value))
            }
        } else if let array = object as? [Any] {
            for value in array {
                result.append(contentsOf: recursiveDictionaries(in: value))
            }
        }
        return result
    }

    static func recursiveStrings(in object: Any) -> [String] {
        var result: [String] = []
        if let dictionary = object as? [String: Any] {
            for (key, value) in dictionary {
                result.append(key)
                result.append(contentsOf: recursiveStrings(in: value))
            }
        } else if let array = object as? [Any] {
            for value in array {
                result.append(contentsOf: recursiveStrings(in: value))
            }
        } else if let string = object as? String {
            result.append(string)
        } else if let number = object as? NSNumber {
            result.append(number.stringValue)
        }
        return result
    }

    static func inferThunderboltGeneration(strings: [String]) -> Int? {
        for raw in strings {
            let compact = raw.lowercased().filter { $0.isLetter || $0.isNumber }
            for generation in [5, 4, 3] {
                if compact.contains("thunderbolt\(generation)") || compact.contains("tbt\(generation)") || compact.contains("tb\(generation)") {
                    return generation
                }
            }
        }
        return nil
    }

    static func normalizeVoltageVolts(_ raw: Double?) -> Double? {
        guard let raw else { return nil }
        if raw > 1_000 { return raw / 1_000 }
        return raw
    }

    static func normalizeCurrentAmps(_ raw: Double?) -> Double? {
        guard let raw else { return nil }
        if raw > 100 { return raw / 1_000 }
        return raw
    }

    static func firstNumericToken(in value: String) -> Double? {
        var token = ""
        var seenDigit = false
        var seenDot = false
        var seenMinus = false

        for character in value {
            if character == "-", token.isEmpty, !seenMinus {
                token.append(character)
                seenMinus = true
            } else if character.isNumber {
                token.append(character)
                seenDigit = true
            } else if character == ".", seenDigit, !seenDot {
                token.append(character)
                seenDot = true
            } else if seenDigit {
                break
            } else if character != "-" {
                token.removeAll(keepingCapacity: true)
                seenDot = false
                seenMinus = false
            }
        }

        guard seenDigit else { return nil }
        return Double(token)
    }
}
