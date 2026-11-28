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

        if containsAny(value, ["nvme", "ssd", "solid state", "portable disk", "external disk", "hard drive", "hdd", "storage", "flash drive", "sandisk extreme", "samsung t7", "samsung t9", "wd my passport", "disk drive"]) {
            return .externalStorage
        }
        if containsAny(value, ["display", "monitor", "thunderbolt display", "studio display", "ultrafine", "hdmi", "displayport", "dp alt"]) {
            return .display
        }
        if containsAny(value, ["dock", "docking", "expansion dock", "thunderbolt dock", "station", "caldigit", "anker 777", "belkin dock", "owc dock"]) {
            return .dock
        }
        if containsAny(value, ["ethernet", "network adapter", "lan adapter", "rj45", "thunderbolt bridge", "10gbe", "2.5gbe"]) {
            return .networkAdapter
        }
        if containsAny(value, ["charger", "power adapter", "power supply", "pd adapter"]) {
            return .charger
        }
        if containsAny(value, ["mouse", "keyboard", "trackpad", "hid", "receiver"]) {
            return .humanInterface
        }
        if containsAny(value, ["headphone", "headset", "speaker", "microphone", "audio", "dac"]) {
            return .audio
        }
        if containsAny(value, ["hub", "usb2.0 hub", "usb3.0 hub", "usb 2.0 hub", "usb 3.0 hub"]) {
            return .hub
        }
        return .other
    }

    private static func containsAny(_ value: String, _ needles: [String]) -> Bool {
        needles.contains { value.contains($0) }
    }
}

public struct UsbCUSBDeviceRecord: Equatable, Sendable, Codable {
    public var name: String
    public var deviceKind: UsbCDeviceKind
    public var locationID: String?
    public var physicalPortKey: String?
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
    public var thunderboltGeneration: Int?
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
            let normalized = linkStatus.lowercased().replacingOccurrences(of: "_", with: " ")
            if normalized.contains("disconnect") || normalized.contains("not connected") || normalized == "off" || normalized == "0" {
                return false
            }
            if normalized.contains("connect") || normalized.contains("active") || normalized.contains("up") || normalized == "1" {
                return true
            }
            if normalized.hasPrefix("0x"), let value = Int(normalized.dropFirst(2), radix: 16) {
                return value == 1 || value == 2
            }
        }
        return deviceName?.isEmpty == false
    }
}

public struct UsbCTypeCPhyRecord: Equatable, Sendable, Codable {
    public var name: String
    public var physicalPortKey: String
    public var capabilityMbps: Int?
    public var thunderboltGeneration: Int?
    public var isChargingPort: Bool

    public init(
        name: String,
        physicalPortKey: String,
        capabilityMbps: Int? = nil,
        thunderboltGeneration: Int? = nil,
        isChargingPort: Bool = false
    ) {
        self.name = name
        self.physicalPortKey = physicalPortKey
        self.capabilityMbps = capabilityMbps
        self.thunderboltGeneration = thunderboltGeneration
        self.isChargingPort = isChargingPort
    }
}

public struct UsbCPowerAdapterInfo: Equatable, Sendable, Codable {
    public var watts: Double?
    public var voltageVolts: Double?
    public var currentAmps: Double?
    public var description: String?
    public var isWireless: Bool
    public var physicalPortKey: String?
    public var source: String

    public init(
        watts: Double? = nil,
        voltageVolts: Double? = nil,
        currentAmps: Double? = nil,
        description: String? = nil,
        isWireless: Bool = false,
        physicalPortKey: String? = nil,
        source: String
    ) {
        self.watts = watts
        self.voltageVolts = voltageVolts
        self.currentAmps = currentAmps
        self.description = description
        self.isWireless = isWireless
        self.physicalPortKey = physicalPortKey
        self.source = source
    }
}

public struct UsbCInspectionInput: Equatable, Sendable, Codable {
    public var usbDevices: [UsbCUSBDeviceRecord]
    public var thunderboltPorts: [UsbCThunderboltPortRecord]
    public var typeCPhys: [UsbCTypeCPhyRecord]
    public var powerAdapters: [UsbCPowerAdapterInfo]

    public init(
        usbDevices: [UsbCUSBDeviceRecord] = [],
        thunderboltPorts: [UsbCThunderboltPortRecord] = [],
        typeCPhys: [UsbCTypeCPhyRecord] = [],
        powerAdapters: [UsbCPowerAdapterInfo] = []
    ) {
        self.usbDevices = usbDevices
        self.thunderboltPorts = thunderboltPorts
        self.typeCPhys = typeCPhys
        self.powerAdapters = powerAdapters
    }

    public static func + (lhs: UsbCInspectionInput, rhs: UsbCInspectionInput) -> UsbCInspectionInput {
        UsbCInspectionInput(
            usbDevices: lhs.usbDevices + rhs.usbDevices,
            thunderboltPorts: lhs.thunderboltPorts + rhs.thunderboltPorts,
            typeCPhys: lhs.typeCPhys + rhs.typeCPhys,
            powerAdapters: lhs.powerAdapters + rhs.powerAdapters
        )
    }
}

public enum UsbCHardwareEvent: Equatable, Sendable, Codable {
    case usbDeviceArrived
    case usbDeviceRemoved
    case thunderboltPortChanged
    case powerSourceChanged
}
