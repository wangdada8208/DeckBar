#if os(macOS)
import AppKit
import CoreGraphics
import DeckBarCore
import Foundation

actor MacDisplayBackend: DisplayBackend {
    private let nativeBrightness = NativeBrightnessController()
    private let ddcController = AppleSiliconDDCController()
    private let audioOutputDetector = DisplayAudioOutputDetector()
    private var overlayControllerStorage: SoftwareDimmingOverlayController?
    private var cachedDisplays: [DisplayID: DisplayItem] = [:]
    private var vcpMaximums: [DisplayID: [UInt8: UInt16]] = [:]
    private var overlayActiveDisplayIDs: Set<CGDirectDisplayID> = []
    private var savedBuiltInBrightness: NormalizedLevel?
    private var suppressedBuiltInDisplayID: CGDirectDisplayID?
    private var isBuiltInPanelSuppressed = false

    func listDisplays() async throws -> [DisplayItem] {
        let displayIDs = onlineDisplayIDs()
        let previousRawIDs = Set(cachedDisplays.keys.map(\.rawValue))
        if previousRawIDs != Set(displayIDs) {
            ddcController.invalidate()
        }
        let names = await screenNamesByDisplayID()
        let audioOutputDevices = audioOutputDetector.outputDevices()
        let externalDisplayCount = displayIDs.filter { CGDisplayIsBuiltin($0) == 0 }.count
        var result: [DisplayItem] = []
        var activeSoftwareIDs = Set<CGDirectDisplayID>()

        for rawID in displayIDs {
            let displayID = DisplayID(rawID)
            let isBuiltIn = CGDisplayIsBuiltin(rawID) != 0
            let name = names[rawID] ?? (isBuiltIn ? "Built-in Display" : "External Display \(rawID)")
            let previous = cachedDisplays[displayID]

            if isBuiltIn {
                let brightness = nativeBrightness.brightness(displayID: rawID).map(NormalizedLevel.init) ?? previous?.brightness ?? NormalizedLevel(0.5)
                let mode: DisplayControlMode = nativeBrightness.canChangeBrightness(displayID: rawID) ? .appleNative : .softwareDimming
                if mode == .softwareDimming { activeSoftwareIDs.insert(rawID) }
                result.append(DisplayItem(
                    id: displayID,
                    name: name,
                    isBuiltIn: true,
                    isOnline: true,
                    controlMode: mode,
                    brightness: brightness,
                    volume: nil,
                    isMuted: false
                ))
                continue
            }

            if ddcController.service(for: rawID) != nil {
                var maximums = vcpMaximums[displayID] ?? [:]
                let fallbackBrightness = previous?.brightness ?? NormalizedLevel(0.5)
                let hardwareBrightness = readValidLevel(rawID: rawID, code: .brightness, maximums: &maximums)
                let detectedLogicalBrightness = hardwareBrightness.map {
                    DisplayDimmingCurve.logicalLevel(forHardwareLevel: $0, mode: .ddcHardware)
                }
                let brightness: NormalizedLevel
                if hardwareBrightness?.value == 0,
                   let previous,
                   previous.brightness.value <= DisplayDimmingCurve.ddcHardwareFloor {
                    brightness = previous.brightness
                } else {
                    brightness = detectedLogicalBrightness ?? fallbackBrightness
                }
                let volumeMaximumReply = try? ddcController.readVCP(displayID: rawID, code: VCPCode.speakerVolume.rawValue)
                let hasReadableVolumeMaximum = volumeMaximumReply?.result == .noError && (volumeMaximumReply?.maximumValue ?? 0) > 0
                var detectedVolume: NormalizedLevel?
                var detectedVolumeMaximum: UInt16?
                if hasReadableVolumeMaximum, let volumeMaximumReply {
                    maximums[VCPCode.speakerVolume.rawValue] = volumeMaximumReply.maximumValue
                    detectedVolumeMaximum = volumeMaximumReply.maximumValue
                    detectedVolume = VCPValueConverter.normalizedLevel(
                        for: volumeMaximumReply.currentValue,
                        maximum: volumeMaximumReply.maximumValue
                    )
                }
                let supportsVolume = DisplayAudioCapabilityMatcher.supportsVolumeControl(
                    displayName: name,
                    isBuiltIn: false,
                    ddcSpeakerVolumeMaximum: detectedVolumeMaximum,
                    audioOutputDevices: audioOutputDevices,
                    allowsUnnamedSingleDeviceFallback: externalDisplayCount == 1
                )
                let muteReply: DDCVCPFeatureReply?
                if supportsVolume {
                    muteReply = try? ddcController.readVCP(displayID: rawID, code: VCPCode.audioMute.rawValue)
                } else {
                    muteReply = nil
                }
                let muted = supportsVolume && muteReply?.currentValue == 1
                vcpMaximums[displayID] = maximums
                result.append(DisplayItem(
                    id: displayID,
                    name: name,
                    isBuiltIn: false,
                    isOnline: true,
                    controlMode: .ddcHardware,
                    brightness: brightness,
                    volume: supportsVolume ? detectedVolume : nil,
                    isMuted: supportsVolume ? muted : false
                ))
            } else {
                activeSoftwareIDs.insert(rawID)
                result.append(DisplayItem(
                    id: displayID,
                    name: name,
                    isBuiltIn: false,
                    isOnline: true,
                    controlMode: .softwareDimming,
                    brightness: previous?.brightness ?? .one,
                    volume: nil,
                    isMuted: false
                ))
            }
        }

        cachedDisplays = Dictionary(uniqueKeysWithValues: result.map { ($0.id, $0) })
        overlayActiveDisplayIDs.formIntersection(Set(displayIDs))
        let retainedOverlayIDs = activeSoftwareIDs.union(overlayActiveDisplayIDs)
        let overlayController = await overlayController()
        await overlayController.reconcileDimmingWindows(activeDisplayIDs: retainedOverlayIDs)
        return result
    }

    func setBrightness(_ level: NormalizedLevel, for displayID: DisplayID) async throws {
        let display = try await display(for: displayID)
        let rawID = display.id.rawValue
        let plan = DisplayDimmingCurve.plan(for: level, mode: display.controlMode)

        switch display.controlMode {
        case .appleNative:
            guard let hardwareLevel = plan.hardwareLevel,
                  nativeBrightness.setBrightness(displayID: rawID, level: hardwareLevel.value) else {
                throw DeckBarError.operationFailed("Native brightness write failed for display \(rawID)")
            }
            await applyOverlay(alpha: plan.overlayAlpha, displayID: rawID)
        case .ddcHardware:
            if let hardwareLevel = plan.hardwareLevel {
                let maximum = vcpMaximums[displayID]?[VCPCode.brightness.rawValue] ?? 100
                try ddcController.writeVCP(
                    displayID: rawID,
                    code: VCPCode.brightness.rawValue,
                    value: VCPValueConverter.vcpValue(for: hardwareLevel, maximum: maximum)
                )
            }
            await applyOverlay(alpha: plan.overlayAlpha, displayID: rawID)
        case .softwareDimming:
            await applyOverlay(alpha: plan.overlayAlpha, displayID: rawID)
        }
        cachedDisplays[displayID]?.brightness = level
    }

    func setVolume(_ level: NormalizedLevel, for displayID: DisplayID) async throws {
        let display = try await display(for: displayID)
        guard display.controlMode == .ddcHardware, display.supportsVolume else {
            throw DeckBarError.unsupported("Volume requires DDC hardware control and a matching audio output device")
        }
        let maximum = vcpMaximums[displayID]?[VCPCode.speakerVolume.rawValue] ?? 100
        try ddcController.writeVCP(displayID: display.id.rawValue, code: VCPCode.speakerVolume.rawValue, value: VCPValueConverter.vcpValue(for: level, maximum: maximum))
        cachedDisplays[displayID]?.volume = level
    }

    func setMuted(_ muted: Bool, for displayID: DisplayID) async throws {
        let display = try await display(for: displayID)
        guard display.controlMode == .ddcHardware, display.supportsVolume else {
            throw DeckBarError.unsupported("Mute requires DDC hardware control and a matching audio output device")
        }
        try ddcController.writeVCP(displayID: display.id.rawValue, code: VCPCode.audioMute.rawValue, value: VCPValueConverter.muteValue(isMuted: muted))
        cachedDisplays[displayID]?.isMuted = muted
    }

    func setBuiltInPanelSuppressed(_ suppressed: Bool) async throws {
        let overlayController = await overlayController()
        if suppressed {
            guard let builtInID = firstBuiltInDisplayID() else {
                throw DeckBarError.unsupported("No built-in display is present")
            }
            let currentBrightness = nativeBrightness.brightness(displayID: builtInID).map(NormalizedLevel.init)
                ?? cachedDisplays.values.first(where: { $0.isBuiltIn })?.brightness
            savedBuiltInBrightness = BuiltInPanelBrightnessPolicy.brightnessToSave(
                current: currentBrightness,
                alreadySaved: savedBuiltInBrightness
            )
            let hardwareSucceeded = nativeBrightness.setBrightness(
                displayID: builtInID,
                level: BuiltInPanelBrightnessPolicy.suppressionHardwareBrightness.value
            )
            guard hardwareSucceeded else {
                suppressedBuiltInDisplayID = nil
                isBuiltInPanelSuppressed = false
                throw DeckBarError.operationFailed("Built-in backlight could not be set to zero")
            }
            await overlayController.setBuiltInBlackout(enabled: true)
            suppressedBuiltInDisplayID = builtInID
            isBuiltInPanelSuppressed = true
            return
        }

        if let builtInID = firstBuiltInDisplayID() ?? suppressedBuiltInDisplayID {
            let target = BuiltInPanelBrightnessPolicy.restoreBrightness(saved: savedBuiltInBrightness)
            guard nativeBrightness.setBrightness(displayID: builtInID, level: target.value) else {
                throw DeckBarError.operationFailed("Built-in backlight could not be restored")
            }
        }
        await overlayController.setBuiltInBlackout(enabled: false)
        savedBuiltInBrightness = nil
        suppressedBuiltInDisplayID = nil
        isBuiltInPanelSuppressed = false
    }

    func restoreSafetyState() async {
        if let overlayControllerStorage {
            await overlayControllerStorage.removeAll()
        }
        overlayActiveDisplayIDs.removeAll()

        if let builtInID = firstBuiltInDisplayID() ?? suppressedBuiltInDisplayID {
            let current = nativeBrightness.brightness(displayID: builtInID)
            if isBuiltInPanelSuppressed || (current ?? 1) <= 0.001 {
                let target = BuiltInPanelBrightnessPolicy.restoreBrightness(saved: savedBuiltInBrightness)
                _ = nativeBrightness.setBrightness(displayID: builtInID, level: target.value)
            }
        }
        savedBuiltInBrightness = nil
        suppressedBuiltInDisplayID = nil
        isBuiltInPanelSuppressed = false
    }

    private func applyOverlay(alpha: NormalizedLevel, displayID: CGDirectDisplayID) async {
        let overlayController = await overlayController()
        await overlayController.setDimming(alpha: alpha, displayID: displayID)
        if alpha.value > 0.001 {
            overlayActiveDisplayIDs.insert(displayID)
        } else {
            overlayActiveDisplayIDs.remove(displayID)
        }
    }

    private func overlayController() async -> SoftwareDimmingOverlayController {
        if let overlayControllerStorage { return overlayControllerStorage }
        let controller = await MainActor.run { SoftwareDimmingOverlayController() }
        overlayControllerStorage = controller
        return controller
    }

    private func display(for displayID: DisplayID) async throws -> DisplayItem {
        if let display = cachedDisplays[displayID] { return display }
        _ = try await listDisplays()
        guard let display = cachedDisplays[displayID] else { throw DeckBarError.displayNotFound(displayID) }
        return display
    }

    private func readValidLevel(
        rawID: CGDirectDisplayID,
        code: VCPCode,
        maximums: inout [UInt8: UInt16]
    ) -> NormalizedLevel? {
        guard let reply = try? ddcController.readVCP(displayID: rawID, code: code.rawValue),
              reply.result == .noError,
              reply.maximumValue > 0 else { return nil }
        maximums[code.rawValue] = reply.maximumValue
        return VCPValueConverter.normalizedLevel(for: reply.currentValue, maximum: reply.maximumValue)
    }

    private func firstBuiltInDisplayID() -> CGDirectDisplayID? {
        onlineDisplayIDs().first { CGDisplayIsBuiltin($0) != 0 }
    }

    private func onlineDisplayIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }
}
@MainActor
private func screenNamesByDisplayID() -> [CGDirectDisplayID: String] {
    var result: [CGDirectDisplayID: String] = [:]
    let key = NSDeviceDescriptionKey("NSScreenNumber")
    for screen in NSScreen.screens {
        if let number = screen.deviceDescription[key] as? NSNumber {
            result[number.uint32Value] = screen.localizedName
        }
    }
    return result
}

#endif
