import Foundation

public enum ExternalVolumeBusKind: String, Equatable, Sendable, Codable {
    case usb
    case thunderbolt
    case sdCard
    case unknown
}

public enum ExternalVolumeKind: String, Equatable, Sendable, Codable {
    case externalDrive
    case diskImage
}

public struct ExternalVolumeInfo: Identifiable, Equatable, Sendable, Codable {
    public let id: String
    public let name: String
    public let mountPath: String
    public let bsdName: String?
    public let totalBytes: UInt64
    public let availableBytes: UInt64
    public let usbSpeedMbps: Int?
    public let linkProtocol: String?
    public let busKind: ExternalVolumeBusKind
    public let kind: ExternalVolumeKind
    public let isReadOnly: Bool
    public let isSlowUSB2: Bool
    public var isEjecting: Bool

    public init(
        id: String,
        name: String,
        mountPath: String,
        bsdName: String? = nil,
        totalBytes: UInt64,
        availableBytes: UInt64,
        usbSpeedMbps: Int? = nil,
        linkProtocol: String? = nil,
        busKind: ExternalVolumeBusKind = .unknown,
        isSlowUSB2: Bool = false,
        isEjecting: Bool = false,
        kind: ExternalVolumeKind = .externalDrive,
        isReadOnly: Bool = false
    ) {
        self.id = id
        self.name = name
        self.mountPath = mountPath
        self.bsdName = bsdName
        self.totalBytes = totalBytes
        self.availableBytes = min(availableBytes, totalBytes)
        self.usbSpeedMbps = usbSpeedMbps
        self.linkProtocol = linkProtocol
        self.busKind = busKind
        self.kind = kind
        self.isReadOnly = isReadOnly
        self.isSlowUSB2 = kind == .externalDrive && isSlowUSB2
        self.isEjecting = isEjecting
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try values.decode(String.self, forKey: .id),
            name: try values.decode(String.self, forKey: .name),
            mountPath: try values.decode(String.self, forKey: .mountPath),
            bsdName: try values.decodeIfPresent(String.self, forKey: .bsdName),
            totalBytes: try values.decode(UInt64.self, forKey: .totalBytes),
            availableBytes: try values.decode(UInt64.self, forKey: .availableBytes),
            usbSpeedMbps: try values.decodeIfPresent(Int.self, forKey: .usbSpeedMbps),
            linkProtocol: try values.decodeIfPresent(String.self, forKey: .linkProtocol),
            busKind: try values.decode(ExternalVolumeBusKind.self, forKey: .busKind),
            isSlowUSB2: try values.decode(Bool.self, forKey: .isSlowUSB2),
            isEjecting: try values.decode(Bool.self, forKey: .isEjecting),
            kind: try values.decodeIfPresent(ExternalVolumeKind.self, forKey: .kind) ?? .externalDrive,
            isReadOnly: try values.decodeIfPresent(Bool.self, forKey: .isReadOnly) ?? false
        )
    }

    public var subtitle: String {
        if kind == .diskImage {
            return isReadOnly ? CoreL10n.volumeDiskImageReadOnly : CoreL10n.volumeDiskImage
        }
        guard let linkProtocol else { return CoreL10n.volumeExternalUnknownSpeed }
        guard let speed = UsbCSpeedParser.displaySpeed(usbSpeedMbps) else { return linkProtocol }
        return "\(linkProtocol) · \(speed)"
    }

    public var readOnlyImageCapacity: String? {
        guard kind == .diskImage, isReadOnly else { return nil }
        return CoreL10n.volumeReadOnlyImageCapacity(ExternalVolumePolicy.formatCapacity(totalBytes))
    }

    public var usedBytes: UInt64 {
        totalBytes >= availableBytes ? totalBytes - availableBytes : 0
    }

    public var availableFraction: Double {
        ExternalVolumePolicy.availableRatio(availableBytes: availableBytes, totalBytes: totalBytes)
    }

    public var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(usedBytes) / Double(totalBytes)))
    }
}

public struct ExternalVolumeSummary: Sendable {
    public let diskImageCount: Int
    public let externalDriveCount: Int

