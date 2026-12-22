import Foundation

public enum BluetoothBatteryParserError: Error, Equatable, Sendable {
    case invalidJSON
    case unsupportedRootObject
}

public enum BluetoothBatteryParser {
    // B-01/B-02 merge priority: later sources are fresher and override
    // earlier ones for the headline percent and charging state.
    // Sentinel percents (< 0 or > 100, e.g. -1 = unknown or
    // 255 = full-scale) are rejected, never clamped (B-03).
    private enum MergeSource {
        case hid
        case profiler
    }

    private struct MergeEntry {
        var addressKey: String?
        var nameKey: String
        var device: BluetoothPeripheralBattery
        var source: MergeSource
        var keptOwnIdentity = false
    }

    private enum Keys {
        static let transport = KeyQuery(["Transport", "transport"])
        static let bluetoothDevice = KeyQuery(["BluetoothDevice"])
        static let batteryPercent = KeyQuery(["BatteryPercent", "BatteryLevel", "battery_percent"])
        static let productName = KeyQuery(["Product", "DeviceName", "IORegistryEntryName", "Name"])
        static let address = KeyQuery(["DeviceAddress", "BD_ADDR", "SerialNumber", "Address"])
        static let usagePage = KeyQuery(["PrimaryUsagePage", "DeviceUsagePage"])
        static let usage = KeyQuery(["PrimaryUsage", "DeviceUsage"])
        static let batteryStatusFlags = KeyQuery(["BatteryStatusFlags", "battery_status_flags"])
        static let charging = KeyQuery(["Charging", "IsCharging", "is_charging"])

        static let profilerName = KeyQuery(["_name", "name"])
        static let profilerAddress = KeyQuery(["device_address", "address"])
        static let profilerMinorClass = KeyQuery(["device_minorType", "device_minorClassOfDevice", "minor_type"])
        static let profilerBatteryMain = KeyQuery(["device_batteryLevelMain", "device_batteryLevel", "battery_level"])
        static let profilerBatteryLeft = KeyQuery(["device_batteryLevelLeft"])
        static let profilerBatteryRight = KeyQuery(["device_batteryLevelRight"])
        static let profilerBatteryCase = KeyQuery(["device_batteryLevelCase"])
        static let profilerCharging = KeyQuery(["device_charging", "charging"])
    }

    public static func parseIOKitHIDDevices(_ dictionaries: [[String: Any]]) -> [BluetoothPeripheralBattery] {
        var entries: [MergeEntry] = []

        for dict in dictionaries {
            let wrapped = NormalizedDictionary(dict)

            // Explicit USB wins over a serial number that resembles a Bluetooth address.
            let transport = wrapped.string(for: Keys.transport)
            let link = transport?.lowercased()
            guard link?.contains("usb") != true else { continue }

            let explicitBluetooth = link?.contains("bluetooth") == true
                || wrapped.bool(for: Keys.bluetoothDevice) == true
            guard explicitBluetooth || link == nil else { continue }

            let batteryPercent = wrapped.int(for: Keys.batteryPercent)
            // B-03: reject sentinel percents instead of clamping them
            // into a fake 0% / 100% reading.
            if let batteryPercent, validPercent(batteryPercent) == nil { continue }
            guard batteryPercent != nil || explicitBluetooth else { continue }

            let name = wrapped.string(for: Keys.productName) ?? "蓝牙外设"
            if batteryPercent == nil && name == "蓝牙外设" { continue }
            if !explicitBluetooth && name.lowercased().contains("usb") { continue }

            let address = wrapped.string(for: Keys.address)
            let usagePage = wrapped.int(for: Keys.usagePage)
            let usage = wrapped.int(for: Keys.usage)
            let category = BluetoothPeripheralClassifier.classify(
                name: name,
                minorClass: nil,
                hidUsagePage: usagePage,
                hidUsage: usage
            )

            if !explicitBluetooth {
                let inferredHID = isBluetoothAddress(address) || category != .other
                guard inferredHID else { continue }
            }

            let statusFlags = wrapped.int(for: Keys.batteryStatusFlags)
            let explicitCharging = wrapped.bool(for: Keys.charging)
            let isCharging = explicitCharging ?? (statusFlags.map { ($0 & 0x01) != 0 } ?? false)

            let addressKey = normalizeAddress(address)
            let nameKey = normalizeName(name)
            let id = addressKey ?? "hid-\(nameKey)"
            let device = BluetoothPeripheralBattery(
                id: id,
                name: name,
                category: category,
                batteryPercent: batteryPercent,
                subBatteries: [],
                isCharging: isCharging,
                isConnected: true
            )
            upsert(MergeEntry(addressKey: addressKey, nameKey: nameKey, device: device, source: .hid), into: &entries)
        }

        return BluetoothPeripheralClassifier.sort(entries.map(\.device))
    }

