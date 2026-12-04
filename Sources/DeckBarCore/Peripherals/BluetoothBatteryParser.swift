import Foundation

public enum BluetoothBatteryParserError: Error, Equatable, Sendable {
    case invalidJSON
    case unsupportedRootObject
}

public enum BluetoothBatteryParser {
    private struct MergeEntry {
        var addressKey: String?
        var nameKey: String
        var device: BluetoothPeripheralBattery
    }

    public static func parseIOKitHIDDevices(_ dictionaries: [[String: Any]]) -> [BluetoothPeripheralBattery] {
        var entries: [MergeEntry] = []

        for dict in dictionaries {
            let transport = UsbCValueExtractor.string(dict, keys: ["Transport", "transport"])
            let address = UsbCValueExtractor.string(dict, keys: ["DeviceAddress", "BD_ADDR", "SerialNumber", "Address"])
            let isBluetooth = (transport?.lowercased().contains("bluetooth") == true)
                || (UsbCValueExtractor.bool(dict, keys: ["BluetoothDevice"]) == true)
            guard isBluetooth || (transport == nil && address?.contains(":") == true) || (transport == nil && address?.contains("-") == true) else {
                continue
            }

            let batteryPercent = UsbCValueExtractor.int(dict, keys: ["BatteryPercent", "BatteryLevel", "battery_percent"])
            let statusFlags = UsbCValueExtractor.int(dict, keys: ["BatteryStatusFlags", "battery_status_flags"])
            let explicitCharging = UsbCValueExtractor.bool(dict, keys: ["Charging", "IsCharging", "is_charging"])
            let isCharging = explicitCharging ?? (statusFlags.map { ($0 & 0x01) != 0 } ?? false)

            guard let batteryPercent else { continue }
            let clampedPercent = min(100, max(0, batteryPercent))

            let name = UsbCValueExtractor.string(dict, keys: ["Product", "DeviceName", "IORegistryEntryName", "Name"])
                ?? "蓝牙外设"
            let usagePage = UsbCValueExtractor.int(dict, keys: ["PrimaryUsagePage", "DeviceUsagePage"])
            let usage = UsbCValueExtractor.int(dict, keys: ["PrimaryUsage", "DeviceUsage"])
            let category = BluetoothPeripheralClassifier.classify(
                name: name,
                minorClass: nil,
                hidUsagePage: usagePage,
                hidUsage: usage
            )

            let addressKey = normalizeAddress(address)
            let nameKey = normalizeName(name)
            let id = addressKey ?? "hid-\(nameKey)"
            let device = BluetoothPeripheralBattery(
                id: id,
                name: name,
                category: category,
                batteryPercent: clampedPercent,
                subBatteries: [],
                isCharging: isCharging,
                isConnected: true
            )
            upsert(MergeEntry(addressKey: addressKey, nameKey: nameKey, device: device), into: &entries)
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
            guard let connectedArray = UsbCValueExtractor.value(controller, keys: ["device_connected", "devices_connected"]) as? [Any] else {
                continue
            }
            for itemAny in connectedArray {
                guard let itemDict = itemAny as? [String: Any] else { continue }
                if let explicitName = UsbCValueExtractor.string(itemDict, keys: ["_name", "name"]) {
                    if let parsed = parseProfilerDevice(name: explicitName, attributes: itemDict) {
                        upsert(parsed, into: &entries)
                    }
                } else {
                    for (deviceName, value) in itemDict {
                        guard let attributes = value as? [String: Any] else { continue }
                        if let parsed = parseProfilerDevice(name: deviceName, attributes: attributes) {
                            upsert(parsed, into: &entries)
                        }
                    }
                }
            }
        }

        return BluetoothPeripheralClassifier.sort(entries.map(\.device))
    }

