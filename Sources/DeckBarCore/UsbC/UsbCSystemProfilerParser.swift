import Foundation

public enum UsbCSystemProfilerParser {
    public static func parse(data: Data) throws -> UsbCInspectionInput {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data, options: [])
        } catch {
            throw UsbCParserError.invalidJSON
        }
        guard let root = object as? [String: Any] else {
            throw UsbCParserError.unsupportedRootObject
        }

        var input = UsbCInspectionInput()
        if let usbSection = root["SPUSBDataType"] {
            input.usbDevices = parseUSBSection(usbSection)
        }
        if let thunderboltSection = root["SPThunderboltDataType"] {
            input.thunderboltPorts = parseThunderboltSection(thunderboltSection)
        }
        if let powerSection = root["SPPowerDataType"] {
            input.powerAdapters = parsePowerSection(powerSection)
        }
        return input
    }

    public static func parseSpeedMbps(_ text: String?) -> Int? {
        UsbCSpeedParser.parseSpeedMbps(text)
    }

    static func parseUSBSection(_ object: Any) -> [UsbCUSBDeviceRecord] {
        guard let buses = object as? [Any] else { return [] }
        var records: [UsbCUSBDeviceRecord] = []
        for bus in buses {
            guard let busDictionary = bus as? [String: Any] else { continue }
            let items = (UsbCValueExtractor.value(busDictionary, keys: ["_items", "items", "devices"]) as? [Any]) ?? []
            for item in items {
                if let itemDictionary = item as? [String: Any] {
                    records.append(contentsOf: parseUSBDeviceTree(itemDictionary, depth: 0, inheritedPortKey: nil))
                }
            }
        }
        return records
    }

    static func parseUSBDeviceTree(_ dictionary: [String: Any], depth: Int, inheritedPortKey: String?) -> [UsbCUSBDeviceRecord] {
        let name = UsbCValueExtractor.string(dictionary, keys: ["_name", "name", "USB Product Name", "usb_product_name"]) ?? "Unknown USB Device"
        let locationID = UsbCValueExtractor.string(dictionary, keys: ["location_id", "locationID", "location", "usb_location_id"])
        let physicalPortKey = UsbCPhysicalPortKey.make(fromLocationID: locationID) ?? inheritedPortKey
        let speedText = UsbCValueExtractor.string(dictionary, keys: ["device_speed", "speed", "link_speed", "current_speed", "negotiated_speed"])
        let speedMbps = UsbCSpeedParser.parseSpeedMbps(speedText)
        let childDictionaries = (UsbCValueExtractor.value(dictionary, keys: ["_items", "items", "devices"]) as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        let childNames = descendantNames(in: childDictionaries)
        let inferredKind = UsbCDeviceKind.infer(fromDeviceName: name)
        let isHub = !childDictionaries.isEmpty || inferredKind == .hub
        let dpAltMode = UsbCValueExtractor.bool(dictionary, keys: ["dp_alt_mode_active", "displayport_alt_mode", "dpAltModeActive", "displayport_active"]) ?? false

        let record = UsbCUSBDeviceRecord(
            name: name,
            deviceKind: inferredKind,
            locationID: locationID,
            physicalPortKey: physicalPortKey,
            depth: depth,
            speedMbps: speedMbps,
            speedText: speedText,
            vendorID: UsbCValueExtractor.string(dictionary, keys: ["vendor_id", "vendorID"]),
            productID: UsbCValueExtractor.string(dictionary, keys: ["product_id", "productID"]),
            childDeviceNames: childNames,
            isHub: isHub,
            dpAltModeActive: dpAltMode
        )

        var result = [record]
        for child in childDictionaries {
            result.append(contentsOf: parseUSBDeviceTree(child, depth: depth + 1, inheritedPortKey: physicalPortKey))
        }
        return result
    }

    static func descendantNames(in dictionaries: [[String: Any]]) -> [String] {
        var names: [String] = []
        for dictionary in dictionaries {
            if let name = UsbCValueExtractor.string(dictionary, keys: ["_name", "name", "USB Product Name", "usb_product_name"]) {
                names.append(name)
            }
            let children = (UsbCValueExtractor.value(dictionary, keys: ["_items", "items", "devices"]) as? [Any] ?? []).compactMap { $0 as? [String: Any] }
            names.append(contentsOf: descendantNames(in: children))
        }
        return names
    }

    static func parseThunderboltSection(_ object: Any) -> [UsbCThunderboltPortRecord] {
        let dictionaries = thunderboltPortDictionaries(in: object)
        var records: [UsbCThunderboltPortRecord] = dictionaries.compactMap { dictionary -> UsbCThunderboltPortRecord? in
            let receptacleID = UsbCValueExtractor.string(dictionary, keys: ["receptacle_id", "receptacle_id_key", "receptacleID", "receptacle", "port_number", "portNumber"])
            let portName = UsbCValueExtractor.string(dictionary, keys: ["port_name", "portName", "_name", "name"])
            let resolvedReceptacle = receptacleID ?? portName.flatMap { name in
                UsbCPhysicalPortKey.normalize(rawValue: name)?.replacingOccurrences(of: "port-", with: "")
            }
            guard let receptacle = resolvedReceptacle, !receptacle.isEmpty else { return nil }

            let childNames = (UsbCValueExtractor.value(dictionary, keys: ["_items", "items", "devices"]) as? [Any] ?? [])
                .compactMap { $0 as? [String: Any] }
                .compactMap { UsbCValueExtractor.string($0, keys: ["device_name", "device_name_key", "deviceName", "_name", "name"]) }
            let explicitDeviceName = UsbCValueExtractor.string(dictionary, keys: ["device_name", "device_name_key", "deviceName", "connected_device", "connectedDeviceName"])
            let ownName = UsbCValueExtractor.string(dictionary, keys: ["_name", "name"])
            let ownNameLooksLikePort = ownName?.lowercased().contains("port") == true || ownName?.lowercased().contains("bus") == true
            let deviceName = explicitDeviceName ?? childNames.first ?? (ownNameLooksLikePort ? nil : ownName)

            let speedText = UsbCValueExtractor.string(dictionary, keys: ["current_speed_key", "current_speed", "link_speed", "speed", "negotiated_speed"])
            let speedMbps = UsbCSpeedParser.parseSpeedMbps(speedText)
            let linkStatus = UsbCValueExtractor.string(dictionary, keys: ["receptacle_status_key", "receptacle_status", "link_status", "link_status_key", "linkStatus", "status"])
            let generation = UsbCValueExtractor.inferThunderboltGeneration(strings: UsbCValueExtractor.recursiveStrings(in: dictionary))
            let dpAltMode = UsbCValueExtractor.bool(dictionary, keys: ["dp_alt_mode_active", "displayport_alt_mode", "dpAltModeActive", "displayport_active"]) ?? childNames.contains { UsbCDeviceKind.infer(fromDeviceName: $0) == .display }

            return UsbCThunderboltPortRecord(
                receptacleID: receptacle,
                physicalPortKey: UsbCPhysicalPortKey.make(fromReceptacleID: receptacle),
                portName: portName,
                deviceName: deviceName,
                linkStatus: linkStatus,
                isConnected: nil,
                currentSpeedMbps: speedMbps,
                currentSpeedText: speedText,
                thunderboltGeneration: generation,
                dpAltModeActive: dpAltMode
            )
        }

        let connectedIndices = records.indices.filter { records[$0].isConnected && records[$0].deviceName?.isEmpty != false }
        let deviceNames = thunderboltDeviceNames(in: object)
        if connectedIndices.count == 1, let index = connectedIndices.first, let inferredDeviceName = deviceNames.first {
            records[index].deviceName = inferredDeviceName
        }
        return records
    }

    static func thunderboltDeviceNames(in object: Any) -> [String] {
        var names: [String] = []
        if let dictionary = object as? [String: Any] {
            if let items = UsbCValueExtractor.value(dictionary, keys: ["_items", "items", "devices"]) as? [Any] {
                for item in items {
                    guard let itemDictionary = item as? [String: Any] else { continue }
                    if let name = UsbCValueExtractor.string(itemDictionary, keys: ["device_name_key", "device_name", "deviceName", "_name", "name"]) {
                        let lowered = name.lowercased()
                        if !lowered.contains("port") && !lowered.contains("bus") {
                            names.append(name)
                        }
                    }
                    names.append(contentsOf: thunderboltDeviceNames(in: itemDictionary))
                }
            }
            for (key, value) in dictionary where key != "_items" && key != "items" && key != "devices" {
                names.append(contentsOf: thunderboltDeviceNames(in: value))
            }
        } else if let array = object as? [Any] {
            for value in array {
                names.append(contentsOf: thunderboltDeviceNames(in: value))
            }
        }
        return names
    }

    static func thunderboltPortDictionaries(in object: Any) -> [[String: Any]] {
        UsbCValueExtractor.recursiveDictionaries(in: object).filter { dictionary in
            let normalizedKeys = Set(dictionary.keys.map(UsbCValueExtractor.normalizedKey))
            if normalizedKeys.contains("receptacleid") || normalizedKeys.contains("receptacleidkey") || normalizedKeys.contains("receptacle") {
                return true
            }
            let ownName = UsbCValueExtractor.string(dictionary, keys: ["port_name", "portName", "_name", "name"])?.lowercased() ?? ""
            return ownName.contains("thunderbolt") && ownName.contains("port")
        }
    }

    static func parsePowerSection(_ object: Any) -> [UsbCPowerAdapterInfo] {
        var adapters: [UsbCPowerAdapterInfo] = []
        for dictionary in UsbCValueExtractor.recursiveDictionaries(in: object) {
            let normalizedKeys = Set(dictionary.keys.map(UsbCValueExtractor.normalizedKey))
            let hasChargerContext = normalizedKeys.contains { $0.contains("charger") || $0.contains("acadapter") }
            guard hasChargerContext else { continue }

            let watts = UsbCValueExtractor.double(dictionary, keys: ["sppower_ac_charger_watts", "charger_watts", "watts", "Watts", "wattage"])
            let rawVoltage = UsbCValueExtractor.double(dictionary, keys: ["sppower_ac_charger_voltage", "charger_voltage", "voltage", "Voltage"])
            let rawCurrent = UsbCValueExtractor.double(dictionary, keys: ["sppower_ac_charger_amperage", "sppower_ac_charger_current", "charger_current", "current", "amperage", "Current"])
            let description = UsbCValueExtractor.string(dictionary, keys: ["sppower_ac_charger_description", "sppower_ac_charger_name", "description", "Description", "name", "_name"])
            let isWireless = UsbCValueExtractor.bool(dictionary, keys: ["sppower_ac_charger_iswireless", "is_wireless", "isWireless", "IsWireless"]) ?? false

            guard watts != nil || rawVoltage != nil || rawCurrent != nil else { continue }
            adapters.append(
                UsbCPowerAdapterInfo(
                    watts: watts,
                    voltageVolts: UsbCValueExtractor.normalizeVoltageVolts(rawVoltage),
                    currentAmps: UsbCValueExtractor.normalizeCurrentAmps(rawCurrent),
                    description: description,
                    isWireless: isWireless,
                    physicalPortKey: nil,
                    source: "system_profiler"
                )
            )
        }
        return adapters
    }
}
