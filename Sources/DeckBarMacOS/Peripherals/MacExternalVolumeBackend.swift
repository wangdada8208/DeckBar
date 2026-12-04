#if os(macOS)
import AppKit
import CoreFoundation
import Darwin
import DeckBarCore
import Foundation
import IOKit

public final class MacExternalVolumeBackend: ExternalVolumeBackend, @unchecked Sendable {
    public init() {}

    public func listExternalVolumes() async -> [ExternalVolumeInfo] {
        await Task.detached(priority: .utility) {
            Self.scanMountedVolumes()
        }.value
    }

    public func ejectVolume(at mountPath: String, volumeID: String, volumeName: String) async -> VolumeEjectResult {
        await Task.detached(priority: .userInitiated) {
            let url = URL(fileURLWithPath: mountPath)
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: url)
                return VolumeEjectResult(
                    volumeID: volumeID,
                    volumeName: volumeName,
                    succeeded: true,
                    message: "已安全推出「\(volumeName)」"
                )
            } catch let error as NSError {
                let posixCode: Int32?
                if error.domain == NSPOSIXErrorDomain {
                    posixCode = Int32(error.code)
                } else if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError,
                          underlying.domain == NSPOSIXErrorDomain {
                    posixCode = Int32(underlying.code)
                } else {
                    posixCode = Int32(error.code)
                }
                let friendly = ExternalVolumePolicy.friendlyEjectErrorMessage(
                    volumeName: volumeName,
                    errorDescription: error.localizedDescription,
                    posixCode: posixCode
                )
                return VolumeEjectResult(
                    volumeID: volumeID,
                    volumeName: volumeName,
                    succeeded: false,
                    message: friendly
                )
            }
        }.value
    }

    private static func scanMountedVolumes() -> [ExternalVolumeInfo] {
        let keys: [URLResourceKey] = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
            .volumeIsLocalKey,
            .volumeIsInternalKey,
            .volumeIsRemovableKey,
            .volumeIsEjectableKey,
            .volumeUUIDStringKey
        ]

        guard let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) else {
            return []
        }

        let keySet = Set(keys)
        var rawInputs: [ExternalVolumeRawInput] = []

        for url in urls {
            let mountPath = url.path
            guard let values = try? url.resourceValues(forKeys: keySet) else { continue }
            guard ExternalVolumePolicy.shouldIncludeVolume(
                mountPath: mountPath,
                isLocal: values.volumeIsLocal,
                isInternal: values.volumeIsInternal,
                isRemovable: values.volumeIsRemovable,
                isEjectable: values.volumeIsEjectable
            ) else {
                continue
            }

            let totalBytes = UInt64(max(0, values.volumeTotalCapacity ?? 0))
            let availableImportant = values.volumeAvailableCapacityForImportantUsage.map { UInt64(max(0, $0)) }
            let availableStandard = values.volumeAvailableCapacity.map { UInt64(max(0, $0)) }
            let availableBytes = availableImportant ?? availableStandard ?? 0
            let name = values.volumeName ?? url.lastPathComponent
            let volumeID = values.volumeUUIDString ?? mountPath

            let bsdName = bsdName(forMountPath: mountPath)
            let (busKind, speedMbps) = bsdName.map { inspectBusAndSpeed(forBSDName: $0) } ?? (.unknown, nil)

            rawInputs.append(
                ExternalVolumeRawInput(
                    id: volumeID,
                    name: name,
                    mountPath: mountPath,
                    bsdName: bsdName,
                    totalBytes: totalBytes,
                    availableBytes: availableBytes,
                    usbSpeedMbps: speedMbps,
                    busKind: busKind,
                    isLocal: values.volumeIsLocal,
                    isInternal: values.volumeIsInternal,
                    isRemovable: values.volumeIsRemovable,
                    isEjectable: values.volumeIsEjectable
                )
            )
        }

        return ExternalVolumePolicy.normalizeAndSort(rawInputs)
    }

    private static func bsdName(forMountPath path: String) -> String? {
        var stats = statfs()
        guard statfs(path, &stats) == 0 else { return nil }
        let devicePath = withUnsafePointer(to: &stats.f_mntfromname) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { cString in
                String(cString: cString)
            }
        }
        guard devicePath.hasPrefix("/dev/") else { return nil }
        let stripped = String(devicePath.dropFirst(5))
        return stripped.hasPrefix("disk") ? stripped : nil
    }

    private static func inspectBusAndSpeed(forBSDName bsdName: String) -> (ExternalVolumeBusKind, Int?) {
        guard let matching = IOBSDNameMatching(kIOMainPortDefault, 0, bsdName) else {
            return (.unknown, nil)
        }
        let rootService = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard rootService != 0 else {
            return (.unknown, nil)
        }

        var queue: [(entry: io_registry_entry_t, depth: Int)] = [(rootService, 0)]
        var visitedIDs = Set<UInt64>()
        var fallbackBusKind: ExternalVolumeBusKind = .unknown

        while !queue.isEmpty {
            let (current, depth) = queue.removeFirst()
            defer { IOObjectRelease(current) }

            var entryID: UInt64 = 0
            if IORegistryEntryGetRegistryEntryID(current, &entryID) == KERN_SUCCESS {
                if !visitedIDs.insert(entryID).inserted {
                    continue
                }
            }

            if IOObjectConformsTo(current, "IOUSBHostDevice") != 0
                || IOObjectConformsTo(current, "IOUSBDevice") != 0 {
                let speedMbps = readUSBSpeedMbps(from: current)
                for remaining in queue {
                    IOObjectRelease(remaining.entry)
                }
                return (.usb, speedMbps)
            }

            if fallbackBusKind == .unknown, let className = ioClassName(current) {
                if className.contains("Thunderbolt") {
                    fallbackBusKind = .thunderbolt
                } else if className.contains("SDXC") || className.contains("IOSDHost") {
                    fallbackBusKind = .sdCard
                } else if className.contains("IOUSBMassStorage") || className.contains("IOUSB") {
                    fallbackBusKind = .usb
                }
            }

            guard depth < 24, visitedIDs.count < 128 else { continue }

            var parentIterator = io_iterator_t()
            if IORegistryEntryGetParentIterator(current, kIOServicePlane, &parentIterator) == KERN_SUCCESS {
                defer { IOObjectRelease(parentIterator) }
                while true {
                    let parent = IOIteratorNext(parentIterator)
                    if parent == 0 { break }
                    queue.append((parent, depth + 1))
                }
            }
        }

        return (fallbackBusKind, nil)
    }

    private static func readUSBSpeedMbps(from entry: io_registry_entry_t) -> Int? {
        for key in ["Device Speed", "device_speed", "deviceSpeed", "speed"] {
            if let value = IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() {
                if let parsed = UsbCIORegistryParser.parseUSBDeviceSpeed(value) {
                    return parsed
                }
            }
        }
        return nil
    }

    private static func ioClassName(_ entry: io_object_t) -> String? {
        let buffer = UnsafeMutablePointer<CChar>.allocate(capacity: 128)
        defer { buffer.deallocate() }
        guard IOObjectGetClass(entry, buffer) == KERN_SUCCESS else { return nil }
        return String(cString: buffer)
    }
}

@MainActor
final class MacVolumeMountMonitor {
    private let onVolumesChanged: @MainActor () -> Void
    private var observerTokens: [NSObjectProtocol] = []
    private var debounceTask: Task<Void, Never>?

    init(onVolumesChanged: @escaping @MainActor () -> Void) {
        self.onVolumesChanged = onVolumesChanged
    }

    func start() {
        guard observerTokens.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didMountNotification,
            NSWorkspace.didUnmountNotification,
            NSWorkspace.didRenameVolumeNotification
        ]
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.scheduleNotify()
                }
            }
            observerTokens.append(token)
        }
    }

    func stop() {
        debounceTask?.cancel()
        debounceTask = nil
        let center = NSWorkspace.shared.notificationCenter
        for token in observerTokens {
            center.removeObserver(token)
        }
        observerTokens.removeAll()
    }

    private func scheduleNotify() {
        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self else { return }
            self.onVolumesChanged()
        }
    }
}
#endif