    public static func parseSystemProfilerBluetooth(data: Data) throws -> [BluetoothPeripheralBattery] {
        let rootObject: Any
        do {
            rootObject = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw BluetoothBatteryParserError.invalidJSON
        }
        guard let root = rootObject as? [String: Any] else {
            throw BluetoothBatteryParserError.unsupportedRootObject
        }
        guard let controllers = root["SPBluetoothDataType"] as? [Any] else {
            return []
        }

        var entries: [MergeEntry] = []
        for controllerAny in controllers {
            guard let controller = controllerAny as? [String: Any] else { continue }
            let connectedArray = ["device_connected", "devices_connected"].flatMap {
                controller[$0] as? [Any] ?? []
            }
            for itemAny in connectedArray {
                guard let itemDict = itemAny as? [String: Any] else { continue }
                let wrappedItem = NormalizedDictionary(itemDict)
                if let explicitName = wrappedItem.string(for: Keys.profilerName) {
                    if let parsed = parseProfilerDevice(name: explicitName, attributes: wrappedItem) {
                        upsert(parsed, into: &entries)
                    }
                } else {
                    for (deviceName, value) in itemDict {
                        guard let attributes = value as? [String: Any] else { continue }
                        if let parsed = parseProfilerDevice(name: deviceName, attributes: NormalizedDictionary(attributes)) {
                            upsert(parsed, into: &entries)
                        }
                    }
                }
            }
        }

        return BluetoothPeripheralClassifier.sort(entries.map(\.device))
    }

    public static func addingAudioDevices(_ names: [String], to devices: [BluetoothPeripheralBattery]) -> [BluetoothPeripheralBattery] {
        var known = Set(devices.map { normalizeName($0.name) })
        var result = devices
        for name in names {
            let key = normalizeName(name)
            guard !key.isEmpty, known.insert(key).inserted else { continue }
            result.append(.init(id: "audio-\(key)", name: name, category: .headphones,
                                batteryPercent: nil, isConnected: true))
        }
        return BluetoothPeripheralClassifier.sort(result)
    }

    public static func merge(
        ioKitDevices: [BluetoothPeripheralBattery],
        profilerDevices: [BluetoothPeripheralBattery]
    ) -> [BluetoothPeripheralBattery] {
        var entries: [MergeEntry] = []

        // B-01: the profiler snapshot is applied last so its (fresher,
        // audio-capable) readings override possibly stale HID values,
        // including an explicit not-charging state. See
        // findMatchIndex for the B-02 identity rules.
        for device in ioKitDevices {
            let entry = MergeEntry(
                addressKey: extractAddressKey(from: device.id),
                nameKey: normalizeName(device.name),
                device: device,
                source: .hid
            )
            upsert(entry, into: &entries)
        }

        for device in profilerDevices {
            let entry = MergeEntry(
                addressKey: extractAddressKey(from: device.id),
                nameKey: normalizeName(device.name),
                device: device,
                source: .profiler
            )
            upsert(entry, into: &entries)
        }

        return BluetoothPeripheralClassifier.sort(entries.map(\.device))
    }

    private static func parseProfilerDevice(name: String, attributes: NormalizedDictionary) -> MergeEntry? {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

        let address = attributes.string(for: Keys.profilerAddress)
        let minorClass = attributes.string(for: Keys.profilerMinorClass)
        let category = BluetoothPeripheralClassifier.classify(name: name, minorClass: minorClass)

        let mainPercent = parsePercent(attributes.value(for: Keys.profilerBatteryMain))
        let leftPercent = parsePercent(attributes.value(for: Keys.profilerBatteryLeft))
        let rightPercent = parsePercent(attributes.value(for: Keys.profilerBatteryRight))
        let casePercent = parsePercent(attributes.value(for: Keys.profilerBatteryCase))

        var subBatteries: [BluetoothSubBattery] = []
        if let leftPercent { subBatteries.append(BluetoothSubBattery(label: "左耳", percent: leftPercent)) }
        if let rightPercent { subBatteries.append(BluetoothSubBattery(label: "右耳", percent: rightPercent)) }
        if let casePercent { subBatteries.append(BluetoothSubBattery(label: "充电盒", percent: casePercent)) }

        let effectivePercent = mainPercent ?? [leftPercent, rightPercent].compactMap { $0 }.min()
        let rawCharging = attributes.value(for: Keys.profilerCharging)
        let isCharging = UsbCValueExtractor.bool(from: rawCharging)
            ?? (UsbCValueExtractor.string(from: rawCharging)?.lowercased().contains("yes") == true)

        let addressKey = normalizeAddress(address)
        let nameKey = normalizeName(name)
        let id = addressKey ?? "bt-\(nameKey)"

        let device = BluetoothPeripheralBattery(
            id: id,
            name: name,
            category: category,
            batteryPercent: effectivePercent,
            subBatteries: subBatteries,
            isCharging: isCharging,
            isConnected: true
        )
        return MergeEntry(addressKey: addressKey, nameKey: nameKey, device: device, source: .profiler)
    }

