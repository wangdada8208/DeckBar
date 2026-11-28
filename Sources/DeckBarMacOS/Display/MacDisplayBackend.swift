#if os(macOS)
import AppKit
import CoreGraphics
import DeckBarCore
import Foundation

actor MacDisplayBackend: DisplayBackend {
    private let nativeBrightness = NativeBrightnessController()
    private let ddcController = AppleSiliconDDCController()
    private var overlayControllerStorage: SoftwareDimmingOverlayController?
    private var cachedDisplays: [DisplayID: DisplayItem] = [:]
    private var vcpMaximums: [DisplayID: [UInt8: UInt16]] = [:]

    func listDisplays() async throws -> [DisplayItem] {
        let displayIDs = onlineDisplayIDs()
        let previousRawIDs = Set(cachedDisplays.keys.map(\.rawValue))
        if previousRawIDs != Set(displayIDs) {
            ddcController.invalidate()
        }
        let names = await screenNamesByDisplayID()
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
                let brightness = readLevel(displayID: displayID, rawID: rawID, code: .brightness, fallback: fallbackBrightness, maximums: &maximums) ?? fallbackBrightness
                let volume = readLevel(displayID: displayID, rawID: rawID, code: .speakerVolume, fallback: previous?.volume, maximums: &maximums)
                let muteReply = try? ddcController.readVCP(displayID: rawID, code: VCPCode.audioMute.rawValue)
                let muted = muteReply?.currentValue == 1
                vcpMaximums[displayID] = maximums
                result.append(DisplayItem(
                    id: displayID,
                    name: name,
                    isBuiltIn: false,
                    isOnline: true,
                    controlMode: .ddcHardware,
                    brightness: brightness,
                    volume: volume,
                    isMuted: muted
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
        let overlayController = await overlayController()
        await overlayController.reconcileDimmingWindows(activeDisplayIDs: activeSoftwareIDs)
        return result
    }

    func setBrightness(_ level: NormalizedLevel, for displayID: DisplayID) async throws {
        let display = try await display(for: displayID)
        let rawID = display.id.rawValue

        switch display.controlMode {
        case .appleNative:
            guard nativeBrightness.setBrightness(displayID: rawID, level: level.value) else {
                throw DeckBarError.operationFailed("Native brightness write failed for display \(rawID)")
            }
        case .ddcHardware:
            let maximum = vcpMaximums[displayID]?[VCPCode.brightness.rawValue] ?? 100
            try ddcController.writeVCP(displayID: rawID, code: VCPCode.brightness.rawValue, value: VCPValueConverter.vcpValue(for: level, maximum: maximum))
        case .softwareDimming:
            let overlayController = await overlayController()
            await overlayController.setDimming(level: level, displayID: rawID)
        }
        cachedDisplays[displayID]?.brightness = level
    }

    func setVolume(_ level: NormalizedLevel, for displayID: DisplayID) async throws {
        let display = try await display(for: displayID)
        guard display.controlMode == .ddcHardware else {
            throw DeckBarError.unsupported("Volume requires DDC hardware control")
        }
        let maximum = vcpMaximums[displayID]?[VCPCode.speakerVolume.rawValue] ?? 100
        try ddcController.writeVCP(displayID: display.id.rawValue, code: VCPCode.speakerVolume.rawValue, value: VCPValueConverter.vcpValue(for: level, maximum: maximum))
        cachedDisplays[displayID]?.volume = level
    }

    func setMuted(_ muted: Bool, for displayID: DisplayID) async throws {
        let display = try await display(for: displayID)
        guard display.controlMode == .ddcHardware else {
            throw DeckBarError.unsupported("Mute requires DDC hardware control")
        }
        try ddcController.writeVCP(displayID: display.id.rawValue, code: VCPCode.audioMute.rawValue, value: VCPValueConverter.muteValue(isMuted: muted))
        cachedDisplays[displayID]?.isMuted = muted
    }

    func setBuiltInPanelSuppressed(_ suppressed: Bool) async throws {
        let overlayController = await overlayController()
        await overlayController.setBuiltInBlackout(enabled: suppressed)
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

    private func readLevel(
        displayID: DisplayID,
        rawID: CGDirectDisplayID,
        code: VCPCode,
        fallback: NormalizedLevel?,
        maximums: inout [UInt8: UInt16]
    ) -> NormalizedLevel? {
        guard let reply = try? ddcController.readVCP(displayID: rawID, code: code.rawValue),
              reply.result == .noError,
              reply.maximumValue > 0 else { return fallback }
        maximums[code.rawValue] = reply.maximumValue
        return VCPValueConverter.normalizedLevel(for: reply.currentValue, maximum: reply.maximumValue)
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
