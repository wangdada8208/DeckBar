import Foundation

public enum UsbCIORegistryParser {
    private enum Keys {
        static let serviceClass = KeyQuery(["IOServiceClass", "IOObjectClass", "IOClass", "IOServiceClassName", "class"])
        static let entryName = KeyQuery(["IORegistryEntryName", "IOName", "name", "_name"])
        static let usbProductName = KeyQuery(["USB Product Name", "usb_product_name", "productName"])

        static let externalConnected = KeyQuery(["ExternalConnected", "AppleRawExternalConnected"])
        static let adapterDetails = KeyQuery(["AdapterDetails", "adapter_details", "adapterDetails"])
        static let watts = KeyQuery(["Watts", "watts", "AdapterWatts", "adapter_watts"])
        static let voltage = KeyQuery(["Voltage", "voltage", "AdapterVoltage", "adapter_voltage"])
        static let current = KeyQuery(["Current", "current", "Amperage", "amperage", "AdapterCurrent", "adapter_current"])
        static let adapterDescription = KeyQuery(["Description", "description", "Name", "name"])
        static let isWireless = KeyQuery(["IsWireless", "isWireless", "is_wireless"])

        static let builtIn = KeyQuery(["BuiltIn", "built-in"])
        static let portTypeDescription = KeyQuery(["PortTypeDescription", "portTypeDescription"])
        static let ioPortName = KeyQuery(["PortDescription", "Description", "IORegistryEntryName", "name"])
        static let ioPortNumber = KeyQuery(["PortNumber", "portNumber", "port_number"])
        static let connectionActive = KeyQuery(["ConnectionActive", "connectionActive"])
        static let featuresEnabled = KeyQuery(["FeaturesEnabled", "featuresEnabled"])
        static let featuresSupported = KeyQuery(["FeaturesSupported", "featuresSupported"])
        static let ioPortChildren = KeyQuery(["IORegistryEntryChildren", "children"])
        static let childClass = KeyQuery(["IOServiceClass", "IOObjectClass", "IOClass", "IORegistryEntryName"])
        static let transportTypeDescription = KeyQuery(["TransportTypeDescription"])
        static let active = KeyQuery(["Active"])
        static let vendorIDSOP = KeyQuery(["Vendor ID (SOP)", "VendorID"])

        static let physicalPort = KeyQuery(["physical_port", "physicalPort", "port", "port_number", "portNumber", "receptacle_id", "receptacleID"])
        static let usbDeviceName = KeyQuery(["USB Product Name", "usb_product_name", "productName", "IORegistryEntryName", "name", "_name"])
        static let deviceSpeed = KeyQuery(["Device Speed", "device_speed", "deviceSpeed", "speed", "link_speed"])
        static let locationID = KeyQuery(["locationID", "location_id", "usb_location_id", "location"])
        static let usbChildren = KeyQuery(["IORegistryEntryChildren", "children", "_items", "items"])
        static let dpAltMode = KeyQuery(["dp_alt_mode_active", "displayport_alt_mode", "dpAltModeActive", "displayport_active"])
        static let vendorID = KeyQuery(["idVendor", "vendor_id", "vendorID"])
        static let productID = KeyQuery(["idProduct", "product_id", "productID"])

        static let typeCPhyID = KeyQuery(["AppleTypeCPhyID", "appleTypeCPhyID"])
        static let isCharging = KeyQuery(["isCharging", "is_charging", "chargerConnected", "charging", "powerSourceConnected"])
        static let powerRole = KeyQuery(["PowerRole", "power_role", "powerRole"])

        static let adapterType = KeyQuery(["Adapter Type", "adapter_type", "adapterType"])
        static let description = KeyQuery(["Description", "description"])
        static let receptacle = KeyQuery([
            "receptacle_id", "receptacleID", "receptacle",
            "Socket ID", "socket_id", "socketID",
            "port_number", "portNumber", "port"
        ])
        static let portName = KeyQuery(["port_name", "portName", "IORegistryEntryName", "name", "_name"])
        static let thunderboltSpeed = KeyQuery(["current_speed_key", "currentSpeedKey", "current_speed", "currentSpeed", "link_speed", "speed"])
        static let linkStatus = KeyQuery(["link_status", "linkStatus", "status"])
        static let deviceName = KeyQuery(["device_name", "deviceName", "connected_device", "connectedDeviceName"])
    }

