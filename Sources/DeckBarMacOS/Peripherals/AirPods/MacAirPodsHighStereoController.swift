#if os(macOS)
import AppKit
import CoreAudio
import AVFoundation
import DeckBarCore
import Observation

@MainActor
@Observable
final class MacAirPodsHighStereoController {
    enum MicrophonePermission: Equatable {
        case inactive, requesting, authorized, needsPermission
    }

    private typealias HAL = AirPodsAudioHardware
    private static let routeKey = "microphoneInputRoutingMode"
    private(set) var routingMode: MicrophoneInputRoutingMode
    private(set) var inputName: String?
    private(set) var headsetName: String?
    private(set) var wiredHeadsetName: String?
    var hasWiredHeadset: Bool { wiredHeadsetName != nil }
    private(set) var audioNames: [String] = []
    private(set) var routeFailed = false
    @ObservationIgnored private var sleeping = false
    @ObservationIgnored private var routeTask: Task<Void, Never>?
    @ObservationIgnored private var routeListeners: [AirPodsAudioListener] = []
    @ObservationIgnored private var builtInListeners: [AirPodsAudioListener] = []
    @ObservationIgnored private var observedBuiltInIDs: Set<AudioDeviceID> = []

    private(set) var preferences: AirPodsHighStereoPreferences
    private(set) var snapshot = AirPodsHighStereoSnapshot()
    private(set) var microphonePermission: MicrophonePermission = .inactive

    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var permissionRequest: Task<Void, Never>?
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private lazy var engine = AirPodsHighStereoEngine { [weak self] snapshot in
        DispatchQueue.main.async {
            guard let self, self.started, self.preferences.isEnabled else { return }
            if self.snapshot != snapshot { self.snapshot = snapshot }
        }
    }