    public init(volumes: [ExternalVolumeInfo]) {
        diskImageCount = volumes.count { $0.kind == .diskImage }
        externalDriveCount = volumes.count - diskImageCount
    }

    public var subtitle: String {
        let drives = CoreL10n.volumeCountDrives(externalDriveCount)
        guard diskImageCount > 0 else { return drives }
        let images = CoreL10n.volumeCountImages(diskImageCount)
        return externalDriveCount == 0 ? images : "\(drives) · \(images)"
    }

    public var sectionTitle: String {
        guard diskImageCount > 0 else { return CoreL10n.volumeSectionExternalDrives }
        return externalDriveCount == 0 ? CoreL10n.volumeSectionDiskImages : CoreL10n.volumeSectionDrivesAndImages
    }
}

public struct VolumeEjectResult: Equatable, Sendable {
    public let volumeID: String
    public let volumeName: String
    public let succeeded: Bool
    public let message: String

    public init(volumeID: String, volumeName: String, succeeded: Bool, message: String) {
        self.volumeID = volumeID
        self.volumeName = volumeName
        self.succeeded = succeeded
        self.message = message
    }
}

public struct ExternalVolumeRawInput: Equatable, Sendable {
    public let id: String
    public let name: String
    public let mountPath: String
    public let bsdName: String?
    public let totalBytes: UInt64
    public let availableBytes: UInt64
    public let usbSpeedMbps: Int?
    public let busKind: ExternalVolumeBusKind
    public let isLocal: Bool?
    public let isInternal: Bool?
    public let isRemovable: Bool?
    public let isEjectable: Bool?
    public let kind: ExternalVolumeKind
    public let isReadOnly: Bool

    public init(
        id: String,
        name: String,
        mountPath: String,
        bsdName: String? = nil,
        totalBytes: UInt64,
        availableBytes: UInt64,
        usbSpeedMbps: Int? = nil,
        busKind: ExternalVolumeBusKind = .unknown,
        isLocal: Bool?,
        isInternal: Bool?,
        isRemovable: Bool?,
        isEjectable: Bool?,
        kind: ExternalVolumeKind = .externalDrive,
        isReadOnly: Bool = false
    ) {
        self.id = id
        self.name = name
        self.mountPath = mountPath
        self.bsdName = bsdName
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
        self.usbSpeedMbps = usbSpeedMbps
        self.busKind = busKind
        self.isLocal = isLocal
        self.isInternal = isInternal
        self.isRemovable = isRemovable
        self.isEjectable = isEjectable
        self.kind = kind
        self.isReadOnly = isReadOnly
    }
}

public enum ExternalVolumePolicy {
    public static let slowUSB2ThresholdMbps = 480

    private static let excludedSystemVolumePrefixes = [
        "/Volumes/Recovery",
        "/Volumes/Preboot",
        "/Volumes/VM",
        "/Volumes/Update"
    ]

    // E-02 (TOCTOU guard): the volume currently mounted at a path must be
    // the same physical volume the user picked from the list. Comparing
    // BSD names (preferred) or volume UUIDs catches the case where the
    // original device was unplugged and a same-named replacement mounted
    // at the identical path in between. When the listed side has neither
    // identifier there is nothing to compare against, so ejection falls
    // back to the mount path alone (legacy rows).
    public static func ejectIdentityMatches(
        listedBSDName: String?,
        listedVolumeUUID: String?,
        currentBSDName: String?,
        currentVolumeUUID: String?
    ) -> Bool {
        if let listedBSDName, let currentBSDName {
            return listedBSDName == currentBSDName
        }
        if let listedVolumeUUID, let currentVolumeUUID {
            return listedVolumeUUID.caseInsensitiveCompare(currentVolumeUUID) == .orderedSame
        }
        return listedBSDName == nil && listedVolumeUUID == nil
    }

    public static var ejectIdentityChangedMessage: String { CoreL10n.volumeEjectIdentityChanged }

    public static func isDiskImage(deviceProtocol: String?, deviceModel: String?, mediaName: String?) -> Bool {
        if deviceProtocol?.caseInsensitiveCompare("Disk Image") == .orderedSame { return true }
        func namesDiskImage(_ name: String?) -> Bool {
            guard let name else { return false }
            return name.range(of: "Disk Image", options: .caseInsensitive) != nil
                || name.range(of: "UDIF", options: .caseInsensitive) != nil
        }
        return namesDiskImage(deviceModel) || namesDiskImage(mediaName)
    }