    public static func parsePropertyList(data: Data) throws -> UsbCInspectionInput {
        let object: Any
        do {
            var format = PropertyListSerialization.PropertyListFormat.xml
            object = try PropertyListSerialization.propertyList(from: data, options: [], format: &format)
        } catch {
            throw UsbCParserError.invalidPropertyList
        }
        return parseProperties(object)
    }

    public static func parseProperties(_ object: Any) -> UsbCInspectionInput {
        var input = UsbCInspectionInput()
        for rawDictionary in UsbCValueExtractor.recursiveDictionaries(in: object) {
            let dictionary = NormalizedDictionary(rawDictionary)
            let identities = identityStrings(for: dictionary)
            if isIOPortDictionary(dictionary, identities: identities), let port = parseIOPort(dictionary) {
                input.typeCPhys.append(port)
            }
            if isSmartBatteryDictionary(dictionary, identities: identities) {
                let parsed = parseSmartBattery(dictionary)
                input.powerAdapters.append(contentsOf: parsed.adapters)
                input.typeCPhys.append(contentsOf: parsed.portEvidence)
            } else if isChargerDictionary(dictionary, identities: identities), let adapter = parseCharger(dictionary) {
                input.powerAdapters.append(adapter)
            }
            if isUSBHostDeviceDictionary(dictionary, identities: identities), let device = parseUSBHostDevice(dictionary) {
                input.usbDevices.append(device)
            }
            if isTypeCPhyDictionary(identities: identities), let phy = parseTypeCPhy(dictionary) {
                input.typeCPhys.append(phy)
            }
            if isThunderboltPortDictionary(dictionary, identities: identities), let port = parseThunderboltPort(dictionary) {
                input.thunderboltPorts.append(port)
            }
        }
        return input
    }

    static func identityStrings(for dictionary: NormalizedDictionary) -> [String] {
        [
            dictionary.string(for: Keys.serviceClass),
            dictionary.string(for: Keys.entryName),
            dictionary.string(for: Keys.usbProductName)
        ].compactMap { $0?.lowercased() }
    }

    static func isSmartBatteryDictionary(_ dictionary: NormalizedDictionary, identities: [String]) -> Bool {
        if identities.contains(where: { $0 == "applesmartbattery" }) { return true }
        return dictionary.containsNormalizedKey("portcontrollerinfo") || dictionary.containsNormalizedKey("powertelemetrydata")
    }

