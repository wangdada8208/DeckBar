#if os(macOS)
import AppKit
import CoreGraphics
import Darwin
import DeckBarCore
import Foundation

actor MacDisplayBackend: DisplayBackend {
    private let nativeBrightness = NativeBrightnessController()
    private let ddcController: any DDCControlling
    private let onlineDisplayIDsProvider: @Sendable () -> [CGDirectDisplayID]
    private let isBuiltInProvider: @Sendable (CGDirectDisplayID) -> Bool
    private let screenNamesProvider: @Sendable () async -> [CGDirectDisplayID: String]
    private let audioOutputDevicesProvider: @Sendable () -> [DisplayAudioOutputDevice]
    private let reconcileOverlaysHandler: (@Sendable (Set<CGDirectDisplayID>) async -> Void)?
    private var overlayControllerStorage: SoftwareDimmingOverlayController?
    private var displayRefresh: Task<[DisplayItem], Never>?
    private var cachedDisplays: [DisplayID: DisplayItem] = [:]
    private var vcpMaximums: [DisplayID: [UInt8: UInt16]] = [:]
    private var unsupportedVCPCache = DDCUnsupportedVCPCache()
    private var overlayActiveDisplayIDs: Set<CGDirectDisplayID> = []
    private var savedBuiltInBrightness: NormalizedLevel?
    private var suppressedBuiltInDisplayID: CGDirectDisplayID?
    private var isBuiltInPanelSuppressed = false
    /// Startup blackout self-heal runs once per backend instance (P1-2);
    /// on failure the persisted state remains for the next launch.
    private var didAttemptPersistedSuppressionRestore = false

    init(
        ddcController: any DDCControlling = AppleSiliconDDCController(),
        onlineDisplayIDsProvider: @escaping @Sendable () -> [CGDirectDisplayID] = onlineDisplayIDs,
        isBuiltInProvider: @escaping @Sendable (CGDirectDisplayID) -> Bool = { CGDisplayIsBuiltin($0) != 0 },
        screenNamesProvider: @escaping @Sendable () async -> [CGDirectDisplayID: String] = { await screenNamesByDisplayID() },
        audioOutputDevicesProvider: (@Sendable () -> [DisplayAudioOutputDevice])? = nil,
        reconcileOverlaysHandler: (@Sendable (Set<CGDirectDisplayID>) async -> Void)? = nil
    ) {
        self.ddcController = ddcController
        self.onlineDisplayIDsProvider = onlineDisplayIDsProvider
        self.isBuiltInProvider = isBuiltInProvider
        self.screenNamesProvider = screenNamesProvider
        if let audioOutputDevicesProvider {
            self.audioOutputDevicesProvider = audioOutputDevicesProvider
        } else {
            let detector = DisplayAudioOutputDetector()
            self.audioOutputDevicesProvider = { detector.outputDevices() }
        }
        self.reconcileOverlaysHandler = reconcileOverlaysHandler
    }

    func listDisplays() async throws -> [DisplayItem] {
        // P1-2: self-heal must not depend on the seed-only
        // `loadBuiltInDisplays()` entry: a crash during blackout followed
        // by a plain refresh would otherwise leave the panel at 0 forever.
        await restorePersistedSuppressionIfNeeded()
        if let displayRefresh { return await displayRefresh.value }
        let refresh = Task { await self.collectDisplays() }
        displayRefresh = refresh
        let displays = await refresh.value
        displayRefresh = nil
        return displays
    }

    func loadBuiltInDisplays() async -> [DisplayItem] {
        // Self-heal a crash/kill during blackout: hardware brightness is
        // persisted by the system, so restore it before reading any values.
        await restorePersistedSuppressionIfNeeded()
        let names = await screenNamesByDisplayID()
        return onlineDisplayIDs().filter { CGDisplayIsBuiltin($0) != 0 }.map { rawID in
            let item = builtInDisplay(rawID, name: names[rawID] ?? "Built-in Display")
            cachedDisplays[item.id] = item
            return item
        }
    }

    private func collectDisplays() async -> [DisplayItem] {
        let displayIDs = onlineDisplayIDsProvider()
        let previousDisplays = cachedDisplays
        let previousDisplayIDs = Set(previousDisplays.keys)
        let currentDisplayIDs = Set(displayIDs.map(DisplayID.init))
        let previousRawIDs = Set(previousDisplays.keys.map(\.rawValue))
        if previousRawIDs != Set(displayIDs) {
            await ddcController.invalidate()
        }
        unsupportedVCPCache.reconcileTopology(
            previousDisplayIDs: previousDisplayIDs,
            currentDisplayIDs: currentDisplayIDs
        )
        // CGDirectDisplayIDs can be reused by a different physical display;
        // stale VCP maximums would mis-scale its brightness.
        vcpMaximums = vcpMaximums.filter { displayIDs.contains($0.key.rawValue) }
        let names = await screenNamesProvider()
        let audioOutputDevices = audioOutputDevicesProvider()
        let externalDisplayCount = displayIDs.filter { !isBuiltInProvider($0) }.count
        var result: [DisplayItem] = []
        var activeSoftwareIDs = Set<CGDirectDisplayID>()

        for rawID in displayIDs {
            let displayID = DisplayID(rawID)
            let isBuiltIn = isBuiltInProvider(rawID)
            let name = names[rawID] ?? (isBuiltIn ? "Built-in Display" : "External Display \(rawID)")
            let previous = cachedDisplays[displayID]

            if isBuiltIn {
                let item = builtInDisplay(rawID, name: name)
                if item.controlMode == .softwareDimming { activeSoftwareIDs.insert(rawID) }
                result.append(item)
                continue
            }

            if await ddcController.hasService(for: rawID) {
                var maximums = vcpMaximums[displayID] ?? [:]
                let fallbackBrightness = previous?.brightness ?? NormalizedLevel(0.5)
                var hardwareBrightness: NormalizedLevel?
                var brightnessReadSucceeded = false
                if let reply = try? await ddcController.readVCP(displayID: rawID, code: VCPCode.brightness.rawValue),
                   reply.result == .noError, reply.maximumValue > 0 {
                    maximums[VCPCode.brightness.rawValue] = reply.maximumValue
                    hardwareBrightness = VCPValueConverter.normalizedLevel(for: reply.currentValue, maximum: reply.maximumValue)
                    brightnessReadSucceeded = true
                }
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

                let hasMatchingAudioOutput = DisplayAudioCapabilityMatcher.matchingAudioOutput(
                    displayName: name,
                    audioOutputDevices: audioOutputDevices,
                    allowsUnnamedSingleDeviceFallback: externalDisplayCount == 1
                ) != nil

                var detectedVolume: NormalizedLevel?
                var detectedVolumeMaximum: UInt16?
                if hasMatchingAudioOutput,
                   !unsupportedVCPCache.isUnsupported(.speakerVolume, for: displayID) {
                    var volumeReply: DDCVCPFeatureReply?
                    var volumeReadFailed = false
                    do {
                        volumeReply = try await ddcController.readVCP(displayID: rawID, code: VCPCode.speakerVolume.rawValue)
                    } catch {
                        volumeReadFailed = true
                    }
                    if DDCUnsupportedVCPCache.shouldMarkUnsupported(
                        reply: volumeReply,
                        errorOccurred: volumeReadFailed,
                        brightnessReadSucceeded: brightnessReadSucceeded
                    ) {
                        unsupportedVCPCache.markUnsupported(.speakerVolume, for: displayID)
                    } else if let volumeReply,
                              volumeReply.result == .noError,
                              volumeReply.maximumValue > 0 {
                        maximums[VCPCode.speakerVolume.rawValue] = volumeReply.maximumValue
                        detectedVolumeMaximum = volumeReply.maximumValue
                        detectedVolume = VCPValueConverter.normalizedLevel(
                            for: volumeReply.currentValue,
                            maximum: volumeReply.maximumValue
                        )
                    }
                }

                let supportsVolume = hasMatchingAudioOutput && DisplayAudioCapabilityMatcher.supportsVolumeControl(
                    displayName: name,
                    isBuiltIn: false,
                    ddcSpeakerVolumeMaximum: detectedVolumeMaximum,
                    audioOutputDevices: audioOutputDevices,
                    allowsUnnamedSingleDeviceFallback: externalDisplayCount == 1
                )

                var muteReply: DDCVCPFeatureReply?
                if supportsVolume,
                   !unsupportedVCPCache.isUnsupported(.audioMute, for: displayID) {
                    var muteReadFailed = false
                    do {
                        muteReply = try await ddcController.readVCP(displayID: rawID, code: VCPCode.audioMute.rawValue)
                    } catch {
                        muteReadFailed = true
                    }
                    if DDCUnsupportedVCPCache.shouldMarkUnsupported(
                        reply: muteReply,
                        errorOccurred: muteReadFailed,
                        brightnessReadSucceeded: brightnessReadSucceeded
                    ) {
                        unsupportedVCPCache.markUnsupported(.audioMute, for: displayID)
                    }
                }
                let muted = supportsVolume && muteReply?.result == .noError && muteReply?.currentValue == 1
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

        for index in result.indices {
            let id = result[index].id
            if let previous = previousDisplays[id], let current = cachedDisplays[id] {
                if current.brightness != previous.brightness { result[index].brightness = current.brightness }
                if current.volume != previous.volume, result[index].supportsVolume { result[index].volume = current.volume }
                if current.isMuted != previous.isMuted, result[index].supportsVolume { result[index].isMuted = current.isMuted }
            }
        }
        cachedDisplays = Dictionary(uniqueKeysWithValues: result.map { ($0.id, $0) })
        overlayActiveDisplayIDs.formIntersection(Set(displayIDs))
        let retainedOverlayIDs = activeSoftwareIDs.union(overlayActiveDisplayIDs)
        if let reconcileOverlaysHandler {
            await reconcileOverlaysHandler(retainedOverlayIDs)
        } else {
            let overlayController = await overlayController()
            await overlayController.reconcileDimmingWindows(activeDisplayIDs: retainedOverlayIDs)
        }
        return result.compactMap { cachedDisplays[$0.id] }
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
                try await ddcController.writeVCP(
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
        try await ddcController.writeVCP(displayID: display.id.rawValue, code: VCPCode.speakerVolume.rawValue, value: VCPValueConverter.vcpValue(for: level, maximum: maximum))
        cachedDisplays[displayID]?.volume = level
    }

    func setMuted(_ muted: Bool, for displayID: DisplayID) async throws {
        let display = try await display(for: displayID)
        guard display.controlMode == .ddcHardware, display.supportsVolume else {
            throw DeckBarError.unsupported("Mute requires DDC hardware control and a matching audio output device")
        }
        try await ddcController.writeVCP(displayID: display.id.rawValue, code: VCPCode.audioMute.rawValue, value: VCPValueConverter.muteValue(isMuted: muted))
        cachedDisplays[displayID]?.isMuted = muted
    }

    func setBuiltInPanelSuppressed(_ suppressed: Bool) async throws {
        if suppressed {
            try await suppressBuiltInPanel { true }
            return
        }
        let overlayController = await overlayController()
        // Hardware first, software overlay second: never reveal a panel
        // whose backlight is still at zero. Keep the overlay and saved
        // state if the hardware write keeps failing, so retries can heal.
        if let builtInID = firstBuiltInDisplayID() ?? suppressedBuiltInDisplayID {
            let persistedSaved = persistedSuppression()?.savedBrightness
            let target = BuiltInPanelBrightnessPolicy.restoreBrightness(
                saved: savedBuiltInBrightness ?? persistedSaved
            )
            var restored = false
            for attempt in 0..<3 {
                if nativeBrightness.setBrightness(displayID: builtInID, level: target.value) {
                    restored = true
                    break
                }
                if attempt < 2 { try? await Task.sleep(for: .milliseconds(150)) }
            }
            guard restored else {
                throw DeckBarError.operationFailed("Built-in backlight could not be restored")
            }
        }
        await overlayController.setBuiltInBlackout(enabled: false)
        savedBuiltInBrightness = nil
        suppressedBuiltInDisplayID = nil
        isBuiltInPanelSuppressed = false
        clearPersistedSuppression()
    }

    func suppressBuiltInPanel(whileRequested isStillRequested: @Sendable () -> Bool) async throws {
        let overlayController = await overlayController()
        guard isStillRequested() else { throw CancellationError() }
        let ids = onlineDisplayIDs()
        guard let builtInID = ids.first(where: { CGDisplayIsBuiltin($0) != 0 }),
              ids.contains(where: { CGDisplayIsBuiltin($0) == 0 }) else {
            throw DeckBarError.unsupported("Blackout requires a built-in and an online external display")
        }
        let currentBrightness = nativeBrightness.brightness(displayID: builtInID).map(NormalizedLevel.init)
            ?? cachedDisplays.values.first(where: { $0.isBuiltIn })?.brightness
        let brightnessToPersist = BuiltInPanelBrightnessPolicy.brightnessToSave(
            current: currentBrightness,
            alreadySaved: savedBuiltInBrightness
        )
        savedBuiltInBrightness = brightnessToPersist
        // Persist before zeroing the hardware backlight: if the process is
        // killed or crashes while suppressed, next launch restores from
        // this instead of leaving the panel dark.
        persistSuppression(displayID: builtInID, savedBrightness: brightnessToPersist)
        let hardwareSucceeded = nativeBrightness.setBrightness(
            displayID: builtInID,
            level: BuiltInPanelBrightnessPolicy.suppressionHardwareBrightness.value
        )
        guard hardwareSucceeded else {
            savedBuiltInBrightness = nil
            suppressedBuiltInDisplayID = nil
            isBuiltInPanelSuppressed = false
            clearPersistedSuppression()
            throw DeckBarError.operationFailed("Built-in backlight could not be set to zero")
        }
        suppressedBuiltInDisplayID = builtInID
        isBuiltInPanelSuppressed = true
        let didShow = await overlayController.setBuiltInBlackout(enabled: true, whileRequested: isStillRequested)
        guard didShow, isStillRequested(), onlineDisplayIDs().contains(where: { CGDisplayIsBuiltin($0) == 0 }) else {
            try await setBuiltInPanelSuppressed(false)
            if !isStillRequested() { throw CancellationError() }
            throw DeckBarError.operationFailed("External display disconnected before blackout completed")
        }
    }

    func restoreSafetyState() async {
        // Hardware first (with retries), overlay second. If the hardware
        // write still fails the persisted suppression is kept so the next
        // launch can finish the restore.
        var hardwareRestored = true
        if let builtInID = firstBuiltInDisplayID() ?? suppressedBuiltInDisplayID {
            let current = nativeBrightness.brightness(displayID: builtInID)
            let persistedSaved = persistedSuppression()?.savedBrightness
            if isBuiltInPanelSuppressed || persistedSaved != nil || (current ?? 1) <= 0.001 {
                let target = BuiltInPanelBrightnessPolicy.restoreBrightness(
                    saved: savedBuiltInBrightness ?? persistedSaved
                )
                var restored = false
                for attempt in 0..<3 {
                    if nativeBrightness.setBrightness(displayID: builtInID, level: target.value) {
                        restored = true
                        break
                    }
                    if attempt < 2 { try? await Task.sleep(for: .milliseconds(150)) }
                }
                hardwareRestored = restored
            }
        }
        if let overlayControllerStorage {
            await overlayControllerStorage.removeAll()
        }
        overlayActiveDisplayIDs.removeAll()
        if hardwareRestored { clearPersistedSuppression() }
        savedBuiltInBrightness = nil
        suppressedBuiltInDisplayID = nil
        isBuiltInPanelSuppressed = false
    }

    private static let persistedSavedBrightnessKey = "DeckBar.display.savedBuiltInBrightness"
    private static let persistedSuppressedDisplayIDKey = "DeckBar.display.suppressedBuiltInDisplayID"

    private func persistSuppression(displayID: CGDirectDisplayID, savedBrightness: NormalizedLevel) {
        UserDefaults.standard.set(savedBrightness.value, forKey: Self.persistedSavedBrightnessKey)
        UserDefaults.standard.set(Int(displayID), forKey: Self.persistedSuppressedDisplayIDKey)
    }

    private func clearPersistedSuppression() {
        UserDefaults.standard.removeObject(forKey: Self.persistedSavedBrightnessKey)
        UserDefaults.standard.removeObject(forKey: Self.persistedSuppressedDisplayIDKey)
    }

    private func persistedSuppression() -> (displayID: CGDirectDisplayID?, savedBrightness: NormalizedLevel?)? {
        let savedObject = UserDefaults.standard.object(forKey: Self.persistedSavedBrightnessKey)
        let idObject = UserDefaults.standard.object(forKey: Self.persistedSuppressedDisplayIDKey)
        guard savedObject != nil || idObject != nil else { return nil }
        let saved = (savedObject as? NSNumber).map { NormalizedLevel($0.doubleValue) }
        let displayID = (idObject as? NSNumber).map { CGDirectDisplayID($0.uint32Value) }
        return (displayID: displayID, savedBrightness: saved)
    }

    /// Startup self-heal for a process killed/crashed while suppressed.
    /// Runs once per instance, at either display-listing entry (P1-2),
    /// in actor-async form (W5: no blocking `usleep` on the actor).
    /// Only runs when persisted state exists.
    private func restorePersistedSuppressionIfNeeded() async {
        guard !didAttemptPersistedSuppressionRestore else { return }
        didAttemptPersistedSuppressionRestore = true
        guard let persisted = persistedSuppression() else { return }
        // P1-2: prefer the *current* built-in display. A persisted
        // displayID can have been reused by a different physical screen
        // (CGDirectDisplayIDs are not stable identities) — writing
        // brightness there would light the wrong panel. Fall back to the
        // persisted ID only if it is still a built-in display.
        let targetID = firstBuiltInDisplayID()
            ?? persisted.displayID.flatMap { CGDisplayIsBuiltin($0) != 0 ? $0 : nil }
        guard let targetID else { return }
        let target = BuiltInPanelBrightnessPolicy.restoreBrightness(
            saved: persisted.savedBrightness ?? savedBuiltInBrightness
        )
        for attempt in 0..<3 {
            if nativeBrightness.setBrightness(displayID: targetID, level: target.value) {
                clearPersistedSuppression()
                NSLog("DeckBar restored built-in panel brightness after suppressed-state crash (level %@)", NSNumber(value: target.value))
                return
            }
            if attempt < 2 { try? await Task.sleep(for: .milliseconds(120)) }
        }
        NSLog("DeckBar could not restore built-in panel brightness on startup; persisted suppression kept for next launch")
    }

    private func applyOverlay(alpha: NormalizedLevel, displayID: CGDirectDisplayID) async {
        let overlayController = await overlayController()
        // The controller stores the desired alpha even when no screen is
        // available yet; reconcileDimmingWindows replays it later, so mark
        // the display retained here even if this call could not show a window.
        _ = await overlayController.setDimming(alpha: alpha, displayID: displayID)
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

    private func builtInDisplay(_ rawID: CGDirectDisplayID, name: String) -> DisplayItem {
        let id = DisplayID(rawID)
        let brightness = nativeBrightness.brightness(displayID: rawID).map(NormalizedLevel.init)
            ?? cachedDisplays[id]?.brightness ?? NormalizedLevel(0.5)
        let mode: DisplayControlMode = nativeBrightness.canChangeBrightness(displayID: rawID) ? .appleNative : .softwareDimming
        return DisplayItem(id: id, name: name, isBuiltIn: true, isOnline: true, controlMode: mode,
                           brightness: brightness, volume: nil, isMuted: false)
    }

    private func firstBuiltInDisplayID() -> CGDirectDisplayID? {
        onlineDisplayIDs().first { CGDisplayIsBuiltin($0) != 0 }
    }
}

func onlineDisplayIDs() -> [CGDirectDisplayID] {
    var count: UInt32 = 0
    guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }
    return Array(ids.prefix(Int(count)))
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