    public static func isDiskImageDeviceClass(_ className: String) -> Bool {
        className.contains("IOHDIXHDDrive")
            || className.contains("AppleDiskImageDevice")
            || className.contains("IOHDIXController")
    }

    public static func isSlowUSB2(busKind: ExternalVolumeBusKind, speedMbps: Int?) -> Bool {
        guard busKind == .usb, let speedMbps, speedMbps > 0 else { return false }
        return speedMbps <= slowUSB2ThresholdMbps
    }

    public static func protocolDisplayName(busKind: ExternalVolumeBusKind, speedMbps: Int?) -> String? {
        switch busKind {
        case .usb:
            guard let speedMbps, speedMbps > 0 else { return nil }
            if speedMbps <= 12 { return "USB 1.x" }
            if speedMbps <= 480 { return "USB 2.0" }
            if speedMbps < 10_000 { return "USB 3.0" }
            if speedMbps < 20_000 { return "USB 3.1" }
            if speedMbps < 40_000 { return "USB 3.2" }
            return "USB4"
        case .thunderbolt:
            if let speedMbps, speedMbps >= 80_000 { return CoreL10n.volumeProtocolThunderbolt5 }
            if let speedMbps, speedMbps >= 40_000 { return CoreL10n.volumeProtocolThunderboltUSB4 }
            return CoreL10n.volumeProtocolThunderbolt
        case .sdCard:
            return CoreL10n.volumeProtocolSDCard
        case .unknown:
            return nil
        }
    }

    public static func shouldIncludeVolume(
        mountPath: String,
        isLocal: Bool?,
        isInternal: Bool?,
        isRemovable: Bool?,
        isEjectable: Bool?
    ) -> Bool {
        let trimmed = mountPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard isLocal == true else { return false }
        guard isInternal != true else { return false }

        if trimmed == "/"
            || trimmed == "/System" || trimmed.hasPrefix("/System/")
            || trimmed == "/private" || trimmed.hasPrefix("/private/")
            || trimmed == "/dev" || trimmed.hasPrefix("/dev/") {
            return false
        }

        let lowercased = trimmed.lowercased()
        if lowercased.contains(".timemachine") || lowercased.contains("com.apple.timemachine") {
            return false
        }

        // E-04: the internal system volumes under /Volumes (Recovery,
        // Preboot, VM, Update) are already excluded by `isInternal` above.
        // Applying the name prefixes unconditionally also hid a genuinely
        // external drive the user happened to name "/Volumes/Update", so
        // the prefix check now only excludes non-removable, non-ejectable
        // volumes. A removable/ejectable device is never hidden by name.
        let isRemovableOrEjectable = isRemovable == true || isEjectable == true
        if !isRemovableOrEjectable {
            for prefix in excludedSystemVolumePrefixes {
                if trimmed == prefix || trimmed.hasPrefix(prefix + "/") {
                    return false
                }
            }
        }

        return isRemovable == true || isEjectable == true || trimmed.hasPrefix("/Volumes/")
    }

    public static func formatCapacity(_ bytes: UInt64) -> String {
        if bytes == 0 {
            return "0 MB"
        }
        if bytes < 1_000_000 {
            return "< 1 MB"
        }
        if bytes < 1_000_000_000 {
            let mb = Int((Double(bytes) / 1_000_000).rounded())
            return "\(mb) MB"
        }
        if bytes < 1_000_000_000_000 {
            let tenths = Int(((Double(bytes) / 1_000_000_000) * 10).rounded())
            let whole = tenths / 10
            let decimal = tenths % 10
            return decimal == 0 ? "\(whole) GB" : "\(whole).\(decimal) GB"
        }
        let hundredths = Int(((Double(bytes) / 1_000_000_000_000) * 100).rounded())
        let whole = hundredths / 100
        let remainder = hundredths % 100
        if remainder == 0 {
            return "\(whole) TB"
        }
        if remainder % 10 == 0 {
            return "\(whole).\(remainder / 10) TB"
        }
        let padded = remainder < 10 ? "0\(remainder)" : "\(remainder)"
        return "\(whole).\(padded) TB"
    }

