import Foundation

public enum UsbCParserError: Error, Equatable, Sendable {
    case invalidJSON
    case invalidPropertyList
    case unsupportedRootObject
}

public enum UsbCDeviceKind: String, Codable, Equatable, Sendable, CaseIterable {
    case unknown
    case externalStorage
    case display
    case dock
    case networkAdapter
    case hub
    case charger
    case humanInterface
    case audio
    case other

    public static func infer(fromDeviceName name: String?) -> UsbCDeviceKind {
        guard let name else { return .unknown }
        let value = name.lowercased()
        let words = value.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        // Ordered rules: first match wins; substrings match anywhere, words match whole tokens.
        let rules: [(kind: UsbCDeviceKind, substrings: [String], words: [String])] = [
            (.dock, ["dock", "docking", "caldigit", "belkin dock", "owc dock"], ["station"]),
            (.hub, ["usb2.0 hub", "usb3.0 hub", "usb 2.0 hub", "usb 3.0 hub"], ["hub"]),
            (.externalStorage, ["nvme", "ssd", "solid state", "portable disk", "external disk", "hard drive", "hdd", "storage", "flash drive", "sandisk extreme", "samsung t7", "samsung t9", "wd my passport", "disk drive"], ["disk"]),
            (.display, ["display", "monitor", "thunderbolt display", "studio display", "ultrafine", "hdmi", "displayport", "dp alt"], []),
            (.networkAdapter, ["ethernet", "network adapter", "lan adapter", "rj45", "thunderbolt bridge", "10gbe", "2.5gbe"], []),
            (.charger, ["charger", "power adapter", "power supply", "pd adapter"], []),
            (.humanInterface, [], ["mouse", "keyboard", "trackpad", "hid", "receiver"]),
            (.audio, [], ["headphone", "headphones", "headset", "speaker", "microphone", "audio", "dac"]),
        ]
        for rule in rules where rule.substrings.contains(where: value.contains) || rule.words.contains(where: words.contains) {
            return rule.kind
        }
        return .other
    }
}

public struct UsbCUSBDeviceRecord: Equatable, Sendable, Codable {
    public var name: String
    public var deviceKind: UsbCDeviceKind
    public var locationID: String?
    public var physicalPortKey: String? = nil
    public var depth: Int
    public var speedMbps: Int?
    public var speedText: String?
    public var vendorID: String?
    public var productID: String?
    public var childDeviceNames: [String]
    public var isHub: Bool
    public var dpAltModeActive: Bool

    public init(
        name: String,
        deviceKind: UsbCDeviceKind? = nil,
        locationID: String? = nil,
        physicalPortKey: String? = nil,
        depth: Int = 0,
        speedMbps: Int? = nil,
        speedText: String? = nil,
        vendorID: String? = nil,
        productID: String? = nil,
        childDeviceNames: [String] = [],
        isHub: Bool = false,
        dpAltModeActive: Bool = false
    ) {
        self.name = name
        self.deviceKind = deviceKind ?? UsbCDeviceKind.infer(fromDeviceName: name)
        self.locationID = locationID
        self.physicalPortKey = physicalPortKey
        self.depth = depth
        self.speedMbps = speedMbps
        self.speedText = speedText
        self.vendorID = vendorID
        self.productID = productID
        self.childDeviceNames = childDeviceNames
        self.isHub = isHub
        self.dpAltModeActive = dpAltModeActive
    }
}

public struct UsbCThunderboltPortRecord: Equatable, Sendable, Codable {
    public var receptacleID: String
    public var physicalPortKey: String
    public var portName: String?
    public var deviceName: String?
    public var linkStatus: String?
    public var isConnected: Bool
    public var currentSpeedMbps: Int?
    public var currentSpeedText: String?
    public var thunderboltGeneration: Int? = nil
    public var dpAltModeActive: Bool

