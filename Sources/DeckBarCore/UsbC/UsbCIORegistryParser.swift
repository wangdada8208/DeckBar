import Foundation

public enum UsbCIORegistryParser {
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
        for dictionary in UsbCValueExtractor.recursiveDictionaries(in: object) {
            let identities = identityStrings(for: dictionary)
            let normalizedKeys = Set(dictionary.keys.map(UsbCValueExtractor.normalizedKey))
            if isIOPortDictionary(dictionary, normalizedKeys: normalizedKeys, identities: identities), let parsed = parseIOPortWithPower(dictionary) {
                input.typeCPhys.append(parsed.phy)
                input.powerAdapters.append(contentsOf: parsed.powerAdapters)
            }
            if isSmartBatteryDictionary(dictionary, normalizedKeys: normalizedKeys, identities: identities) {
                let parsed = parseSmartBattery(dictionary)
                input.powerAdapters.append(contentsOf: parsed.adapters)
                input.typeCPhys.append(contentsOf: parsed.portEvidence)
            } else if isChargerDictionary(dictionary, normalizedKeys: normalizedKeys, identities: identities), let adapter = parseCharger(dictionary) {
                input.powerAdapters.append(adapter)
            }
            if isUSBHostDeviceDictionary(dictionary, normalizedKeys: normalizedKeys, identities: identities), let device = parseUSBHostDevice(dictionary) {
                input.usbDevices.append(device)
            }
            if isTypeCPhyDictionary(dictionary, identities: identities), let phy = parseTypeCPhy(dictionary) {
                input.typeCPhys.append(phy)
            }
            if isThunderboltPortDictionary(dictionary, normalizedKeys: normalizedKeys, identities: identities), let port = parseThunderboltPort(dictionary) {
                input.thunderboltPorts.append(port)
            }
        }
        return input
    }

    static func identityStrings(for dictionary: [String: Any]) -> [String] {
        [
            UsbCValueExtractor.string(dictionary, keys: ["IOServiceClass", "IOObjectClass", "IOClass", "IOServiceClassName", "class"]),
            UsbCValueExtractor.string(dictionary, keys: ["IORegistryEntryName", "IOName", "name", "_name"]),
            UsbCValueExtractor.string(dictionary, keys: ["USB Product Name", "usb_product_name", "productName"])
        ].compactMap { $0?.lowercased() }
    }

    static func isSmartBatteryDictionary(_ dictionary: [String: Any], normalizedKeys: Set<String>, identities: [String]) -> Bool {
        if identities.contains(where: { $0 == "applesmartbattery" }) { return true }
        return normalizedKeys.contains("portcontrollerinfo") || normalizedKeys.contains("powertelemetrydata")
    }

    static func parseSmartBattery(_ dictionary: [String: Any]) -> (adapters: [UsbCPowerAdapterInfo], portEvidence: [UsbCTypeCPhyRecord]) {
        let externalConnected = UsbCValueExtractor.bool(dictionary, keys: ["ExternalConnected", "AppleRawExternalConnected"])
        guard externalConnected != false else { return ([], []) }

        let controllerEvidence = SmartBatteryTelemetryParser.portControllerEvidence(from: dictionary)
        let activeControllers = controllerEvidence.filter(\.isActiveCharging)
        let inputWatts = SmartBatteryTelemetryParser.inputPowerWatts(from: dictionary)

        let adapterObject = UsbCValueExtractor.value(dictionary, keys: ["AdapterDetails", "adapter_details", "adapterDetails"])
        let details = adapterObject as? [String: Any]
        let watts = details.flatMap { UsbCValueExtractor.double($0, keys: ["Watts", "watts", "AdapterWatts", "adapter_watts"]) }
        let rawVoltage = details.flatMap { UsbCValueExtractor.double($0, keys: ["Voltage", "voltage", "AdapterVoltage", "adapter_voltage"]) }
        let rawCurrent = details.flatMap { UsbCValueExtractor.double($0, keys: ["Current", "current", "Amperage", "amperage", "AdapterCurrent", "adapter_current"]) }
        let description = details.flatMap { UsbCValueExtractor.string($0, keys: ["Description", "description", "Name", "name"]) }
        let isWireless = details.flatMap { UsbCValueExtractor.bool($0, keys: ["IsWireless", "isWireless", "is_wireless"]) } ?? false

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

    static func isIOPortDictionary(_ dictionary: [String: Any], normalizedKeys: Set<String>, identities: [String]) -> Bool {
        guard normalizedKeys.contains("porttypedescription") || identities.contains(where: { $0.contains("appletccontroller") }) else {
            return false
        }
        return normalizedKeys.contains("portnumber") || normalizedKeys.contains("connectionactive")
    }

    static func parseIOPort(_ dictionary: [String: Any]) -> UsbCTypeCPhyRecord? {
        parseIOPortWithPower(dictionary)?.phy
    }

    static func parseIOPortWithPower(_ dictionary: [String: Any]) -> (phy: UsbCTypeCPhyRecord, powerAdapters: [UsbCPowerAdapterInfo])? {
        if let builtIn = UsbCValueExtractor.bool(dictionary, keys: ["BuiltIn", "built-in"]), !builtIn {
            return nil
        }
        guard let portType = UsbCValueExtractor.string(dictionary, keys: ["PortTypeDescription", "portTypeDescription"])?.lowercased() else {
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

        let name = UsbCValueExtractor.string(dictionary, keys: ["PortDescription", "Description", "IORegistryEntryName", "name"]) ?? "Port"
        let portNumber = UsbCValueExtractor.int(dictionary, keys: ["PortNumber", "portNumber", "port_number"])
        guard let resolvedNumber = portNumber, resolvedNumber > 0 else { return nil }
        let portKey = "\(keyPrefix)-\(resolvedNumber)"

        let connectionActive = UsbCValueExtractor.bool(dictionary, keys: ["ConnectionActive", "connectionActive"])
        let featuresEnabled = (UsbCValueExtractor.value(dictionary, keys: ["FeaturesEnabled", "featuresEnabled"]) as? [Any] ?? [])
            .compactMap { ($0 as? String)?.lowercased() }
        let featuresSupported = (UsbCValueExtractor.value(dictionary, keys: ["FeaturesSupported", "featuresSupported"]) as? [Any] ?? [])
            .compactMap { ($0 as? String)?.lowercased() }
        let hasPowerInFeature = portKind == .magSafe
            || featuresEnabled.contains(where: { $0.contains("power in") })
            || featuresSupported.contains(where: { $0.contains("power in") })

        let transportsActive = (UsbCValueExtractor.value(dictionary, keys: ["TransportsActive", "transportsActive"]) as? [Any] ?? [])
            .compactMap { ($0 as? String)?.lowercased() }
        let hpdAsserted = UsbCValueExtractor.bool(dictionary, keys: ["HPDAsserted", "hpdAsserted"]) == true
        var dpAltModeActive = transportsActive.contains(where: { $0.contains("displayport") }) || hpdAsserted
        var dpDisplayName: String?
        var dpDisplayProductID: Int?
        var dpLinkRateText: String?
        var dpLaneCount: Int?

        let children = (UsbCValueExtractor.value(dictionary, keys: ["IORegistryEntryChildren", "children"]) as? [Any] ?? [])
            .compactMap { $0 as? [String: Any] }
        var ccActive = false
        var pdVendorID: Int?
        var powerAdapters: [UsbCPowerAdapterInfo] = []

        for child in children {
            let childClass = UsbCValueExtractor.string(child, keys: ["IOServiceClass", "IOObjectClass", "IOClass", "IORegistryEntryName"])?.lowercased() ?? ""
            let transportType = UsbCValueExtractor.string(child, keys: ["TransportTypeDescription"])?.lowercased() ?? ""
            let featureType = UsbCValueExtractor.string(child, keys: ["FeatureTypeDescription"])?.lowercased() ?? ""

            if childClass.contains("transportstatecc") || childClass == "cc" || transportType == "cc" {
                if UsbCValueExtractor.bool(child, keys: ["Active"]) == true {
                    ccActive = true
                }
                if let vendor = UsbCValueExtractor.int(child, keys: ["Vendor ID (SOP)", "VendorID"]), vendor > 0 {
                    pdVendorID = vendor
                } else if let metadata = child["Metadata"] as? [String: Any],
                          let vendor = UsbCValueExtractor.int(metadata, keys: ["Vendor ID (SOP)", "VendorID"]), vendor > 0 {
                    pdVendorID = vendor
                }
            } else if childClass.contains("transportstatedisplayport") || transportType == "displayport" {
                let dpChildActive = UsbCValueExtractor.bool(child, keys: ["Active"]) == true
                let hpdDescription = UsbCValueExtractor.string(child, keys: ["HPD_StateDescription"])?.lowercased() ?? ""
                let hpdState = UsbCValueExtractor.int(child, keys: ["HPD_State"])
                if dpChildActive || hpdDescription == "high" || hpdState == 2 {
                    dpAltModeActive = true
                }
                if dpAltModeActive {
                    let metadata = child["Metadata"] as? [String: Any]
                    if let productName = UsbCValueExtractor.string(child, keys: ["ProductName"])
                        ?? metadata.flatMap({ UsbCValueExtractor.string($0, keys: ["ProductName"]) }) {
                        dpDisplayName = productName
                    }
                    if let productID = UsbCValueExtractor.int(child, keys: ["ProductID"])
                        ?? metadata.flatMap({ UsbCValueExtractor.int($0, keys: ["ProductID"]) }), productID > 0 {
                        dpDisplayProductID = productID
                    }
                    if let linkRate = UsbCValueExtractor.string(child, keys: ["LinkRateDescription"]) {
                        dpLinkRateText = linkRate
                    }
                    if let lanes = UsbCValueExtractor.int(child, keys: ["LaneCount"]), lanes > 0 {
                        dpLaneCount = lanes
                    }
                }
            } else if childClass.contains("featurepowerin") || featureType == "power in" {
                let grandchildren = (UsbCValueExtractor.value(child, keys: ["IORegistryEntryChildren", "children"]) as? [Any] ?? [])
                    .compactMap { $0 as? [String: Any] }
                for source in grandchildren {
                    guard let winning = source["WinningPowerSourceOption"] as? [String: Any] else { continue }
                    let rawPowerMw = UsbCValueExtractor.double(winning, keys: ["Max Power (mW)", "MaxPower"])
                    let watts = rawPowerMw.flatMap { $0 > 0 ? ($0 >= 1_000 ? $0 / 1_000 : $0) : nil }
                    let rawVoltage = UsbCValueExtractor.double(winning, keys: ["Voltage (mV)", "Voltage"])
                    let rawCurrent = UsbCValueExtractor.double(winning, keys: ["Max Current (mA)", "Current"])
                    let voltage = UsbCValueExtractor.normalizeVoltageVolts(rawVoltage)
                    let current = UsbCValueExtractor.normalizeCurrentAmps(rawCurrent)
                    guard (watts ?? 0) > 0 || (voltage ?? 0) > 0 || (current ?? 0) > 0 else { continue }
                    let sourceName = UsbCValueExtractor.string(source, keys: ["PowerSourceName", "IORegistryEntryName"])
                    powerAdapters.append(UsbCPowerAdapterInfo(
                        watts: watts,
                        voltageVolts: voltage,
                        currentAmps: current,
                        description: sourceName.map { "\($0) 供电" },
                        isWireless: false,
                        physicalPortKey: portKey,
                        source: "ioreg-ioport-pd"
                    ))
                }
            }
        }

        let effectiveActive = connectionActive ?? ccActive
        let isMagSafeCharging = portKind == .magSafe && effectiveActive
        let activePowerAdapters = effectiveActive ? powerAdapters : []
        let activeDP = effectiveActive && dpAltModeActive

        let phy = UsbCTypeCPhyRecord(
            name: name,
            physicalPortKey: portKey,
            capabilityMbps: nil,
            thunderboltGeneration: nil,
            isChargingPort: isMagSafeCharging,
            isChargingVerified: isMagSafeCharging,
            portKind: portKind,
            isConnectionActive: effectiveActive,
            hasPowerInFeature: hasPowerInFeature,
            pdVendorID: pdVendorID,
            dpAltModeActive: activeDP,
            dpDisplayName: activeDP ? dpDisplayName : nil,
            dpDisplayProductID: activeDP ? dpDisplayProductID : nil,
            dpLinkRateText: activeDP ? dpLinkRateText : nil,
            dpLaneCount: activeDP ? dpLaneCount : nil
        )
        return (phy, activePowerAdapters)
    }

    static func isChargerDictionary(_ dictionary: [String: Any], normalizedKeys: Set<String>, identities: [String]) -> Bool {
        if normalizedKeys.contains("adapterdetails") { return true }
        return identities.contains { $0.contains("pmucharger") || $0.contains("charger") }
    }

    static func parseCharger(_ dictionary: [String: Any]) -> UsbCPowerAdapterInfo? {
        let adapterObject = UsbCValueExtractor.value(dictionary, keys: ["AdapterDetails", "adapter_details", "adapterDetails"])
        let details = adapterObject as? [String: Any] ?? dictionary

        let watts = UsbCValueExtractor.double(details, keys: ["Watts", "watts", "AdapterWatts", "adapter_watts"])
        let rawVoltage = UsbCValueExtractor.double(details, keys: ["Voltage", "voltage", "AdapterVoltage", "adapter_voltage"])
        let rawCurrent = UsbCValueExtractor.double(details, keys: ["Current", "current", "Amperage", "amperage", "AdapterCurrent", "adapter_current"])
        let description = UsbCValueExtractor.string(details, keys: ["Description", "description", "Name", "name"])
        let isWireless = UsbCValueExtractor.bool(details, keys: ["IsWireless", "isWireless", "is_wireless"]) ?? false
        let portKey = UsbCPhysicalPortKey.normalize(rawValue: UsbCValueExtractor.string(dictionary, keys: ["physical_port", "physicalPort", "port", "port_number", "portNumber", "receptacle_id", "receptacleID"]))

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

    static func isUSBHostDeviceDictionary(_ dictionary: [String: Any], normalizedKeys: Set<String>, identities: [String]) -> Bool {
        if normalizedKeys.contains("usbproductname") { return true }
        return identities.contains { $0.contains("iousbhostdevice") }
    }

    static func parseUSBHostDevice(_ dictionary: [String: Any]) -> UsbCUSBDeviceRecord? {
        if let builtIn = UsbCValueExtractor.bool(dictionary, keys: ["BuiltIn", "built-in"]), builtIn {
            return nil
        }
        let name = UsbCValueExtractor.string(dictionary, keys: ["USB Product Name", "usb_product_name", "productName", "IORegistryEntryName", "name", "_name"]) ?? "Unknown USB Device"
        let speedValue = UsbCValueExtractor.value(dictionary, keys: ["Device Speed", "device_speed", "deviceSpeed", "speed", "link_speed"])
        let speedMbps = parseUSBDeviceSpeed(speedValue)
        let speedText = speedValue as? String
        let locationID = parseLocationID(UsbCValueExtractor.value(dictionary, keys: ["locationID", "location_id", "usb_location_id", "location"]))
        let children = (UsbCValueExtractor.value(dictionary, keys: ["IORegistryEntryChildren", "children", "_items", "items"]) as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        let childNames = UsbCSystemProfilerParser.descendantNames(in: children)
        let dpAltMode = UsbCValueExtractor.bool(dictionary, keys: ["dp_alt_mode_active", "displayport_alt_mode", "dpAltModeActive", "displayport_active"]) ?? false

        return UsbCUSBDeviceRecord(
            name: name,
            deviceKind: UsbCDeviceKind.infer(fromDeviceName: name),
            locationID: locationID,
            physicalPortKey: UsbCPhysicalPortKey.make(fromLocationID: locationID),
            depth: 0,
            speedMbps: speedMbps,
            speedText: speedText,
            vendorID: UsbCValueExtractor.string(dictionary, keys: ["idVendor", "vendor_id", "vendorID"]),
            productID: UsbCValueExtractor.string(dictionary, keys: ["idProduct", "product_id", "productID"]),
            childDeviceNames: childNames,
            isHub: !children.isEmpty || UsbCDeviceKind.infer(fromDeviceName: name) == .hub,
            dpAltModeActive: dpAltMode
        )
    }

    static func isTypeCPhyDictionary(_ dictionary: [String: Any], identities: [String]) -> Bool {
        identities.contains { $0.contains("typecphy") || $0.contains("type-c phy") }
    }

    static func parseTypeCPhy(_ dictionary: [String: Any]) -> UsbCTypeCPhyRecord? {
        let name = UsbCValueExtractor.string(dictionary, keys: ["IORegistryEntryName", "IOName", "name", "_name"]) ?? "USB-C PHY"
        let explicitKey = UsbCValueExtractor.string(dictionary, keys: ["physical_port", "physicalPort", "port", "port_number", "portNumber", "receptacle_id", "receptacleID"])
        let phyIndexKey: String? = UsbCValueExtractor.int(dictionary, keys: ["AppleTypeCPhyID", "appleTypeCPhyID"]).flatMap { $0 >= 0 ? "port-\($0 + 1)" : nil }
        let rawNormalizedName = typeCPhyPortKey(fromName: name)
        // Reject unindexed controller class names (e.g. "tb-applet8103typecphy") that occur when
        // IORegistryEntryGetName omits the "@N" location suffix.
        let safeNameKey = rawNormalizedName.flatMap { $0.hasPrefix("port-") ? $0 : nil }
        let physicalPortKey = UsbCPhysicalPortKey.normalize(rawValue: explicitKey) ?? phyIndexKey ?? safeNameKey
        guard let physicalPortKey else { return nil }

        // Exclude DisplayPort per-lane clock/link dictionaries (e.g. "5.40Gbps/lane (HBR2)")
        // so DP lane rates are never misreported as USB/Thunderbolt port capability.
        let nonDisplayPortDict = dictionary.filter { key, _ in
            let normalized = UsbCValueExtractor.normalizedKey(key)
            return !normalized.contains("displayportpclk")
                && !normalized.contains("displayporttunnel")
                && !normalized.contains("typecphylane")
                && !normalized.contains("typecphyusb2")
        }
        let strings = UsbCValueExtractor.recursiveStrings(in: nonDisplayPortDict)
        let generation = UsbCValueExtractor.inferThunderboltGeneration(strings: strings)
        let parsedSpeeds = strings
            .filter { !$0.lowercased().contains("/lane") }
            .compactMap { UsbCSpeedParser.parseSpeedMbps($0) }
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

        var dpAltModeActive = false
        var dpLinkRateText: String?
        if let lanes = dictionary["AppleTypeCPhyLane"] as? [String: Any] {
            dpAltModeActive = lanes.values.contains { value in
                guard let lane = value as? [String: Any] else { return false }
                let transport = UsbCValueExtractor.string(lane, keys: ["Transport"])?.lowercased() ?? ""
                let powerLevel = UsbCValueExtractor.string(lane, keys: ["Power Level"])?.lowercased() ?? ""
                return transport == "displayport" && powerLevel == "on"
            }
        }
        if dpAltModeActive, let pclk = dictionary["AppleTypeCPhyDisplayPortPclk"] as? [String: Any] {
            for value in pclk.values {
                if let entry = value as? [String: Any],
                   let rate = UsbCValueExtractor.string(entry, keys: ["Link Rate"]) {
                    dpLinkRateText = rate
                    break
                }
            }
        }

        let chargingBool = UsbCValueExtractor.bool(dictionary, keys: ["isCharging", "is_charging", "chargerConnected", "charging", "powerSourceConnected"]) ?? false
        let powerRole = UsbCValueExtractor.string(dictionary, keys: ["PowerRole", "power_role", "powerRole"])?.lowercased()
        let isChargingPort = chargingBool || powerRole?.contains("source") == true || powerRole?.contains("charging") == true

        return UsbCTypeCPhyRecord(
            name: name,
            physicalPortKey: physicalPortKey,
            capabilityMbps: capability,
            thunderboltGeneration: generation,
            isChargingPort: isChargingPort,
            dpAltModeActive: dpAltModeActive,
            dpLinkRateText: dpLinkRateText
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

    static func isThunderboltPortDictionary(_ dictionary: [String: Any], normalizedKeys: Set<String>, identities: [String]) -> Bool {
        if normalizedKeys.contains("receptacleid") || normalizedKeys.contains("receptacle") { return true }
        let isThunderbolt = identities.contains { $0.contains("iothunderboltport") || ($0.contains("thunderbolt") && $0.contains("port")) }
        guard isThunderbolt else { return false }

        // Reject internal Thunderbolt router tunnel/host adapters (NHI = 2, DP/HDMI = 917761,
        // PCIe = 1048833, USB = 2097409). Only Adapter Type 1 represents a physical Thunderbolt port.
        if let adapterType = UsbCValueExtractor.int(dictionary, keys: ["Adapter Type", "adapter_type", "adapterType"]),
           adapterType != 1 {
            return false
        }
        if let description = UsbCValueExtractor.string(dictionary, keys: ["Description", "description"])?.lowercased() {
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

    static func parseThunderboltPort(_ dictionary: [String: Any]) -> UsbCThunderboltPortRecord? {
        // Prefer physical socket/receptacle identity over lane-level `Port Number` so dual-link
        // lanes (e.g., IOThunderboltPort@1 and @2 sharing Socket ID "1") collapse to one port.
        let receptacle = UsbCValueExtractor.string(dictionary, keys: [
            "receptacle_id", "receptacleID", "receptacle",
            "Socket ID", "socket_id", "socketID",
            "port_number", "portNumber", "port"
        ])
        let name = UsbCValueExtractor.string(dictionary, keys: ["port_name", "portName", "IORegistryEntryName", "name", "_name"])
        let resolvedReceptacle = receptacle ?? name
        guard let resolvedReceptacle else { return nil }

        let speedValue = UsbCValueExtractor.value(dictionary, keys: ["current_speed_key", "currentSpeedKey", "current_speed", "currentSpeed", "link_speed", "speed"])
        let speedText = speedValue as? String
        let speedMbps = UsbCSpeedParser.parseSpeedMbps(speedText) ?? parseNumericLinkSpeed(speedValue)
        let linkStatus = UsbCValueExtractor.string(dictionary, keys: ["link_status", "linkStatus", "status"])
        let deviceName = UsbCValueExtractor.string(dictionary, keys: ["device_name", "deviceName", "connected_device", "connectedDeviceName"])
        let generation = UsbCValueExtractor.inferThunderboltGeneration(strings: UsbCValueExtractor.recursiveStrings(in: dictionary))
        let dpAltMode = UsbCValueExtractor.bool(dictionary, keys: ["dp_alt_mode_active", "displayport_alt_mode", "dpAltModeActive", "displayport_active"]) ?? false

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
