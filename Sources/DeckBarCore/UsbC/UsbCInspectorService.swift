import Foundation

public protocol UsbCBackend: Sendable {
    var hardwareEvents: AsyncStream<UsbCHardwareEvent> { get }
    func collectSnapshot() async throws -> UsbCInspectionInput
}

public enum UsbCInspectionError: Error, Equatable, Sendable, CustomStringConvertible {
    case timedOut

    public var description: String {
        switch self {
        case .timedOut: "USB-C inspection timed out"
        }
    }
}

public struct UsbCInspectorService: Sendable {
    public static let defaultInspectionTimeout: TimeInterval = 5

    public let backend: any UsbCBackend

    public init(backend: any UsbCBackend) {
        self.backend = backend
    }

    public func inspect(timeout: TimeInterval = defaultInspectionTimeout) async throws -> [UsbCPortStatus] {
        let backend = self.backend
        let result: Result<UsbCInspectionInput, any Error> = await raceWithTimeout(
            timeout: timeout,
            operation: {
                do {
                    return .success(try await backend.collectSnapshot())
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
        let backend = self.backend
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    continuation.yield(try await self.inspect())
                    for await _ in backend.hardwareEvents {
                        try Task.checkCancellation()
                        continuation.yield(try await self.inspect())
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
        let powerByPort = mergedPowerAdapters(input.powerAdapters, typeCPhys: input.typeCPhys)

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

        return keys.sorted(by: comparePortKeys).map { key in
            let thunderbolt = thunderboltByPort[key]
            let phy = typeCPhyByPort[key]
            let usbDevice = usbByPort[key] ?? unassignedUSBDevices[key]
            let powerAdapter = powerByPort[key]

            let deviceName = thunderbolt?.deviceName?.isEmpty == false ? thunderbolt?.deviceName : usbDevice?.name
            let isConnected = usbDevice != nil || thunderbolt?.isConnected == true || powerAdapter != nil
            let effectivePowerAdapter = powerAdapter
            let downstreamNames = usbDevice?.childDeviceNames ?? []
            let primaryKind = usbDevice?.deviceKind ?? UsbCDeviceKind.infer(fromDeviceName: deviceName)
            let capability = inferredPhysicalCapability(thunderbolt: thunderbolt, phy: phy, usbDevice: usbDevice)
            let usesThunderboltLink = thunderbolt?.isConnected == true && thunderbolt?.deviceName != nil
            let negotiatedSpeed: Int?
            if usesThunderboltLink, let speed = thunderbolt?.currentSpeedMbps {
                negotiatedSpeed = speed
            } else {
                negotiatedSpeed = usbDevice?.speedMbps ?? thunderbolt?.currentSpeedMbps
            }

            let analysisInput = UsbCAnalysisInput(
                isConnected: isConnected,
                connectedDeviceName: isConnected ? deviceName ?? powerAdapter?.description ?? "USB-C 电源适配器" : nil,
                deviceKind: primaryKind,
                downstreamDeviceNames: downstreamNames,
                physicalCapabilityMbps: capability,
                negotiatedSpeedMbps: isConnected ? negotiatedSpeed : nil,
                usesThunderboltLink: usesThunderboltLink,
                thunderboltGeneration: thunderbolt?.thunderboltGeneration ?? phy?.thunderboltGeneration,
                hasUSB4Capability: (capability ?? 0) >= 20_000,
                pdVoltageVolts: effectivePowerAdapter?.voltageVolts,
                pdCurrentAmps: effectivePowerAdapter?.currentAmps,
                pdPowerWatts: effectivePowerAdapter?.watts,
                dpAltModeActive: usbDevice?.dpAltModeActive == true || thunderbolt?.dpAltModeActive == true
            )
            let analysis = UsbCBottleneckAnalyzer.analyze(analysisInput)

            return UsbCPortStatus(
                id: key,
                connectedDeviceName: analysisInput.connectedDeviceName,
                linkProtocol: analysis.linkProtocol,
                negotiatedSpeedMbps: analysisInput.negotiatedSpeedMbps,
                pdVoltageVolts: effectivePowerAdapter?.voltageVolts,
                pdCurrentAmps: effectivePowerAdapter?.currentAmps,
                pdPowerWatts: effectivePowerAdapter?.watts,
                dpAltModeActive: analysisInput.dpAltModeActive,
                bottleneckWarning: analysis.bottleneckWarning
            )
        }
    }

    static func comparePortKeys(_ lhs: String, _ rhs: String) -> Bool {
        let left = UsbCPhysicalPortKey.sortableComponent(lhs)
        let right = UsbCPhysicalPortKey.sortableComponent(rhs)
        if left.0 != right.0 { return left.0 < right.0 }
        return left.1.localizedStandardCompare(right.1) == .orderedAscending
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

    static func mergedPowerAdapters(_ adapters: [UsbCPowerAdapterInfo], typeCPhys: [UsbCTypeCPhyRecord]) -> [String: UsbCPowerAdapterInfo] {
        var result: [String: UsbCPowerAdapterInfo] = [:]
        var unkeyed: [UsbCPowerAdapterInfo] = []

        for adapter in adapters {
            if let key = adapter.physicalPortKey {
                if let existing = result[key] {
                    result[key] = richerPowerAdapter(existing, adapter)
                } else {
                    result[key] = adapter
                }
            } else {
                unkeyed.append(adapter)
            }
        }

        let chargingPhys = typeCPhys.filter(\.isChargingPort)
        if chargingPhys.count == 1, !unkeyed.isEmpty {
            let key = chargingPhys[0].physicalPortKey
            var merged = unkeyed.reduce(unkeyed[0]) { richerPowerAdapter($0, $1) }
            merged.physicalPortKey = key
            if let existing = result[key] {
                result[key] = richerPowerAdapter(existing, merged)
            } else {
                result[key] = merged
            }
        }

        return result
    }

    static func richerPowerAdapter(_ lhs: UsbCPowerAdapterInfo, _ rhs: UsbCPowerAdapterInfo) -> UsbCPowerAdapterInfo {
        var merged = lhs
        if merged.watts == nil || (rhs.watts ?? 0) > (merged.watts ?? 0) { merged.watts = rhs.watts ?? merged.watts }
        if merged.voltageVolts == nil { merged.voltageVolts = rhs.voltageVolts }
        if merged.currentAmps == nil { merged.currentAmps = rhs.currentAmps }
        if merged.description?.isEmpty != false { merged.description = rhs.description }
        merged.isWireless = merged.isWireless || rhs.isWireless
        if merged.physicalPortKey == nil { merged.physicalPortKey = rhs.physicalPortKey }
        return merged
    }

    static func inferredPhysicalCapability(thunderbolt: UsbCThunderboltPortRecord?, phy: UsbCTypeCPhyRecord?, usbDevice: UsbCUSBDeviceRecord?) -> Int? {
        if let capability = phy?.capabilityMbps { return capability }
        if let generation = thunderbolt?.thunderboltGeneration ?? phy?.thunderboltGeneration {
            switch generation {
            case 5: return 80_000
            case 3, 4: return 40_000
            default: break
            }
        }
        if thunderbolt != nil { return 40_000 }
        if let speed = usbDevice?.speedMbps, speed >= 20_000 { return 20_000 }
        if let speed = usbDevice?.speedMbps, speed >= 10_000 { return 10_000 }
        return nil
    }
}