    static func parseSmartBattery(_ dictionary: NormalizedDictionary) -> (adapters: [UsbCPowerAdapterInfo], portEvidence: [UsbCTypeCPhyRecord]) {
        let externalConnected = dictionary.bool(for: Keys.externalConnected)
        guard externalConnected != false else { return ([], []) }

        let controllerEvidence = SmartBatteryTelemetryParser.portControllerEvidence(from: dictionary.raw)
        let activeControllers = controllerEvidence.filter(\.isActiveCharging)
        let inputWatts = SmartBatteryTelemetryParser.inputPowerWatts(from: dictionary.raw)

        let details = (dictionary.value(for: Keys.adapterDetails) as? [String: Any]).map(NormalizedDictionary.init)
        let watts = details?.double(for: Keys.watts)
        let rawVoltage = details?.double(for: Keys.voltage)
        let rawCurrent = details?.double(for: Keys.current)
        let description = details?.string(for: Keys.adapterDescription)
        let isWireless = details?.bool(for: Keys.isWireless) ?? false

        let hasAdapterMetrics = (watts ?? 0) > 0 || (rawVoltage ?? 0) > 0 || (rawCurrent ?? 0) > 0 || (inputWatts ?? 0) > 0
        guard hasAdapterMetrics else { return ([], []) }

        let singleActiveController = activeControllers.count == 1 ? activeControllers[0] : nil
        // When `FedVendorID` is available, leave `physicalPortKey` nil so `UsbCInspectorService`
        // can match by exact SOP Vendor ID against `IOPort` (safe even when MagSafe 3 shifts indices).
        // Otherwise only emit the 1-based port key when `IOPort` doesn't contradict it.
        let matchedVendorID = singleActiveController?.pdVendorID
        let fallbackPortKey: String? = (matchedVendorID == nil) ? singleActiveController.map { "port-\($0.zeroBasedIndex + 1)" } : nil

        let adapter = UsbCPowerAdapterInfo(
            watts: watts ?? singleActiveController?.maxPowerWatts,
            voltageVolts: UsbCValueExtractor.normalizeVoltageVolts(rawVoltage),
            currentAmps: UsbCValueExtractor.normalizeCurrentAmps(rawCurrent),
            inputWatts: inputWatts,
            description: description,
            isWireless: isWireless,
            physicalPortKey: fallbackPortKey,
            source: "ioreg-smartbattery",
            matchedVendorID: matchedVendorID
        )

        let portEvidence: [UsbCTypeCPhyRecord] = activeControllers.compactMap { entry in
            guard entry.pdVendorID == nil else { return nil }
            let key = "port-\(entry.zeroBasedIndex + 1)"
            return UsbCTypeCPhyRecord(
                name: "USB-C Port \(entry.zeroBasedIndex + 1)",
                physicalPortKey: key,
                isChargingPort: true,
                isChargingVerified: true,
                portKind: .usbC
            )
        }
        return ([adapter], portEvidence)
    }

    static func isIOPortDictionary(_ dictionary: NormalizedDictionary, identities: [String]) -> Bool {
        guard dictionary.containsNormalizedKey("porttypedescription") || identities.contains(where: { $0.contains("appletccontroller") }) else {
            return false
        }
        return dictionary.containsNormalizedKey("portnumber") || dictionary.containsNormalizedKey("connectionactive")
    }

    static func parseIOPort(_ dictionary: NormalizedDictionary) -> UsbCTypeCPhyRecord? {
        if let builtIn = dictionary.bool(for: Keys.builtIn), !builtIn {
            return nil
        }
        guard let portType = dictionary.string(for: Keys.portTypeDescription)?.lowercased() else {
            return nil
        }
        let portKind: UsbCPortKind
        let keyPrefix: String
        if portType.contains("magsafe") {
            portKind = .magSafe
            keyPrefix = "magsafe"
        } else if portType.contains("usb-c") || portType.contains("usb c") || portType.contains("type-c") || portType.contains("thunderbolt") {
            portKind = .usbC
            keyPrefix = "port"
        } else {
            return nil
        }

        let name = dictionary.string(for: Keys.ioPortName) ?? "Port"
        let portNumber = dictionary.int(for: Keys.ioPortNumber)
        guard let resolvedNumber = portNumber, resolvedNumber > 0 else { return nil }

        let connectionActive = dictionary.bool(for: Keys.connectionActive)
        let featuresEnabled = (dictionary.value(for: Keys.featuresEnabled) as? [Any] ?? [])
            .compactMap { ($0 as? String)?.lowercased() }
        let featuresSupported = (dictionary.value(for: Keys.featuresSupported) as? [Any] ?? [])
            .compactMap { ($0 as? String)?.lowercased() }
        let hasPowerInFeature = portKind == .magSafe
            || featuresEnabled.contains(where: { $0.contains("power in") })
            || featuresSupported.contains(where: { $0.contains("power in") })

        let children = (dictionary.value(for: Keys.ioPortChildren) as? [Any] ?? [])
            .compactMap { $0 as? [String: Any] }
        var ccActive = false
        var pdVendorID: Int?
        for rawChild in children {
            let child = NormalizedDictionary(rawChild)
            let childClass = child.string(for: Keys.childClass)?.lowercased() ?? ""
            let transportType = child.string(for: Keys.transportTypeDescription)?.lowercased() ?? ""
            if childClass.contains("transportstatecc") || childClass == "cc" || transportType == "cc" {
                if child.bool(for: Keys.active) == true {
                    ccActive = true
                }
                if let vendor = child.int(for: Keys.vendorIDSOP), vendor > 0 {
                    pdVendorID = vendor
                } else if let metadata = rawChild["Metadata"] as? [String: Any],
                          let vendor = NormalizedDictionary(metadata).int(for: Keys.vendorIDSOP), vendor > 0 {
                    pdVendorID = vendor
                }
            }
        }

        let effectiveActive = connectionActive ?? ccActive
        let isMagSafeCharging = portKind == .magSafe && effectiveActive

        return UsbCTypeCPhyRecord(
            name: name,
            physicalPortKey: "\(keyPrefix)-\(resolvedNumber)",
            capabilityMbps: nil,
            thunderboltGeneration: nil,
            isChargingPort: isMagSafeCharging,
            isChargingVerified: isMagSafeCharging,
            portKind: portKind,
            isConnectionActive: effectiveActive,
            hasPowerInFeature: hasPowerInFeature,
            pdVendorID: pdVendorID
        )
    }