    public init(
        receptacleID: String,
        physicalPortKey: String? = nil,
        portName: String? = nil,
        deviceName: String? = nil,
        linkStatus: String? = nil,
        isConnected: Bool? = nil,
        currentSpeedMbps: Int? = nil,
        currentSpeedText: String? = nil,
        thunderboltGeneration: Int? = nil,
        dpAltModeActive: Bool = false
    ) {
        self.receptacleID = receptacleID
        self.physicalPortKey = physicalPortKey ?? UsbCPhysicalPortKey.make(fromReceptacleID: receptacleID)
        self.portName = portName
        self.deviceName = deviceName
        self.linkStatus = linkStatus
        self.isConnected = isConnected ?? UsbCThunderboltPortRecord.inferConnected(linkStatus: linkStatus, deviceName: deviceName)
        self.currentSpeedMbps = currentSpeedMbps
        self.currentSpeedText = currentSpeedText
        self.thunderboltGeneration = thunderboltGeneration
        self.dpAltModeActive = dpAltModeActive
    }

    public static func inferConnected(linkStatus: String?, deviceName: String?) -> Bool {
        if let linkStatus {
            let normalized = linkStatus.lowercased()
                .replacingOccurrences(of: "_", with: " ")
                .replacingOccurrences(of: "-", with: " ")
                .split(whereSeparator: \.isWhitespace)
                .map(String.init)
                .joined(separator: " ")
            let compact = normalized.replacingOccurrences(of: " ", with: "")
            if ["disconnected", "not connected", "inactive", "disabled", "off", "down", "link down", "0", "false", "no"].contains(normalized)
                || ["disconnected", "linkdown"].contains(compact)
                || normalized.contains("not connected")
                || normalized.contains("no devices connected")
                || normalized.hasPrefix("disconnected") {
                return false
            }
            if ["connected", "active", "enabled", "up", "link up", "1", "true", "yes", "on"].contains(normalized)
                || ["connected", "linkup", "receptacleconnected"].contains(compact) {
                return true
            }
            if compact == "0x1" || compact == "0x2" { return true }
            if compact == "0x0" || compact == "0x7" { return false }
            if normalized.hasPrefix("0x"), let value = Int(normalized.dropFirst(2), radix: 16) {
                // 已知 Thunderbolt link_status 语义中 0x2 表示已连接；其余值不猜测。
                return value == 2
            }
        }
        return deviceName?.isEmpty == false
    }
}

public enum UsbCPortKind: String, Codable, Equatable, Sendable {
    case usbC
    case magSafe
}

public struct UsbCExternalDisplayRecord: Equatable, Sendable, Codable {
    public var name: String
    public var productID: Int?
    public var resolutionText: String?
    public var pixelsText: String?
    public var isOnline: Bool
    public var isInternal: Bool

    public init(
        name: String,
        productID: Int? = nil,
        resolutionText: String? = nil,
        pixelsText: String? = nil,
        isOnline: Bool = true,
        isInternal: Bool = false
    ) {
        self.name = name
        self.productID = productID
        self.resolutionText = resolutionText
        self.pixelsText = pixelsText
        self.isOnline = isOnline
        self.isInternal = isInternal
    }
}

public struct UsbCTypeCPhyRecord: Equatable, Sendable, Codable {
    public var name: String
    public var physicalPortKey: String
    public var capabilityMbps: Int? = nil
    public var thunderboltGeneration: Int? = nil
    public var isChargingPort: Bool = false
    /// True when port-level hardware evidence (IOPort / PortControllerInfo / FedDetails)
    /// confirms active power delivery on this exact physical port.
    public var isChargingVerified: Bool = false
    public var portKind: UsbCPortKind = .usbC
    public var isConnectionActive: Bool? = nil
    public var hasPowerInFeature: Bool = false
    public var pdVendorID: Int? = nil
    public var dpAltModeActive: Bool = false
    public var dpDisplayName: String? = nil
    public var dpDisplayProductID: Int? = nil
    public var dpLinkRateText: String? = nil
    public var dpLaneCount: Int? = nil