    let isSupported: Bool

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        routingMode = defaults?.string(forKey: Self.routeKey).flatMap(MicrophoneInputRoutingMode.init(rawValue:)) ?? .followSystem
        preferences = defaults.map(AirPodsHighStereoPreferences.init(defaults:)) ?? .init()
        #if arch(arm64)
        if #available(macOS 26, *) {
            isSupported = true
        } else {
            isSupported = false
        }
        #else
        isSupported = false
        #endif
        if !isSupported { snapshot.state = .unavailable }
    }

    func start() {
        guard defaults != nil, !started else { return }
        started = true
        sleeping = false
        startRouting()
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.willSleepNotification) {
            $0.sleeping = true
            $0.routeTask?.cancel()
            $0.engine.setSleeping(true)
        }
        observe(workspace, NSWorkspace.didWakeNotification) {
            $0.sleeping = false
            $0.refreshRouting()
            $0.engine.setSleeping(false)
        }
        guard isSupported else { return }
        let distributed = DistributedNotificationCenter.default()
        observe(distributed, Notification.Name("com.apple.screenIsLocked")) { $0.engine.setScreenLocked(true) }
        observe(distributed, Notification.Name("com.apple.screenIsUnlocked")) { $0.engine.setScreenLocked(false) }
        observe(.default, NSApplication.didBecomeActiveNotification) { $0.refreshMicrophonePermission() }
        refreshMicrophonePermission()
        if preferences.isEnabled { configureEngine() }
    }

    func setRoutingMode(_ mode: MicrophoneInputRoutingMode) {
        guard routingMode != mode else { return }
        routingMode = mode
        defaults?.set(mode.rawValue, forKey: Self.routeKey)
        updateMicrophonePermission(request: false)
        refreshRouting()
        if preferences.isEnabled { configureEngine() }
    }

    private func startRouting() {
        let selectors = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice,
                         kAudioHardwarePropertyDefaultOutputDevice]
        routeListeners = selectors.compactMap { selector in
            AirPodsAudioListener(device: HAL.system, property: HAL.address(selector), queue: .main) { [weak self] in
                Task { @MainActor in self?.refreshRouting(debounce: true) }
            }
        }
        refreshRouting()
    }

    private func stopRouting() {
        routeListeners.removeAll()
        builtInListeners.removeAll()
        observedBuiltInIDs.removeAll()
        routeTask?.cancel()
        routeTask = nil
    }

    private func updateBuiltInListeners(for devices: [HAL.AudioDevice]) {
        let builtInDevices = devices.filter(\.isBuiltIn)
        let builtInIDs = Set(builtInDevices.map(\.id))
        guard builtInIDs != observedBuiltInIDs else { return }
        observedBuiltInIDs = builtInIDs
        builtInListeners.removeAll()
        for device in builtInDevices {
            var candidates: [AudioObjectPropertyAddress] = []
            if device.hasOutput {
                candidates.append(HAL.address(kAudioDevicePropertyDataSource, scope: kAudioDevicePropertyScopeOutput))
                candidates.append(HAL.address(kAudioDevicePropertyJackIsConnected, scope: kAudioDevicePropertyScopeOutput))
            }
            if device.hasInput {
                candidates.append(HAL.address(kAudioDevicePropertyDataSource, scope: kAudioDevicePropertyScopeInput))
                candidates.append(HAL.address(kAudioDevicePropertyJackIsConnected, scope: kAudioDevicePropertyScopeInput))
            }
            for var property in candidates where AudioObjectHasProperty(device.id, &property) {
                if let listener = AirPodsAudioListener(device: device.id, property: property, queue: .main, onChange: { [weak self] in
                    Task { @MainActor in self?.refreshRouting(debounce: true) }
                }) {
                    builtInListeners.append(listener)
                }
            }
        }
    }

    func refreshRouting(debounce: Bool = false) {
        guard started, !sleeping else { return }
        routeTask?.cancel()
        routeTask = Task { [weak self] in
            if debounce { try? await Task.sleep(for: .milliseconds(120)) }
            guard !Task.isCancelled else { return }
            let devices = await Task.detached { HAL.audioDevices() }.value
            guard !Task.isCancelled, let self else { return }
            self.updateBuiltInListeners(for: devices)
            let output = HAL.uint(HAL.system, kAudioHardwarePropertyDefaultOutputDevice)
            let activeDevice = devices.first { $0.id == output && $0.isHeadset }
            let active = activeDevice?.name
            let hadWiredHeadset = self.hasWiredHeadset
            self.audioNames = devices.filter(\.isBluetooth).map(\.name)
            self.wiredHeadsetName = (activeDevice?.isWiredHeadset == true ? activeDevice?.name : nil)
                ?? devices.first(where: \.isWiredHeadset)?.name
            self.headsetName = active ?? devices.first(where: \.isHeadset)?.name

            // On Macs whose 3.5mm jack exposes only an output device (TRS headphones
            // without a distinct 'emic' external microphone input), mark the built-in
            // microphone as the active jack's input fallback only while the built-in
            // headphone is active so preferHeadset does not jump to an idle Bluetooth mic.
            let builtInHeadsetActive = activeDevice?.isBuiltIn == true && activeDevice?.isWiredHeadset == true
            let distinctBuiltInHeadsetInput = devices.first { $0.hasInput && $0.isBuiltIn && $0.isHeadset }
            let fallbackBuiltInInput = builtInHeadsetActive && distinctBuiltInHeadsetInput == nil
                ? devices.first { $0.hasInput && $0.isBuiltIn && !$0.isHeadset }
                : nil

            let inputs = devices.filter(\.hasInput).map { device in
                AudioInputDeviceDescriptor(
                    id: device.id,
                    name: device.name,
                    isBuiltIn: device.isBuiltIn,
                    isHeadset: device.isHeadset || device.id == fallbackBuiltInInput?.id
                )
            }
            let activeOutputID: UInt32?
            if builtInHeadsetActive {
                activeOutputID = distinctBuiltInHeadsetInput?.id ?? fallbackBuiltInInput?.id
            } else {
                activeOutputID = activeDevice.flatMap { dev in
                    inputs.first(where: { $0.id == dev.id })?.id
                }
            }
            let current = HAL.uint(HAL.system, kAudioHardwarePropertyDefaultInputDevice)
            self.routeFailed = false
            if let target = self.routingMode.target(
                currentDefaultInputID: current,
                availableInputs: inputs,
                activeHeadsetOutput: active,
                activeHeadsetOutputID: activeOutputID
            ) {
                self.routeFailed = !HAL.setDefaultInput(target)
            }
            let actual = HAL.uint(HAL.system, kAudioHardwarePropertyDefaultInputDevice)
            self.inputName = inputs.first { $0.id == actual }?.name
            if hadWiredHeadset != self.hasWiredHeadset, self.preferences.isEnabled {
                self.configureEngine()
            }
        }
    }

    func stop() {
        guard started else { return }
        started = false
        stopRouting()
        permissionRequest?.cancel()
        permissionRequest = nil
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
        engine.shutdown()
    }

    /// Termination path (P2-5): stop accepting work, then *await* the
    /// engine teardown (bounded by the audio queue's own transition
    /// waits) so volume rollback / HAL release cannot be lost to a
    /// process-exit race. Even if `stop()` already ran, the engine
    /// queue is serial, so this waits for that earlier teardown too.
    func stopAndWait() async {
        if started {
            started = false
            stopRouting()
            permissionRequest?.cancel()
            permissionRequest = nil
            for (center, token) in observers { center.removeObserver(token) }
            observers.removeAll()
        }
        await engine.shutdownAndWait()
    }

    func set<Value: Equatable>(_ preference: WritableKeyPath<AirPodsHighStereoPreferences, Value>, to value: Value) {
        guard preferences[keyPath: preference] != value else { return }
        let wasEnabled = preferences.isEnabled
        let wantedMic = preferences.instantMicEnabled
        preferences[keyPath: preference] = value
        if let defaults { preferences.save(to: defaults) }
        if wantedMic != preferences.instantMicEnabled {
            updateMicrophonePermission(request: preferences.instantMicEnabled)
        }
        if !preferences.isEnabled && isSupported { snapshot = .init() }
        if wasEnabled || preferences.isEnabled { configureEngine() }
    }

    func refreshMicrophonePermission() {
        let previous = microphonePermission
        updateMicrophonePermission(request: false)
        if previous != microphonePermission, preferences.isEnabled { configureEngine() }
    }

    func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    private func configureEngine() {
        guard started, isSupported else { return }
        var effective = preferences
        if routingMode == .preferBuiltIn { effective.instantMicEnabled = false }
        engine.configure(effective, micAuthorized: microphonePermission == .authorized)
    }

    private func updateMicrophonePermission(request: Bool) {
        guard started, isSupported, routingMode != .preferBuiltIn, preferences.instantMicEnabled else {
            permissionRequest?.cancel()
            permissionRequest = nil
            microphonePermission = .inactive
            return
        }
        guard permissionRequest == nil else { return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            microphonePermission = .authorized
        case .notDetermined where request:
            // The SwiftPM executable can also be launched directly, outside DeckBar.app.
            guard let description = Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") as? String,
                  !description.isEmpty else {
                microphonePermission = .needsPermission
                return
            }
            microphonePermission = .requesting
            permissionRequest = Task { [weak self] in
                let granted = await AVCaptureDevice.requestAccess(for: .audio)
                guard !Task.isCancelled, let self else { return }
                self.permissionRequest = nil
                self.microphonePermission = granted ? .authorized : .needsPermission
                if self.preferences.isEnabled { self.configureEngine() }
            }
        default:
            microphonePermission = .needsPermission
        }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name,
                         perform: @escaping @MainActor (MacAirPodsHighStereoController) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self, self.started { perform(self) }
            }
        }
        observers.append((center, token))
    }
}
#endif