    static func isChargerDictionary(_ dictionary: NormalizedDictionary, identities: [String]) -> Bool {
        if dictionary.containsNormalizedKey("adapterdetails") { return true }
        return identities.contains { $0.contains("pmucharger") || $0.contains("charger") }
    }

    static func parseCharger(_ dictionary: NormalizedDictionary) -> UsbCPowerAdapterInfo? {
        let details = (dictionary.value(for: Keys.adapterDetails) as? [String: Any]).map(NormalizedDictionary.init) ?? dictionary

        let watts = details.double(for: Keys.watts)
        let rawVoltage = details.double(for: Keys.voltage)
        let rawCurrent = details.double(for: Keys.current)
        let description = details.string(for: Keys.adapterDescription)
        let isWireless = details.bool(for: Keys.isWireless) ?? false
        let portKey = UsbCPhysicalPortKey.normalize(rawValue: dictionary.string(for: Keys.physicalPort))

        guard watts != nil || rawVoltage != nil || rawCurrent != nil || description != nil else { return nil }
        return UsbCPowerAdapterInfo(
            watts: watts,
            voltageVolts: UsbCValueExtractor.normalizeVoltageVolts(rawVoltage),
            currentAmps: UsbCValueExtractor.normalizeCurrentAmps(rawCurrent),
            description: description,
            isWireless: isWireless,
            physicalPortKey: portKey,
            source: "ioreg"
        )
    }

    static func isUSBHostDeviceDictionary(_ dictionary: NormalizedDictionary, identities: [String]) -> Bool {
        if dictionary.containsNormalizedKey("usbproductname") { return true }
        return identities.contains { $0.contains("iousbhostdevice") }
    }