    public static func availableRatio(availableBytes: UInt64, totalBytes: UInt64) -> Double {
        guard totalBytes > 0 else { return 0 }
        let ratio = Double(availableBytes) / Double(totalBytes)
        guard ratio.isFinite else { return 0 }
        return min(1, max(0, ratio))
    }

    public static func normalizeAndSort(
        _ rawInputs: [ExternalVolumeRawInput],
        ejectingIDs: Set<String> = []
    ) -> [ExternalVolumeInfo] {
        var seenIDs = Set<String>()
        var volumes: [ExternalVolumeInfo] = []

        for raw in rawInputs {
            guard shouldIncludeVolume(
                mountPath: raw.mountPath,
                isLocal: raw.isLocal,
                isInternal: raw.isInternal,
                isRemovable: raw.isRemovable,
                isEjectable: raw.isEjectable
            ) else {
                continue
            }
            guard seenIDs.insert(raw.id).inserted else { continue }

            let slowUSB2 = isSlowUSB2(busKind: raw.busKind, speedMbps: raw.usbSpeedMbps)
            let linkProtocol = protocolDisplayName(busKind: raw.busKind, speedMbps: raw.usbSpeedMbps)
            volumes.append(
                ExternalVolumeInfo(
                    id: raw.id,
                    name: raw.name.isEmpty ? (raw.mountPath as NSString).lastPathComponent : raw.name,
                    mountPath: raw.mountPath,
                    bsdName: raw.bsdName,
                    totalBytes: raw.totalBytes,
                    availableBytes: raw.availableBytes,
                    usbSpeedMbps: raw.usbSpeedMbps,
                    linkProtocol: linkProtocol,
                    busKind: raw.busKind,
                    isSlowUSB2: slowUSB2,
                    isEjecting: ejectingIDs.contains(raw.id),
                    kind: raw.kind,
                    isReadOnly: raw.isReadOnly
                )
            )
        }

        return volumes.sorted { lhs, rhs in
            if lhs.isSlowUSB2 != rhs.isSlowUSB2 {
                return lhs.isSlowUSB2 && !rhs.isSlowUSB2
            }
            let nameOrder = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            if lhs.mountPath != rhs.mountPath {
                return lhs.mountPath < rhs.mountPath
            }
            return lhs.id < rhs.id
        }
    }

    public static func friendlyEjectErrorMessage(
        volumeName: String,
        errorDescription: String?,
        posixCode: Int32? = nil
    ) -> String {
        let lowered = (errorDescription ?? "").lowercased()
        if posixCode == 16 || posixCode == -47
            || lowered.contains("busy")
            || lowered.contains("in use")
            || lowered.contains("resource busy")
            || lowered.contains("occupied")
            || lowered.contains("占用") {
            return CoreL10n.volumeEjectBusy(volumeName)
        }
        if posixCode == 1 || posixCode == 13
            || lowered.contains("permission")
            || lowered.contains("not permitted")
            || lowered.contains("unauthorized")
            || lowered.contains("权限") {
            return CoreL10n.volumeEjectPermission(volumeName)
        }
        if let detail = errorDescription?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty {
            return CoreL10n.volumeEjectDetail(volumeName, detail)
        }
        return CoreL10n.volumeEjectGeneric(volumeName)
    }
}

public protocol ExternalVolumeBackend: Sendable {
    func listExternalVolumes() async -> [ExternalVolumeInfo]
    // E-02 (TOCTOU guard): the volume behind `mountPath` may differ from
    // the row the user picked (unplug + same-named replacement mounting
    // at the identical path). Implementations should remember the BSD
    // name captured at listing time and re-verify it against the device
    // currently mounted at `mountPath` before ejecting; on mismatch,
    // refuse with `ExternalVolumePolicy.ejectIdentityChangedMessage`
    // instead of ejecting the wrong volume. The signature stays
    // path-based so existing callers (Coordinator) need no changes.
    func ejectVolume(at mountPath: String, volumeID: String, volumeName: String) async -> VolumeEjectResult
}