    public init(
        name: String,
        physicalPortKey: String,
        capabilityMbps: Int? = nil,
        thunderboltGeneration: Int? = nil,
        isChargingPort: Bool = false,
        isChargingVerified: Bool = false,
        portKind: UsbCPortKind = .usbC,
        isConnectionActive: Bool? = nil,
        hasPowerInFeature: Bool = false,
        pdVendorID: Int? = nil,
        dpAltModeActive: Bool = false,
        dpDisplayName: String? = nil,
        dpDisplayProductID: Int? = nil,
        dpLinkRateText: String? = nil,
        dpLaneCount: Int? = nil
    ) {
        self.name = name
        self.physicalPortKey = physicalPortKey
        self.capabilityMbps = capabilityMbps
        self.thunderboltGeneration = thunderboltGeneration
        self.isChargingPort = isChargingPort
        self.isChargingVerified = isChargingVerified
        self.portKind = portKind
        self.isConnectionActive = isConnectionActive
        self.hasPowerInFeature = hasPowerInFeature
        self.pdVendorID = pdVendorID
        self.dpAltModeActive = dpAltModeActive
        self.dpDisplayName = dpDisplayName
        self.dpDisplayProductID = dpDisplayProductID
        self.dpLinkRateText = dpLinkRateText
        self.dpLaneCount = dpLaneCount
    }
}

public struct UsbCPowerAdapterInfo: Equatable, Sendable, Codable {
    public var watts: Double? = nil
    public var voltageVolts: Double? = nil
    public var currentAmps: Double? = nil
    public var inputWatts: Double? = nil
    public var description: String? = nil
    public var isWireless: Bool = false
    public var physicalPortKey: String?
    public var source: String
    /// When matched by USB-PD SOP Vendor ID from `FedDetails` / `IOPortTransportStateCC`.
    public var matchedVendorID: Int? = nil

    public init(
        watts: Double? = nil,
        voltageVolts: Double? = nil,
        currentAmps: Double? = nil,
        inputWatts: Double? = nil,
        description: String? = nil,
        isWireless: Bool = false,
        physicalPortKey: String? = nil,
        source: String,
        matchedVendorID: Int? = nil
    ) {
        self.watts = watts
        self.voltageVolts = voltageVolts
        self.currentAmps = currentAmps
        self.inputWatts = inputWatts
        self.description = description
        self.isWireless = isWireless
        self.physicalPortKey = physicalPortKey
        self.source = source
        self.matchedVendorID = matchedVendorID
    }
}

public struct UsbCInspectionInput: Equatable, Sendable, Codable {
    public var usbDevices: [UsbCUSBDeviceRecord]
    public var thunderboltPorts: [UsbCThunderboltPortRecord]
    public var typeCPhys: [UsbCTypeCPhyRecord]
    public var powerAdapters: [UsbCPowerAdapterInfo]
    public var displayPorts: [UsbCExternalDisplayRecord]

    public init(
        usbDevices: [UsbCUSBDeviceRecord] = [],
        thunderboltPorts: [UsbCThunderboltPortRecord] = [],
        typeCPhys: [UsbCTypeCPhyRecord] = [],
        powerAdapters: [UsbCPowerAdapterInfo] = [],
        displayPorts: [UsbCExternalDisplayRecord] = []
    ) {
        self.usbDevices = usbDevices
        self.thunderboltPorts = thunderboltPorts
        self.typeCPhys = typeCPhys
        self.powerAdapters = powerAdapters
        self.displayPorts = displayPorts
    }

    public static func + (lhs: UsbCInspectionInput, rhs: UsbCInspectionInput) -> UsbCInspectionInput {
        UsbCInspectionInput(
            usbDevices: lhs.usbDevices + rhs.usbDevices,
            thunderboltPorts: lhs.thunderboltPorts + rhs.thunderboltPorts,
            typeCPhys: lhs.typeCPhys + rhs.typeCPhys,
            powerAdapters: lhs.powerAdapters + rhs.powerAdapters,
            displayPorts: lhs.displayPorts + rhs.displayPorts
        )
    }
}

public enum UsbCHardwareEvent: Equatable, Sendable, Codable {
    case usbDeviceArrived
    case usbDeviceRemoved
    case thunderboltPortChanged
    case powerSourceChanged
}