    private static func parsePercent(_ value: Any?) -> Int? {
        guard let value else { return nil }
        if let int = value as? Int {
            return validPercent(int)
        }
        if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "%", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let int = Int(trimmed) {
                return validPercent(int)
            }
            if let double = Double(trimmed) {
                return validPercent(Int(double.rounded()))
            }
            return nil
        }
        if let int = UsbCValueExtractor.int(from: value) {
            return validPercent(int)
        }
        return nil
    }

    // B-03: only look-alike true values inside 0...100 are accepted.
    // Sentinels such as -1 (unknown) or 255 (full-scale marker) must never
    // be clamped into a believable reading.
    private static func validPercent(_ value: Int) -> Int? {
        (0...100).contains(value) ? value : nil
    }

    private static func isBluetoothAddress(_ raw: String?) -> Bool {
        normalizeAddress(raw) != nil
    }

    private static func upsert(_ incoming: MergeEntry, into entries: inout [MergeEntry]) {
        if let index = findMatchIndex(for: incoming, in: entries) {
            let existing = entries[index]
            // B-02: two entries that both carry distinct addresses are two
            // different physical devices even when the names collide; keep
            // them apart instead of letting the name channel merge them.
            if let kept = existing.addressKey, let offered = incoming.addressKey, kept != offered {
                entries.append(incoming)
                return
            }
            // B-01: sources are applied in freshness order, so the incoming
            // (later) reading wins for percent/charging/sub-batteries and a
            // stale value can never permanently mask a newer one. A nil
            // incoming percent falls back to the existing reading instead
            // of erasing it, and the address (when known) stays stable.
            let mergedAddress = existing.addressKey ?? incoming.addressKey
            let mergedCategory = existing.device.category != .other ? existing.device.category : incoming.device.category
            let mergedBattery = incoming.device.batteryPercent ?? existing.device.batteryPercent
            let mergedSubs = incoming.device.subBatteries.isEmpty ? existing.device.subBatteries : incoming.device.subBatteries
            let mergedCharging = incoming.device.isCharging
            let mergedName = existing.device.name.count >= incoming.device.name.count ? existing.device.name : incoming.device.name
            let mergedID = mergedAddress ?? existing.device.id
            let matchedByAddress = incoming.addressKey != nil && existing.addressKey == incoming.addressKey

            entries[index] = MergeEntry(
                addressKey: mergedAddress,
                nameKey: existing.nameKey,
                device: BluetoothPeripheralBattery(
                    id: mergedID,
                    name: mergedName,
                    category: mergedCategory,
                    batteryPercent: mergedBattery,
                    subBatteries: mergedSubs,
                    isCharging: mergedCharging,
                    isConnected: existing.device.isConnected || incoming.device.isConnected
                ),
                source: existing.source,
                keptOwnIdentity: existing.keptOwnIdentity || incoming.keptOwnIdentity || !matchedByAddress
            )
        } else {
            // B-02: a nameless duplicate (same name, no address on either
            // side) keeps its own row with a numbered suffix so two
            // same-model devices never collapse into one line.
            var identity = incoming
            if identity.addressKey == nil {
                let sameNameCount = entries.count { $0.nameKey == identity.nameKey }
                if sameNameCount > 0 {
                    let suffix = sameNameCount + 1
                    identity.device = BluetoothPeripheralBattery(
                        id: "\(identity.device.id)#\(suffix)",
                        name: identity.device.name,
                        category: identity.device.category,
                        batteryPercent: identity.device.batteryPercent,
                        subBatteries: identity.device.subBatteries,
                        isCharging: identity.device.isCharging,
                        isConnected: identity.device.isConnected
                    )
                    identity.keptOwnIdentity = true
                }
            }
            entries.append(identity)
        }
    }

    private static func findMatchIndex(for incoming: MergeEntry, in entries: [MergeEntry]) -> Int? {
        if let addressKey = incoming.addressKey,
           let idx = entries.firstIndex(where: { $0.addressKey == addressKey }) {
            return idx
        }
        // B-02: name-based matching is only safe when the name identifies a
        // single entry. When several entries share the name, or the single
        // match actually carries a different known address, or the match
        // already absorbed a name-based merge, the devices must not be
        // merged on name alone.
        let named = entries.enumerated().filter { $0.element.nameKey == incoming.nameKey }
        guard named.count == 1, let only = named.first else { return nil }
        let existing = only.element
        if existing.keptOwnIdentity {
            return nil
        }
        if let offered = incoming.addressKey, let known = existing.addressKey, known != offered {
            return nil
        }
        if existing.source == incoming.source {
            // Same-source reports of one physical device (e.g. seen under
            // two registry classes in one snapshot) carry identical
            // readings. Different readings under the same name mean a
            // second, distinct device that must keep its own row.
            let isDuplicateReport = existing.device.batteryPercent == incoming.device.batteryPercent
                && existing.device.isCharging == incoming.device.isCharging
                && existing.device.subBatteries == incoming.device.subBatteries
            return isDuplicateReport ? only.offset : nil
        }
        return only.offset
    }

    private static func normalizeAddress(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let hex = raw.lowercased().filter { $0.isHexDigit }
        guard hex.count == 12 else { return nil }
        return hex
    }

    private static func extractAddressKey(from id: String) -> String? {
        let hex = id.lowercased().filter { $0.isHexDigit }
        return hex.count == 12 ? hex : nil
    }

    private static func normalizeName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