    static func parseUSBHostDevice(_ dictionary: NormalizedDictionary) -> UsbCUSBDeviceRecord? {
        if let builtIn = dictionary.bool(for: Keys.builtIn), builtIn {
            return nil
        }
        let name = dictionary.string(for: Keys.usbDeviceName) ?? "Unknown USB Device"
        let speedValue = dictionary.value(for: Keys.deviceSpeed)
        let speedMbps = parseUSBDeviceSpeed(speedValue)
        let speedText = speedValue as? String
        let locationID = parseLocationID(dictionary.value(for: Keys.locationID))
        let children = (dictionary.value(for: Keys.usbChildren) as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        let childNames = UsbCSystemProfilerParser.descendantNames(in: children)
        let dpAltMode = dictionary.bool(for: Keys.dpAltMode) ?? false

        return UsbCUSBDeviceRecord(
            name: name,
            deviceKind: UsbCDeviceKind.infer(fromDeviceName: name),
            locationID: locationID,
            physicalPortKey: UsbCPhysicalPortKey.make(fromLocationID: locationID),
            depth: 0,
            speedMbps: speedMbps,
            speedText: speedText,
            vendorID: dictionary.string(for: Keys.vendorID),
            productID: dictionary.string(for: Keys.productID),
            childDeviceNames: childNames,
            isHub: !children.isEmpty || UsbCDeviceKind.infer(fromDeviceName: name) == .hub,
            dpAltModeActive: dpAltMode
        )
    }

    static func isTypeCPhyDictionary(identities: [String]) -> Bool {
        identities.contains { $0.contains("typecphy") || $0.contains("type-c phy") }
    }

    static func parseTypeCPhy(_ dictionary: NormalizedDictionary) -> UsbCTypeCPhyRecord? {
        let name = dictionary.string(for: Keys.entryName) ?? "USB-C PHY"
        let explicitKey = dictionary.string(for: Keys.physicalPort)
        let phyIndexKey: String? = dictionary.int(for: Keys.typeCPhyID).flatMap { $0 >= 0 ? "port-\($0 + 1)" : nil }
        let rawNormalizedName = typeCPhyPortKey(fromName: name)
        // Reject unindexed controller class names (e.g. "tb-applet8103typecphy") that occur when
        // IORegistryEntryGetName omits the "@N" location suffix.
        let safeNameKey = rawNormalizedName.flatMap { $0.hasPrefix("port-") ? $0 : nil }
        let physicalPortKey = UsbCPhysicalPortKey.normalize(rawValue: explicitKey) ?? phyIndexKey ?? safeNameKey
        guard let physicalPortKey else { return nil }

        let strings = UsbCValueExtractor.recursiveStrings(in: dictionary.raw)
        let generation = UsbCValueExtractor.inferThunderboltGeneration(strings: strings)
        let parsedSpeeds = strings.compactMap { UsbCSpeedParser.parseSpeedMbps($0) }
        var capability = parsedSpeeds.max()
        if capability == nil {
            if generation == 5 {
                capability = 80_000
            } else if generation == 3 || generation == 4 {
                capability = 40_000
            } else if strings.contains(where: { $0.lowercased().contains("usb4") }) {
                capability = 20_000
            }
        }

        let chargingBool = dictionary.bool(for: Keys.isCharging) ?? false
        let powerRole = dictionary.string(for: Keys.powerRole)?.lowercased()
        let isChargingPort = chargingBool || powerRole?.contains("source") == true || powerRole?.contains("charging") == true

        return UsbCTypeCPhyRecord(
            name: name,
            physicalPortKey: physicalPortKey,
            capabilityMbps: capability,
            thunderboltGeneration: generation,
            isChargingPort: isChargingPort
        )
    }

    static func typeCPhyPortKey(fromName name: String) -> String? {
        if let atIndex = name.lastIndex(of: "@") {
            let suffix = name[name.index(after: atIndex)...]
            if let zeroBasedPort = Int(suffix) {
                return "port-\(zeroBasedPort + 1)"
            }
        }
        return UsbCPhysicalPortKey.normalize(rawValue: name)
    }

    static func isThunderboltPortDictionary(_ dictionary: NormalizedDictionary, identities: [String]) -> Bool {
        if dictionary.containsNormalizedKey("receptacleid") || dictionary.containsNormalizedKey("receptacle") { return true }
        let isThunderbolt = identities.contains { $0.contains("iothunderboltport") || ($0.contains("thunderbolt") && $0.contains("port")) }
        guard isThunderbolt else { return false }

        // Reject internal Thunderbolt router tunnel/host adapters (NHI = 2, DP/HDMI = 917761,
        // PCIe = 1048833, USB = 2097409). Only Adapter Type 1 represents a physical Thunderbolt port.
        if let adapterType = dictionary.int(for: Keys.adapterType),
           adapterType != 1 {
            return false
        }
        if let description = dictionary.string(for: Keys.description)?.lowercased() {
            let internalMarkers = [
                "native host interface",
                "pcie adapter",
                "usb adapter",
                "dp or hdmi adapter",
                "displayport adapter",
                "hdmi adapter"
            ]
            if internalMarkers.contains(where: { description.contains($0) }) {
                return false
            }
        }
        return true
    }

    static func parseThunderboltPort(_ dictionary: NormalizedDictionary) -> UsbCThunderboltPortRecord? {
        // Prefer physical socket/receptacle identity over lane-level `Port Number` so dual-link
        // lanes (e.g., IOThunderboltPort@1 and @2 sharing Socket ID "1") collapse to one port.
        let receptacle = dictionary.string(for: Keys.receptacle)
        let name = dictionary.string(for: Keys.portName)
        let resolvedReceptacle = receptacle ?? name
        guard let resolvedReceptacle else { return nil }

        let speedValue = dictionary.value(for: Keys.thunderboltSpeed)
        let speedText = speedValue as? String
        let speedMbps = UsbCSpeedParser.parseSpeedMbps(speedText) ?? parseNumericLinkSpeed(speedValue)
        let linkStatus = dictionary.string(for: Keys.linkStatus)
        let deviceName = dictionary.string(for: Keys.deviceName)
        let generation = UsbCValueExtractor.inferThunderboltGeneration(strings: UsbCValueExtractor.recursiveStrings(in: dictionary.raw))
        let dpAltMode = dictionary.bool(for: Keys.dpAltMode) ?? false

        return UsbCThunderboltPortRecord(
            receptacleID: resolvedReceptacle,
            physicalPortKey: UsbCPhysicalPortKey.make(fromReceptacleID: resolvedReceptacle),
            portName: name,
            deviceName: deviceName,
            linkStatus: linkStatus,
            isConnected: nil,
            currentSpeedMbps: speedMbps,
            currentSpeedText: speedText,
            thunderboltGeneration: generation,
            dpAltModeActive: dpAltMode
        )
    }

    /// 唯一数值速率码表：USB device-speed 小码 (0...5)、Gb/s 小码 (10/20/40/80) 与直通 Mbps 白名单共用。
    static let speedCodeTable: [Int: Int] = [
        0: 2, 1: 12, 2: 480, 3: 5_000, 4: 10_000, 5: 20_000,
        10: 10_000, 20: 20_000, 40: 40_000, 80: 80_000,
        480: 480, 5_000: 5_000, 10_000: 10_000, 20_000: 20_000, 40_000: 40_000, 80_000: 80_000
    ]

    public static func parseUSBDeviceSpeed(_ value: Any?) -> Int? {
        if let string = value as? String {
            if let parsed = UsbCSpeedParser.parseSpeedMbps(string) { return parsed }
            // 纯数字字符串（如 "0" / "4800"）走数值码表，而不是静默丢弃。
            guard let code = UsbCValueExtractor.int(from: string) else { return nil }
            return speedFromCode(code)
        }
        guard let code = UsbCValueExtractor.int(from: value) else { return nil }
        return speedFromCode(code)
    }

    static func speedFromCode(_ code: Int) -> Int? {
        if let mapped = speedCodeTable[code] { return mapped }
        // 未知小码（如 6/99）不猜测；但落在合法 Mbps 域内的裸数值可直通。
        if code > 100, code <= UsbCSpeedParser.maximumPlausibleMbps { return code }
        return nil
    }

    static func parseNumericLinkSpeed(_ value: Any?) -> Int? {
        if let string = value as? String, let parsed = UsbCSpeedParser.parseSpeedMbps(string) { return parsed }
        guard let code = UsbCValueExtractor.int(from: value) else { return nil }
        return speedFromCode(code)
    }

    static func parseLocationID(_ value: Any?) -> String? {
        if let string = value as? String { return string }
        guard let int = UsbCValueExtractor.int(from: value) else { return nil }
        return String(format: "0x%08x", int)
    }
}
