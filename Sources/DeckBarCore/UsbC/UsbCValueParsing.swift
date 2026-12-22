import Foundation

public enum UsbCNumberScanner {
    /// 所有文本数值扫描的唯一入口。超长数字串可能得到 inf，因此必须同时校验有限性。
    public static func firstDecimalNumber(in value: String, allowLeadingMinus: Bool = false) -> Double? {
        var token = ""
        var seenDigit = false
        var seenDot = false
        var seenMinus = false

        for character in value {
            if allowLeadingMinus, character == "-", token.isEmpty, !seenMinus {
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
            } else {
                token.removeAll(keepingCapacity: true)
                seenDot = false
                seenMinus = false
            }
        }

        guard seenDigit, let number = Double(token), number.isFinite else { return nil }
        return number
    }
}

public enum UsbCSpeedParser {
    /// USB-C 协商速率的合法安全上限。更高值只可能是畸形或污染数据，必须拒绝而非钳成假速率。
    public static let maximumPlausibleMbps = 120_000

    public static func parseSpeedMbps(_ rawValue: String?) -> Int? {
        guard let rawValue else { return nil }
        let original = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !original.isEmpty else { return nil }
        let value = original.lowercased().replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: ",", with: "")

        let tokens = wordTokens(value)
        if tokens.contains("lowspeed") || containsWholePhrase(value, "low speed") {
            return 2
        }
        if tokens.contains("fullspeed") || containsWholePhrase(value, "full speed") {
            return 12
        }
        if tokens.contains("highspeed") || containsWholePhrase(value, "high speed") {
            return 480
        }

        let hasGigaUnit = hasUnit(value, giga: true)
        let hasMegaUnit = hasUnit(value, giga: false)

        if hasGigaUnit || hasMegaUnit, let number = speedNumberBeforeUnit(in: value, giga: hasGigaUnit) {
            return clampedMbps(number * (hasGigaUnit ? 1_000 : 1) * Double(laneMultiplier(in: value, gigaUnit: hasGigaUnit)))
        }

