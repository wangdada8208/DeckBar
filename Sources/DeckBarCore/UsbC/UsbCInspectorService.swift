import Foundation

public protocol UsbCBackend: Sendable {
    /// 生产代码零订阅；仅在显式调用 `observe()` 时才应真正注册硬件通知。默认空流避免冷启动空转。
    var hardwareEvents: AsyncStream<UsbCHardwareEvent> { get }
    func collectSnapshot() async throws -> UsbCInspectionInput
    /// `force == true` (manual refresh / hotplug event) must bypass any
    /// backend-side snapshot cache so the user sees post-change state
    /// immediately; in-flight coalescing may still apply.
    func collectSnapshot(force: Bool) async throws -> UsbCInspectionInput
}

extension UsbCBackend {
    public var hardwareEvents: AsyncStream<UsbCHardwareEvent> {
        AsyncStream { continuation in continuation.finish() }
    }

    public func collectSnapshot(force: Bool) async throws -> UsbCInspectionInput {
        try await collectSnapshot()
    }
}

public enum UsbCInspectionError: Error, Equatable, Sendable, CustomStringConvertible {
    case timedOut

    public var description: String {
        switch self {
        case .timedOut: "USB-C inspection timed out"
        }
    }
}

/// 后端可选地在真正被订阅时才启动热插拔通知；未实现时 observe() 只产出初始快照。
public protocol BackendHotplugObserving: AnyObject, Sendable {
    func startHotplugObserving()
}

public struct UsbCInspectorService: Sendable {
    public static let defaultInspectionTimeout: TimeInterval = 5

    public let backend: any UsbCBackend

    public init(backend: any UsbCBackend) {
        self.backend = backend
    }

    public func inspect(timeout: TimeInterval = defaultInspectionTimeout, force: Bool = false) async throws -> [UsbCPortStatus] {
        let backend = self.backend
        let result: Result<UsbCInspectionInput, any Error> = await raceWithTimeout(
            timeout: timeout,
            operation: {
                do {
                    return .success(try await backend.collectSnapshot(force: force))
                } catch {
                    return .failure(error)
                }
            },
            timeoutValue: {
                .failure(UsbCInspectionError.timedOut)
            }
        )
        let input = try result.get()
        return Self.makePortStatuses(from: input)
    }

