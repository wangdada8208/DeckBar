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
    private(set) var audioNames: [String] = []
    private(set) var routeFailed = false
    @ObservationIgnored private var sleeping = false
    @ObservationIgnored private var routeTask: Task<Void, Never>?
    @ObservationIgnored private var routeListeners: [AirPodsAudioListener] = []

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
        routeTask?.cancel()
        routeTask = nil
    }

    func refreshRouting(debounce: Bool = false) {
        guard started, !sleeping else { return }
        routeTask?.cancel()
        routeTask = Task { [weak self] in
            if debounce { try? await Task.sleep(for: .milliseconds(120)) }
            guard !Task.isCancelled else { return }
            let devices = await Task.detached { HAL.audioDevices() }.value
            guard !Task.isCancelled, let self else { return }
            let output = HAL.uint(HAL.system, kAudioHardwarePropertyDefaultOutputDevice)
            let active = devices.first { $0.id == output && $0.isHeadset }?.name
            self.audioNames = devices.filter(\.isBluetooth).map(\.name)
            self.headsetName = active ?? devices.first(where: \.isHeadset)?.name
            let inputs = devices.filter(\.hasInput).map {
                AudioInputDeviceDescriptor(id: $0.id, name: $0.name,
                                           isBuiltIn: $0.transport == kAudioDeviceTransportTypeBuiltIn,
                                           isBluetoothHeadset: $0.isHeadset)
            }
            let current = HAL.uint(HAL.system, kAudioHardwarePropertyDefaultInputDevice)
            self.routeFailed = false
            if let target = self.routingMode.target(currentDefaultInputID: current, availableInputs: inputs,
                                                    activeBluetoothOutput: active) {
                self.routeFailed = !HAL.setDefaultInput(target)
            }
            let actual = HAL.uint(HAL.system, kAudioHardwarePropertyDefaultInputDevice)
            self.inputName = inputs.first { $0.id == actual }?.name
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