        if tokens.contains("superspeedplus") || containsWholePhrase(value, "super speed plus") {
            return numericTokens(value).contains("20") ? 20_000 : 10_000
        }
        if tokens.contains("superspeed") || containsWholePhrase(value, "super speed") {
            return 5_000
        }
        if hasUnit(value, name: "mb") || value.contains("480 mb") {
            if let number = speedNumberBeforeUnit(in: value, giga: false) {
                return clampedMbps(number)
            }
        }
        return nil
    }

    static func clampedMbps(_ value: Double) -> Int? {
        guard value.isFinite, value >= 0, value <= Double(maximumPlausibleMbps) else { return nil }
        return Int(value.rounded())
    }

    static func wordTokens(_ value: String) -> Set<String> {
        var tokens: Set<String> = []
        var current = ""
        for character in value {
            if character.isLetter {
                current.append(character)
            } else {
                if !current.isEmpty { tokens.insert(current) }
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty { tokens.insert(current) }
        return tokens
    }

    static func numericTokens(_ value: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        for character in value {
            if character.isNumber {
                current.append(character)
            } else {
                if !current.isEmpty { tokens.append(current) }
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    static func containsWholePhrase(_ value: String, _ phrase: String) -> Bool {
        value.split(whereSeparator: { !$0.isLetter }).map(String.init).joined(separator: " ").contains(phrase)
            || value.contains(phrase)
    }

    static func hasUnit(_ value: String, giga: Bool) -> Bool {
        let units = giga
            ? ["gb/s", "gbps", "gb/sec", "gbit/s", "gbitps", "gbit/sec", "gigabit"]
            : ["mb/s", "mbps", "mb/sec", "mbit/s", "mbitps", "mbit/sec"]
        if units.contains(where: { value.contains($0) }) { return true }
        return hasShortUnit(value, prefix: giga ? "gb" : "mb")
    }

    static func hasUnit(_ value: String, name: String) -> Bool {
        hasShortUnit(value, prefix: name)
    }

    private static func hasShortUnit(_ value: String, prefix: String) -> Bool {
        let characters = Array(value)
        for index in characters.indices {
            guard String(characters[index...]).hasPrefix(prefix) else { continue }
            // 裸 gb/mb 必须紧跟数字（如 "5gb"/"480mb"），避免无关字母串误判。
            guard index > characters.startIndex, characters[characters.index(before: index)].isNumber else { continue }
            let after = characters.index(after: index + prefix.count - 1)
            if after == characters.endIndex { return true }
            let next = characters[after]
            if !next.isLetter, !next.isNumber { return true }
            if next.isLetter {
                let rest = String(characters[after...])
                if rest.hasPrefix("/s") || rest.hasPrefix("ps") || rest.hasPrefix("/sec") { return true }
            }
        }
        return false
    }

    private static func speedNumberBeforeUnit(in value: String, giga: Bool) -> Double? {
        let unitNames = giga
            ? ["gb/s", "gbps", "gb/sec", "gbit/s", "gbitps", "gbit/sec", "gigabit", "gb", "gbit"]
            : ["mb/s", "mbps", "mb/sec", "mbit/s", "mbitps", "mbit/sec", "mb", "mbit"]
        var bestStart: String.Index?
        var bestUnit: String = ""
        for unit in unitNames {
            if let range = value.range(of: unit) {
                if bestStart == nil || range.lowerBound < bestStart! || (range.lowerBound == bestStart && unit.count > bestUnit.count) {
                    bestStart = range.lowerBound
                    bestUnit = unit
                }
            }
        }
        guard let bestStart else { return nil }
        let beforeUnit = String(value[..<bestStart])
        return lastDecimalNumber(in: beforeUnit)
    }

    static func lastDecimalNumber(in value: String) -> Double? {
        var result: Double?
        var token = ""
        var seenDigit = false
        var seenDot = false
        func finish() {
            if seenDigit, let number = Double(token), number.isFinite { result = number }
            token.removeAll(keepingCapacity: true)
            seenDigit = false
            seenDot = false
        }
        for character in value {
            if character.isNumber {
                token.append(character)
                seenDigit = true
            } else if character == ".", seenDigit, !seenDot {
                token.append(character)
                seenDot = true
            } else {
                finish()
            }
        }
        finish()
        return result
    }

    static func laneMultiplier(in value: String, gigaUnit: Bool) -> Int {
        guard gigaUnit else { return 1 }
        let characters = Array(value)
        // 倍率 token 必须出现在速率数字之后（如 "10 Gb/s x2"），前缀 "x2 10Gb/s" 不是通道倍率。
        guard let unitStart = value.range(of: "gb/s")?.lowerBound ?? value.range(of: "gbps")?.lowerBound ?? value.range(of: "gb")?.lowerBound else { return 1 }
        var multiplier: Int?
        for index in characters.indices where characters[index] == "x" {
            guard value.index(value.startIndex, offsetBy: index) >= unitStart else { continue }
            let afterX = characters.index(after: index)
            guard afterX < characters.endIndex, let lane = Int(String(characters[afterX])), [1, 2, 4].contains(lane) else { continue }
            let beforeOK = index == characters.startIndex || characters[characters.index(before: index)].isWhitespace
            let afterLaneIndex = characters.index(after: afterX)
            let afterOK = afterLaneIndex == characters.endIndex || !characters[afterLaneIndex].isNumber
            if beforeOK, afterOK { multiplier = lane }
        }
        return multiplier ?? 1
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
        if let integer = Int(exactly: value) { return String(integer) }
        let scaled = (value * 100).rounded()
        if let hundredths = Int(exactly: abs(scaled)) {
            let whole = hundredths / 100
            let fraction = hundredths % 100
            let sign = scaled < 0 ? "-" : ""
            if fraction == 0 { return "\(sign)\(whole)" }
            if fraction % 10 == 0 { return "\(sign)\(whole).\(fraction / 10)" }
            let padding = fraction < 10 ? "0" : ""
            return "\(sign)\(whole).\(padding)\(fraction)"
        }
        var formatted = String(format: "%.2f", scaled / 100)
        while formatted.last == "0" { formatted.removeLast() }
        if formatted.last == "." { formatted.removeLast() }
        return formatted
    }

}

public enum UsbCPhysicalPortKey {
    public static func make(fromReceptacleID receptacleID: String) -> String {
        let firstComponent = receptacleID.split(separator: "/").first.map(String.init) ?? receptacleID
        if let numeric = parseInteger(firstComponent) {
            return "port-\(numeric)"
        }
        if let portNumber = trailingPortNumber(in: receptacleID) {
            return "port-\(portNumber)"
        }
        let cleaned = receptacleID.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" }
        if cleaned.isEmpty { return "tb-unknown" }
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
        if key.hasPrefix("magsafe-"), let number = Int(key.dropFirst(8)) {
            return (1_000 + number, key)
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

struct KeyQuery: Sendable {
    let exactKeys: [String]
    let normalizedKeys: [String]

    init(_ keys: [String]) {
        self.exactKeys = keys
        var seen: Set<String> = []
        var normalized: [String] = []
        normalized.reserveCapacity(keys.count)
        for key in keys {
            let normalizedKey = UsbCValueExtractor.normalizedKey(key)
            if seen.insert(normalizedKey).inserted {
                normalized.append(normalizedKey)
            }
        }
        self.normalizedKeys = normalized
    }
}

final class NormalizedDictionary {
    let raw: [String: Any]
    private var normalizedMap: [String: Any]?

    init(_ raw: [String: Any]) {
        self.raw = raw
    }

    func containsNormalizedKey(_ normalizedKey: String) -> Bool {
        guard !raw.isEmpty else { return false }
        return normalizedIndex()[normalizedKey] != nil
    }

    func value(for query: KeyQuery) -> Any? {
        for key in query.exactKeys {
            if let value = raw[key] { return value }
        }
        guard !raw.isEmpty else { return nil }
        let index = normalizedIndex()
        for key in query.normalizedKeys {
            if let value = index[key] { return value }
        }
        return nil
    }

    func string(for query: KeyQuery) -> String? {
        UsbCValueExtractor.string(from: value(for: query))
    }

    func int(for query: KeyQuery) -> Int? {
        UsbCValueExtractor.int(from: value(for: query))
    }

    func double(for query: KeyQuery) -> Double? {
        UsbCValueExtractor.double(from: value(for: query))
    }

    func bool(for query: KeyQuery) -> Bool? {
        UsbCValueExtractor.bool(from: value(for: query))
    }

    private func normalizedIndex() -> [String: Any] {
        if let normalizedMap { return normalizedMap }
        var map = [String: Any](minimumCapacity: raw.count)
        for (key, value) in raw {
            let normalized = UsbCValueExtractor.normalizedKey(key)
            if map[normalized] == nil {
                map[normalized] = value
            }
        }
        normalizedMap = map
        return map
    }
}

enum UsbCValueExtractor {
    static func normalizedKey(_ key: String) -> String {
        let utf8 = key.utf8
        var bytes: [UInt8] = []
        var needsTransform = false
        var index = utf8.startIndex
        while index < utf8.endIndex {
            let byte = utf8[index]
            if byte >= 128 {
                return key.lowercased().filter { $0.isLetter || $0.isNumber }
            }
            let isLowerOrDigit = (byte >= 97 && byte <= 122) || (byte >= 48 && byte <= 57)
            if isLowerOrDigit {
                if needsTransform {
                    bytes.append(byte)
                }
            } else {
                if !needsTransform {
                    needsTransform = true
                    bytes.reserveCapacity(utf8.count)
                    bytes.append(contentsOf: utf8[..<index])
                }
                if byte >= 65 && byte <= 90 {
                    bytes.append(byte + 32)
                }
            }
            utf8.formIndex(after: &index)
        }
        return needsTransform ? String(decoding: bytes, as: UTF8.self) : key
    }

    private static func matchedValue(_ dictionary: [String: Any], keys: [String]) -> Any? {
        for key in keys {
            if let value = dictionary[key] { return value }
        }
        let wanted = Set(keys.map(normalizedKey))
        for (key, value) in dictionary where wanted.contains(normalizedKey(key)) {
            return value
        }
        return nil
    }

    static func string(_ dictionary: [String: Any], keys: [String]) -> String? {
        string(from: matchedValue(dictionary, keys: keys))
    }

    static func string(from value: Any?) -> String? {
        if let string = value as? String, !string.isEmpty { return string }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    static func value(_ dictionary: [String: Any], keys: [String]) -> Any? {
        matchedValue(dictionary, keys: keys)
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
            if let double = firstNumericToken(in: cleaned) { return Int(exactly: double.rounded()) }
        }
        return nil
    }

    static func double(from value: Any?) -> Double? {
        if let double = value as? Double { return double.isFinite ? double : nil }
        if let int = value as? Int { return Double(int) }
        if let number = value as? NSNumber {
            let result = number.doubleValue
            return result.isFinite ? result : nil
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
            if ["yes", "true", "1", "connected", "active", "enabled", "up", "link up", "linkup", "on"].contains(normalized) { return true }
            if ["no", "false", "0", "disconnected", "inactive", "disabled", "off", "down", "link down", "linkdown"].contains(normalized) { return false }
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
        var best: Int?
        for raw in strings {
            let tokens = raw.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            for (index, token) in tokens.enumerated() {
                var candidate: Int?
                if ["thunderbolt", "tb", "tbt"].contains(token), index + 1 < tokens.count, let next = Int(tokens[index + 1]), [3, 4, 5].contains(next) {
                    candidate = next
                } else if token.hasPrefix("thunderbolt"), let next = Int(token.dropFirst("thunderbolt".count)), [3, 4, 5].contains(next) {
                    candidate = next
                } else if token.hasPrefix("tbt"), token.count == 4, let next = Int(token.dropFirst(3)), [3, 4, 5].contains(next) {
                    candidate = next
                } else if token.hasPrefix("tb"), token.count == 3, let next = Int(token.dropFirst(2)), [3, 4, 5].contains(next) {
                    candidate = next
                }
                if let candidate { best = max(best ?? candidate, candidate) }
            }
        }
        return best
    }

    static func normalizeVoltageVolts(_ raw: Double?) -> Double? {
        guard let raw, raw.isFinite, raw > 0 else { return nil }
        let volts = raw >= 1_000 ? raw / 1_000 : raw
        guard volts <= 60 else { return nil }
        return volts
    }

    static func normalizeCurrentAmps(_ raw: Double?) -> Double? {
        guard let raw, raw.isFinite, raw > 0 else { return nil }
        let amps = raw >= 100 ? raw / 1_000 : raw
        guard amps <= 10 else { return nil }
        return amps
    }

    static func firstNumericToken(in value: String) -> Double? {
        UsbCNumberScanner.firstDecimalNumber(in: value, allowLeadingMinus: true)
    }
}