    public static func merge(
        ioKitDevices: [BluetoothPeripheralBattery],
        connectedRecords: [BluetoothConnectedDeviceRecord],
        profilerDevices: [BluetoothPeripheralBattery]
    ) -> [BluetoothPeripheralBattery] {
        var entries: [MergeEntry] = []

        for device in ioKitDevices {
            let entry = MergeEntry(
                addressKey: extractAddressKey(from: device.id),
                nameKey: normalizeName(device.name),
                device: device
            )
            upsert(entry, into: &entries)
        }

        for device in profilerDevices {
            let entry = MergeEntry(
                addressKey: extractAddressKey(from: device.id),
                nameKey: normalizeName(device.name),
                device: device
            )
            upsert(entry, into: &entries)
        }

        for record in connectedRecords where record.isConnected {
            let addressKey = normalizeAddress(record.address)
            let nameKey = normalizeName(record.name)
            let inferredCategory = BluetoothPeripheralClassifier.classify(
                name: record.name,
                minorClass: record.minorClass
            )

            if let index = findMatchIndex(addressKey: addressKey, nameKey: nameKey, in: entries) {
                let current = entries[index].device
                if current.category == .other, inferredCategory != .other {
                    entries[index].device = BluetoothPeripheralBattery(
                        id: current.id,
                        name: current.name,
                        category: inferredCategory,
                        batteryPercent: current.batteryPercent,
                        subBatteries: current.subBatteries,
                        isCharging: current.isCharging,
                        isConnected: true
                    )
                }
            } else if inferredCategory != .other {
                let id = addressKey ?? record.id
                let device = BluetoothPeripheralBattery(
                    id: id,
                    name: record.name,
                    category: inferredCategory,
                    batteryPercent: nil,
                    subBatteries: [],
                    isCharging: false,
                    isConnected: true
                )
                upsert(MergeEntry(addressKey: addressKey, nameKey: nameKey, device: device), into: &entries)
            }
        }

        return BluetoothPeripheralClassifier.sort(entries.map(\.device))
    }

    private static func parseProfilerDevice(name: String, attributes: [String: Any]) -> MergeEntry? {
        let address = UsbCValueExtractor.string(attributes, keys: ["device_address", "address"])
        let minorClass = UsbCValueExtractor.string(attributes, keys: ["device_minorType", "device_minorClassOfDevice", "minor_type"])
        let category = BluetoothPeripheralClassifier.classify(name: name, minorClass: minorClass)

        let mainPercent = parsePercent(UsbCValueExtractor.value(attributes, keys: ["device_batteryLevelMain", "device_batteryLevel", "battery_level"]))
        let leftPercent = parsePercent(UsbCValueExtractor.value(attributes, keys: ["device_batteryLevelLeft"]))
        let rightPercent = parsePercent(UsbCValueExtractor.value(attributes, keys: ["device_batteryLevelRight"]))
        let casePercent = parsePercent(UsbCValueExtractor.value(attributes, keys: ["device_batteryLevelCase"]))

        var subBatteries: [BluetoothSubBattery] = []
        if let leftPercent { subBatteries.append(BluetoothSubBattery(label: "左耳", percent: leftPercent)) }
        if let rightPercent { subBatteries.append(BluetoothSubBattery(label: "右耳", percent: rightPercent)) }
        if let casePercent { subBatteries.append(BluetoothSubBattery(label: "充电盒", percent: casePercent)) }

        let effectivePercent = mainPercent ?? [leftPercent, rightPercent].compactMap { $0 }.min()
        let chargingText = UsbCValueExtractor.string(attributes, keys: ["device_charging", "charging"])?.lowercased()
        let isCharging = UsbCValueExtractor.bool(attributes, keys: ["device_charging", "charging"])
            ?? (chargingText?.contains("yes") == true)

        guard effectivePercent != nil || !subBatteries.isEmpty else {
            return nil
        }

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
        return MergeEntry(addressKey: addressKey, nameKey: nameKey, device: device)
    }

    private static func parsePercent(_ value: Any?) -> Int? {
        guard let value else { return nil }
        if let int = value as? Int {
            return min(100, max(0, int))
        }
        if let string = value as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "%", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let int = Int(trimmed) {
                return min(100, max(0, int))
            }
            if let double = Double(trimmed) {
                return min(100, max(0, Int(double.rounded())))
            }
            return nil
        }
        if let int = UsbCValueExtractor.int(from: value) {
            return min(100, max(0, int))
        }
        return nil
    }

    private static func upsert(_ incoming: MergeEntry, into entries: inout [MergeEntry]) {
        if let index = findMatchIndex(addressKey: incoming.addressKey, nameKey: incoming.nameKey, in: entries) {
            let existing = entries[index]
            let mergedAddress = existing.addressKey ?? incoming.addressKey
            let mergedCategory = existing.device.category != .other ? existing.device.category : incoming.device.category
            let mergedBattery = existing.device.batteryPercent ?? incoming.device.batteryPercent
            let mergedSubs = existing.device.subBatteries.isEmpty ? incoming.device.subBatteries : existing.device.subBatteries
            let mergedCharging = existing.device.isCharging || incoming.device.isCharging
            let mergedName = existing.device.name.count >= incoming.device.name.count ? existing.device.name : incoming.device.name
            let mergedID = mergedAddress ?? existing.device.id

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
                )
            )
        } else {
            entries.append(incoming)
        }
    }

    private static func findMatchIndex(addressKey: String?, nameKey: String, in entries: [MergeEntry]) -> Int? {
        if let addressKey,
           let idx = entries.firstIndex(where: { $0.addressKey == addressKey }) {
            return idx
        }
        return entries.firstIndex(where: { $0.nameKey == nameKey })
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