    public func observe() -> AsyncThrowingStream<[UsbCPortStatus], Error> {
        // 延迟注册：只有真正订阅 observe() 时才启动后端热插拔监听，冷启动不空转 IOKit 通知。
        (backend as? any BackendHotplugObserving)?.startHotplugObserving()
        let backend = self.backend
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    continuation.yield(try await self.inspect())
                    for await _ in backend.hardwareEvents {
                        try Task.checkCancellation()
                        // Hotplug events are explicit change signals: bypass
                        // any backend snapshot cache for the re-inspection.
                        continuation.yield(try await self.inspect(force: true))
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    public static func makePortStatuses(from input: UsbCInspectionInput) -> [UsbCPortStatus] {
        let thunderboltByPort = mergedThunderboltRecords(input.thunderboltPorts)
        let typeCPhyByPort = mergedTypeCPhyRecords(input.typeCPhys)
        let usbByPort = mergedUSBDeviceRecords(input.usbDevices)
        let sensitiveSpeedByPort = sensitiveDownstreamSpeedsByPort(input.usbDevices)
        let powerResult = mergedPowerAdapters(input.powerAdapters, typeCPhys: Array(typeCPhyByPort.values))
        let powerByPort = powerResult.byPort
        let verifiedChargingPorts = powerResult.verifiedChargingPorts

        var keys = Set(thunderboltByPort.keys)
        keys.formUnion(typeCPhyByPort.keys)
        keys.formUnion(usbByPort.keys)
        keys.formUnion(powerByPort.keys)

        var unassignedUSBDevices: [String: UsbCUSBDeviceRecord] = [:]
        for (index, device) in input.usbDevices.enumerated() where device.physicalPortKey == nil {
            let stableIdentity = (device.locationID ?? device.name).lowercased().map { character in
                character.isLetter || character.isNumber ? character : "-"
            }
            let key = "unassigned-\(index)-\(String(stableIdentity))"
            unassignedUSBDevices[key] = device
            keys.insert(key)
        }

        let sortedKeys = keys.sorted(by: comparePortKeys)
        let activeDPKeys = sortedKeys.filter { key in
            typeCPhyByPort[key]?.dpAltModeActive == true
                || usbByPort[key]?.dpAltModeActive == true
                || thunderboltByPort[key]?.dpAltModeActive == true
        }
        let onlineExternalDisplays = input.displayPorts.filter { $0.isOnline && !$0.isInternal }

        return sortedKeys.map { key in
            let thunderbolt = thunderboltByPort[key]
            let phy = typeCPhyByPort[key]
            let usbDevice = usbByPort[key] ?? unassignedUSBDevices[key]
            let powerAdapter = powerByPort[key]
            let portKind = phy?.portKind ?? (key.hasPrefix("magsafe-") ? .magSafe : .usbC)
            let isChargingVerified = phy?.isChargingVerified == true || verifiedChargingPorts.contains(key)
            let dpAltModeActive = phy?.dpAltModeActive == true
                || usbDevice?.dpAltModeActive == true
                || thunderbolt?.dpAltModeActive == true
            let matchedDisplay = dpAltModeActive ? matchExternalDisplay(
                phy: phy,
                onlineDisplays: onlineExternalDisplays,
                totalActiveDPPorts: activeDPKeys.count
            ) : nil
            let dpDisplayName = dpAltModeActive ? (phy?.dpDisplayName ?? matchedDisplay?.name) : nil
            let dpLinkRateText = dpAltModeActive ? phy?.dpLinkRateText : nil
            let dpLaneCount = dpAltModeActive ? phy?.dpLaneCount : nil
            let dpResolutionText = dpAltModeActive ? matchedDisplay?.resolutionText : nil

            let deviceName: String?
            if let tbName = thunderbolt?.deviceName, !tbName.isEmpty {
                deviceName = tbName
            } else if let dpDisplayName, !dpDisplayName.isEmpty, (usbDevice == nil || usbDevice?.deviceKind == .hub) {
                deviceName = dpDisplayName
            } else {
                deviceName = usbDevice?.name
            }

            let hasDataConnection = usbDevice != nil || thunderbolt?.isConnected == true
            let isConnected: Bool
            if hasDataConnection || dpAltModeActive || isChargingVerified {
                isConnected = true
            } else if thunderbolt != nil {
                // 雷电记录已明确给出状态（未连接）时，孤立电源记录不单独证明本口已连接。
                isConnected = false
            } else {
                isConnected = powerAdapter != nil
            }
            let effectivePowerAdapter = powerAdapter
            let isChargingOnly = isConnected && !hasDataConnection && !dpAltModeActive && (effectivePowerAdapter != nil || isChargingVerified)
            let defaultChargerName = portKind == .magSafe ? "MagSafe 3 电源适配器" : "USB-C 电源适配器"
            let downstreamNames = usbDevice?.childDeviceNames ?? []
            let primaryKind: UsbCDeviceKind
            if isChargingOnly {
                primaryKind = .charger
            } else if dpAltModeActive && (usbDevice == nil || usbDevice?.deviceKind == .hub) {
                primaryKind = .display
            } else {
                primaryKind = usbDevice?.deviceKind ?? UsbCDeviceKind.infer(fromDeviceName: deviceName)
            }
            let capability = inferredPhysicalCapability(thunderbolt: thunderbolt, phy: phy)
            let hasUSB4Evidence = hasExplicitUSB4Evidence(thunderbolt: thunderbolt, phy: phy)
            let usesThunderboltLink = thunderbolt?.isConnected == true && thunderbolt?.deviceName != nil
            let negotiatedSpeed: Int?
            if isChargingOnly {
                negotiatedSpeed = nil
            } else if usesThunderboltLink, let speed = thunderbolt?.currentSpeedMbps {
                negotiatedSpeed = speed
            } else if let sensitiveSpeed = sensitiveSpeedByPort[key] {
                // Hub 本身协商 5Gbps 时，下游 480Mbps 硬盘才是瓶颈证据，不能被 Hub 速率静音。
                negotiatedSpeed = sensitiveSpeed
            } else {
                negotiatedSpeed = usbDevice?.speedMbps ?? thunderbolt?.currentSpeedMbps
            }

            let analysisInput = UsbCAnalysisInput(
                isConnected: isConnected,
                connectedDeviceName: isConnected ? deviceName ?? powerAdapter?.description ?? defaultChargerName : nil,
                deviceKind: primaryKind,
                downstreamDeviceNames: downstreamNames,
                physicalCapabilityMbps: capability,
                negotiatedSpeedMbps: isConnected ? negotiatedSpeed : nil,
                usesThunderboltLink: usesThunderboltLink,
                thunderboltGeneration: thunderbolt?.thunderboltGeneration ?? phy?.thunderboltGeneration,
                hasUSB4Capability: hasUSB4Evidence,
                pdVoltageVolts: isConnected ? effectivePowerAdapter?.voltageVolts : nil,
                pdCurrentAmps: isConnected ? effectivePowerAdapter?.currentAmps : nil,
                pdPowerWatts: isConnected ? effectivePowerAdapter?.watts : nil,
                dpAltModeActive: dpAltModeActive,
                isChargingOnly: isChargingOnly,
                isMagSafe: portKind == .magSafe
            )
            let analysis = UsbCBottleneckAnalyzer.analyze(analysisInput)

            return UsbCPortStatus(
                id: key,
                connectedDeviceName: analysisInput.connectedDeviceName,
                linkProtocol: analysis.linkProtocol,
                negotiatedSpeedMbps: analysisInput.negotiatedSpeedMbps,
                pdVoltageVolts: isConnected ? effectivePowerAdapter?.voltageVolts : nil,
                pdCurrentAmps: isConnected ? effectivePowerAdapter?.currentAmps : nil,
                pdPowerWatts: isConnected ? effectivePowerAdapter?.watts : nil,
                dpAltModeActive: analysisInput.dpAltModeActive,
                bottleneckWarning: analysis.bottleneckWarning,
                bottleneckSeverity: analysis.bottleneckSeverity,
                portKind: portKind,
                isPowerDeliveryActive: isConnected && (effectivePowerAdapter != nil || isChargingVerified),
                realTimePowerWatts: isConnected ? effectivePowerAdapter?.inputWatts : nil,
                dpDisplayName: dpDisplayName,
                dpLinkRateText: dpLinkRateText,
                dpLaneCount: dpLaneCount,
                dpResolutionText: dpResolutionText
            )
        }
    }

    private static func matchExternalDisplay(
        phy: UsbCTypeCPhyRecord?,
        onlineDisplays: [UsbCExternalDisplayRecord],
        totalActiveDPPorts: Int
    ) -> UsbCExternalDisplayRecord? {
        guard !onlineDisplays.isEmpty else { return nil }
        if let productID = phy?.dpDisplayProductID {
            let matches = onlineDisplays.filter { $0.productID == productID }
            if matches.count == 1 { return matches[0] }
        }
        if let name = phy?.dpDisplayName?.lowercased(), !name.isEmpty {
            let matches = onlineDisplays.filter { $0.name.lowercased() == name }
            if matches.count == 1 { return matches[0] }
        }
        if totalActiveDPPorts == 1 && onlineDisplays.count == 1 {
            return onlineDisplays[0]
        }
        return nil
    }

    static func comparePortKeys(_ lhs: String, _ rhs: String) -> Bool {
        let left = UsbCPhysicalPortKey.sortableComponent(lhs)
        let right = UsbCPhysicalPortKey.sortableComponent(rhs)
        if left.0 != right.0 { return left.0 < right.0 }
        return left.1.localizedStandardCompare(right.1) == .orderedAscending
    }

    static func sensitiveDownstreamSpeedsByPort(_ records: [UsbCUSBDeviceRecord]) -> [String: Int] {
        var result: [String: Int] = [:]
        for record in records {
            guard record.depth > 0, let key = record.physicalPortKey, let speed = record.speedMbps else { continue }
            guard UsbCBottleneckAnalyzer.isBandwidthSensitive(record.deviceKind) else { continue }
            if let existing = result[key] {
                result[key] = min(existing, speed)
            } else {
                result[key] = speed
            }
        }
        return result
    }

    static func hasExplicitUSB4Evidence(thunderbolt: UsbCThunderboltPortRecord?, phy: UsbCTypeCPhyRecord?) -> Bool {
        // 只认显式 USB4 证据：PHY 能力/代际或雷电记录本身，不再由设备自身速率反推。
        if phy?.capabilityMbps != nil { return (phy?.capabilityMbps ?? 0) >= 20_000 }
        if let generation = phy?.thunderboltGeneration ?? thunderbolt?.thunderboltGeneration, generation >= 3 { return true }
        return thunderbolt != nil
    }

    static func mergedThunderboltRecords(_ records: [UsbCThunderboltPortRecord]) -> [String: UsbCThunderboltPortRecord] {
        var result: [String: UsbCThunderboltPortRecord] = [:]
        for record in records {
            if let existing = result[record.physicalPortKey] {
                result[record.physicalPortKey] = richerThunderboltRecord(existing, record)
            } else {
                result[record.physicalPortKey] = record
            }
        }
        return result
    }

    static func richerThunderboltRecord(_ lhs: UsbCThunderboltPortRecord, _ rhs: UsbCThunderboltPortRecord) -> UsbCThunderboltPortRecord {
        var merged = lhs
        if merged.deviceName?.isEmpty != false { merged.deviceName = rhs.deviceName }
        if merged.portName?.isEmpty != false { merged.portName = rhs.portName }
        if merged.linkStatus?.isEmpty != false { merged.linkStatus = rhs.linkStatus }
        if !merged.isConnected { merged.isConnected = rhs.isConnected }
        if merged.currentSpeedMbps == nil { merged.currentSpeedMbps = rhs.currentSpeedMbps }
        if merged.currentSpeedText?.isEmpty != false { merged.currentSpeedText = rhs.currentSpeedText }
        if merged.thunderboltGeneration == nil { merged.thunderboltGeneration = rhs.thunderboltGeneration }
        merged.dpAltModeActive = merged.dpAltModeActive || rhs.dpAltModeActive
        return merged
    }

    static func mergedTypeCPhyRecords(_ records: [UsbCTypeCPhyRecord]) -> [String: UsbCTypeCPhyRecord] {
        var result: [String: UsbCTypeCPhyRecord] = [:]
        for record in records {
            if let existing = result[record.physicalPortKey] {
                var merged = existing
                if merged.capabilityMbps == nil { merged.capabilityMbps = record.capabilityMbps }
                if merged.thunderboltGeneration == nil { merged.thunderboltGeneration = record.thunderboltGeneration }
                merged.isChargingPort = merged.isChargingPort || record.isChargingPort
                merged.isChargingVerified = merged.isChargingVerified || record.isChargingVerified
                if record.portKind == .magSafe { merged.portKind = .magSafe }
                if merged.isConnectionActive == nil { merged.isConnectionActive = record.isConnectionActive }
                merged.hasPowerInFeature = merged.hasPowerInFeature || record.hasPowerInFeature
                if merged.pdVendorID == nil { merged.pdVendorID = record.pdVendorID }
                merged.dpAltModeActive = merged.dpAltModeActive || record.dpAltModeActive
                if merged.dpDisplayName?.isEmpty != false { merged.dpDisplayName = record.dpDisplayName }
                if merged.dpDisplayProductID == nil { merged.dpDisplayProductID = record.dpDisplayProductID }
                if merged.dpLinkRateText?.isEmpty != false { merged.dpLinkRateText = record.dpLinkRateText }
                if merged.dpLaneCount == nil { merged.dpLaneCount = record.dpLaneCount }
                result[record.physicalPortKey] = merged
            } else {
                result[record.physicalPortKey] = record
            }
        }
        return result
    }

    static func mergedUSBDeviceRecords(_ records: [UsbCUSBDeviceRecord]) -> [String: UsbCUSBDeviceRecord] {
        let grouped = Dictionary(grouping: records.compactMap { record -> (String, UsbCUSBDeviceRecord)? in
            guard let key = record.physicalPortKey else { return nil }
            return (key, record)
        }) { $0.0 }

        var result: [String: UsbCUSBDeviceRecord] = [:]
        for (key, pairs) in grouped {
            let devices = pairs.map(\.1)
            let best = devices.sorted { lhs, rhs in
                if lhs.depth != rhs.depth { return lhs.depth < rhs.depth }
                if lhs.isHub != rhs.isHub { return lhs.isHub && !rhs.isHub }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }.first
            result[key] = best
        }
        return result
    }

    static func mergedPowerAdapters(_ adapters: [UsbCPowerAdapterInfo], typeCPhys: [UsbCTypeCPhyRecord]) -> (byPort: [String: UsbCPowerAdapterInfo], verifiedChargingPorts: Set<String>) {
        var result: [String: UsbCPowerAdapterInfo] = [:]
        var verifiedChargingPorts: Set<String> = []
        var unkeyed: [UsbCPowerAdapterInfo] = []

        let physByKey = Dictionary(uniqueKeysWithValues: typeCPhys.map { ($0.physicalPortKey, $0) })

        for adapter in adapters {
            if let key = adapter.physicalPortKey {
                // Skip PortControllerInfo fallback when IOPort explicitly reports that port inactive.
                if physByKey[key]?.isConnectionActive == false {
                    continue
                }
                if let existing = result[key] {
                    result[key] = richerPowerAdapter(existing, adapter)
                } else {
                    result[key] = adapter
                }
                if adapter.source == "ioreg-smartbattery" || adapter.source == "ioreg-ioport-pd" {
                    verifiedChargingPorts.insert(key)
                }
            } else {
                unkeyed.append(adapter)
            }
        }

        // 1. Exact hardware match: USB-PD SOP Vendor ID from `FedDetails` ↔ `IOPortTransportStateCC`.
        var remainingUnkeyed: [UsbCPowerAdapterInfo] = []
        for adapter in unkeyed {
            if let vendorID = adapter.matchedVendorID {
                let matchingPhys = typeCPhys.filter { $0.pdVendorID == vendorID && $0.isConnectionActive != false }
                if matchingPhys.count == 1 {
                    let key = matchingPhys[0].physicalPortKey
                    var assigned = adapter
                    assigned.physicalPortKey = key
                    result[key] = result[key].map { richerPowerAdapter($0, assigned) } ?? assigned
                    verifiedChargingPorts.insert(key)
                    continue
                }
            }
            remainingUnkeyed.append(adapter)
        }

        guard !remainingUnkeyed.isEmpty else { return (result, verifiedChargingPorts) }
        let combinedUnkeyed = remainingUnkeyed.reduce(remainingUnkeyed[0]) { richerPowerAdapter($0, $1) }

        // 2. If exactly one evidence-backed charging PHY exists, assign to it.
        let chargingPhys = typeCPhys.filter(\.isChargingPort)
        if chargingPhys.count == 1 {
            let key = chargingPhys[0].physicalPortKey
            var assigned = combinedUnkeyed
            assigned.physicalPortKey = key
            result[key] = result[key].map { richerPowerAdapter($0, assigned) } ?? assigned
            if chargingPhys[0].isChargingVerified {
                verifiedChargingPorts.insert(key)
            }
            return (result, verifiedChargingPorts)
        }

        // 3. Hardware fallback: when `IOPort` reports exactly one active `Power In` port
        // (and no port already received a verified assignment), assign the active adapter to it.
        if result.isEmpty {
            let activeMagSafe = typeCPhys.filter { $0.portKind == .magSafe && $0.isConnectionActive == true }
            if activeMagSafe.count == 1 {
                let key = activeMagSafe[0].physicalPortKey
                var assigned = combinedUnkeyed
                assigned.physicalPortKey = key
                result[key] = assigned
                verifiedChargingPorts.insert(key)
                return (result, verifiedChargingPorts)
            }

            let activePowerInPorts = typeCPhys.filter { $0.isConnectionActive == true && $0.hasPowerInFeature }
            if activePowerInPorts.count == 1 {
                let key = activePowerInPorts[0].physicalPortKey
                var assigned = combinedUnkeyed
                assigned.physicalPortKey = key
                result[key] = assigned
                verifiedChargingPorts.insert(key)
                return (result, verifiedChargingPorts)
            }
        }

        return (result, verifiedChargingPorts)
    }

    static func richerPowerAdapter(_ lhs: UsbCPowerAdapterInfo, _ rhs: UsbCPowerAdapterInfo) -> UsbCPowerAdapterInfo {
        // 禁止跨源拼凑 (V, I, W)：整条记录二选一，避免 100W × 3.25A 这类不自洽三元组。
        func completeness(_ adapter: UsbCPowerAdapterInfo) -> Int {
            (adapter.watts != nil ? 1 : 0) + (adapter.voltageVolts != nil ? 1 : 0) + (adapter.currentAmps != nil ? 1 : 0)
        }
        func sourcePriority(_ adapter: UsbCPowerAdapterInfo) -> Int {
            adapter.source.hasPrefix("ioreg") ? 2 : 1
        }
        let winner: UsbCPowerAdapterInfo
        if completeness(lhs) != completeness(rhs) {
            winner = completeness(rhs) > completeness(lhs) ? rhs : lhs
        } else if sourcePriority(lhs) != sourcePriority(rhs) {
            winner = sourcePriority(rhs) > sourcePriority(lhs) ? rhs : lhs
        } else {
            winner = lhs
        }
        var merged = winner
        if merged.description?.isEmpty != false { merged.description = lhs.description ?? rhs.description }
        if merged.inputWatts == nil { merged.inputWatts = lhs.inputWatts ?? rhs.inputWatts }
        if merged.matchedVendorID == nil { merged.matchedVendorID = lhs.matchedVendorID ?? rhs.matchedVendorID }
        merged.isWireless = lhs.isWireless || rhs.isWireless
        if merged.physicalPortKey == nil { merged.physicalPortKey = lhs.physicalPortKey ?? rhs.physicalPortKey }
        return merged
    }

    static func inferredPhysicalCapability(thunderbolt: UsbCThunderboltPortRecord?, phy: UsbCTypeCPhyRecord?) -> Int? {
        // 只信显式证据：PHY capability 或明确的雷电代际；不再用“存在 TB 记录/设备速率”制造 40G 假能力。
        if let capability = phy?.capabilityMbps { return capability }
        if let generation = thunderbolt?.thunderboltGeneration ?? phy?.thunderboltGeneration {
            switch generation {
            case 5: return 80_000
            case 3, 4: return 40_000
            default: break
            }
        }
        return nil
    }
}
