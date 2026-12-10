#if os(macOS)
import AppKit
import AVFoundation
import DeckBarCore
import Observation

@MainActor
@Observable
final class MacAirPodsHighStereoController {
    enum MicrophonePermission: Equatable {
        case inactive, requesting, authorized, needsPermission
    }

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
        guard isSupported, defaults != nil, !started else { return }
        started = true
        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.willSleepNotification) { $0.engine.setSleeping(true) }
        observe(workspace, NSWorkspace.didWakeNotification) { $0.engine.setSleeping(false) }
        let distributed = DistributedNotificationCenter.default()
        observe(distributed, Notification.Name("com.apple.screenIsLocked")) { $0.engine.setScreenLocked(true) }
        observe(distributed, Notification.Name("com.apple.screenIsUnlocked")) { $0.engine.setScreenLocked(false) }
        observe(.default, NSApplication.didBecomeActiveNotification) { $0.refreshMicrophonePermission() }
        refreshMicrophonePermission()
        if preferences.isEnabled { configureEngine() }
    }

    func stop() {
        guard started else { return }
        started = false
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
        guard started else { return }
        engine.configure(preferences, micAuthorized: microphonePermission == .authorized)
    }

    private func updateMicrophonePermission(request: Bool) {
        guard started, preferences.instantMicEnabled else {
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
