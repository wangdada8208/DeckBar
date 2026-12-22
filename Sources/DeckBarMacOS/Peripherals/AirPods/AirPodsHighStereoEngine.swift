#if os(macOS)
import AudioToolbox
import CoreAudio
import CoreGraphics
import DeckBarCore
import Foundation

struct AirPodsHighStereoSnapshot: Equatable, Sendable {
    struct Device: Equatable, Identifiable, Sendable {
        let id: String
        let name: String
        let sampleRate: String?
    }

    var state: AirPodsHighStereoState = .off
    var devices: [Device] = []
    var selectedUID: String?
    var micWarmupFailed = false
}

// The HAL, listeners, IOProc and all mutable state below belong to the same serial queue.
final class AirPodsHighStereoEngine: @unchecked Sendable {
    private typealias HAL = AirPodsAudioHardware

    private struct Session {
        let output: AudioDeviceID
        let input: AudioDeviceID?
        let savedVolume: AirPodsStereoVolume?
        let requestedAt: TimeInterval
        var enteredAt: TimeInterval?
        var keeperAttempted = false
        /// Latest volume observed during the session (user adjustments
        /// included). This is the restore target on release.
        var lastObservedVolume: AirPodsStereoVolume?
        /// Whether the one-shot post-engage volume correction has run.
        var volumeRestoreApplied = false
    }

    private let queue = DispatchQueue(label: "com.wangdada8208.deckbar.airpods", qos: .userInitiated)
    private let onChange: @Sendable (AirPodsHighStereoSnapshot) -> Void
    private var preferences = AirPodsHighStereoPreferences()
    private var micAuthorized = false
    private var sleeping = false
    private var screenLocked = false
    private var wakeUntil: TimeInterval?
    private var manualStartNeeded = false
    private var lastConnectedUID: String?
    private var idleSince: TimeInterval?
    private var session: Session?
    private var pendingFormatReleases: Set<AudioDeviceID> = []
    private var transitionFailed = false
    private var triedRecovery = false
    private var keeper = AirPodsInputKeeper()
    private var snapshot = AirPodsHighStereoSnapshot()
    private var systemListeners: [AirPodsAudioListener] = []
    private var deviceListeners: [AirPodsAudioListener] = []
    private var volumeListeners: [AirPodsAudioListener] = []
    private var observedOutput: AudioDeviceID?
    private var observedInput: AudioDeviceID?
    private var scheduledRefresh: DispatchWorkItem?
    private var eventPending = false

    init(onChange: @escaping @Sendable (AirPodsHighStereoSnapshot) -> Void) {
        self.onChange = onChange
    }

    func configure(_ value: AirPodsHighStereoPreferences, micAuthorized: Bool) {
        // Always async: apply() can reach release(), whose waits would
        // otherwise freeze the calling (main) thread for ~1s via queue.sync.
        // The serial queue preserves ordering of rapid toggles.
        queue.async { self.apply(value, micAuthorized: micAuthorized) }
    }

    func setSleeping(_ value: Bool) {
        // Async even for sleep: the sync form ran release()'s sleeps on the
        // main thread inside the will-sleep notification. The release still
        // runs on the audio queue before any wake-side work (serial order);
        // if the system suspends first, pendingFormatReleases/retry on the
        // next refresh finishes the cleanup.
        queue.async {
            self.sleeping = value
            if !value {
                self.wakeUntil = self.preferences.pauseOnSleep ? ProcessInfo.processInfo.systemUptime + 1.5 : nil
            }
            self.refresh()
        }
    }

    func setScreenLocked(_ value: Bool) {
        queue.async {
            self.screenLocked = value
            self.refresh()
        }
    }

    func shutdown() {
        // Async teardown: blocking the main thread on queue.sync while
        // release() waits out profile transitions froze app exit. Teardown
        // still runs on the audio queue; unresolved format releases are
        // retried on the next refresh after a restart of the engine.
        queue.async {
            self.preferences.isEnabled = false
            self.tearDown()
        }
    }

    /// P2-5: bounded-awaitable teardown for app termination. The serial
    /// queue guarantees this block runs after any previously enqueued
    /// fire-and-forget `shutdown()`, so awaiting it also awaits that
    /// teardown (volume rollback + HAL format release) instead of racing
    /// process exit. Safe to call when nothing was ever started.
    func shutdownAndWait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                self.preferences.isEnabled = false
                self.tearDown()
                continuation.resume()
            }
        }
    }

    private func apply(_ value: AirPodsHighStereoPreferences, micAuthorized: Bool) {
        if preferences.isEnabled != value.isEnabled || preferences.selectedHeadsetUID != value.selectedHeadsetUID {
            manualStartNeeded = false
            lastConnectedUID = nil
            idleSince = nil
            transitionFailed = false
            triedRecovery = false
        }
        if preferences.instantMicEnabled != value.instantMicEnabled || self.micAuthorized != micAuthorized {
            session?.keeperAttempted = false
        }
        preferences = value
        self.micAuthorized = micAuthorized
        guard value.isEnabled else {
            tearDown()
            publish(.init())
            return
        }
        if systemListeners.isEmpty {
            systemListeners = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice]
                .compactMap { listen(HAL.system, $0) }
        }
        refresh()
    }

    private func refresh() {
        scheduledRefresh?.cancel()
        scheduledRefresh = nil
        guard preferences.isEnabled else { return }
        retryPendingFormatReleases()

        if sleeping {
            release()
            observe(nil)
            publish(.init(state: preferences.pauseOnSleep ? .pausedForSleep : .preparing))
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        let devices = HAL.discover()
        let selected = devices.first { $0.uid == preferences.selectedHeadsetUID } ?? devices.first
        observe(selected)

        if selected == nil || (lastConnectedUID.map { previous in !devices.contains { $0.uid == previous } } ?? false) {
            manualStartNeeded = true
        }
        if lastConnectedUID != selected?.uid {
            idleSince = nil
            transitionFailed = false
            triedRecovery = false
        }
        lastConnectedUID = selected?.uid
        if session?.output != selected?.output || session?.input != selected?.input {
            release()
        }

        var next = AirPodsHighStereoSnapshot(
            devices: devices.map {
                .init(id: $0.uid, name: $0.name, sampleRate: AirPodsHighStereoState.sampleRateLabel($0.rate))
            },
            selectedUID: selected?.uid
        )
        let wantsKeeper = preferences.instantMicEnabled && micAuthorized
        if !wantsKeeper || selected?.profile != HAL.handsFree
            || (selected?.rate ?? 0) < AirPodsHighStereoPolicy.highStereoMinSampleRate
        {
            keeper.stop()
        }

        // Normalize before arithmetic: a stray huge value would trap on `* 60`.
        let idleMinutes = AirPodsHighStereoPreferences.normalizedIdleMinutes(preferences.idlePauseMinutes)
        let idleSeconds = selected != nil && idleMinutes > 0 ? Self.userIdleSeconds() : 0
        let decision = AirPodsHighStereoPolicy.evaluate(
            preferences: preferences, headset: selected?.policyInput,
            bluetoothHIDNames: selected?.supportsHighStereo == true && selected?.formatAllowed == false
                ? HAL.hidNames() : [],
            reconnectRequiresManualStart: manualStartNeeded, isScreenLocked: screenLocked,
            idleSeconds: idleSeconds, requestedHighStereo: session != nil, micReady: keeper.isHolding
        )
        next.state = decision.state
        var delay: TimeInterval?
        if selected != nil, idleMinutes > 0, !screenLocked || !preferences.pauseOnScreenLock {
            let remaining = Double(idleMinutes * 60) - idleSeconds
            delay = remaining > 0 ? min(remaining, 15) : 15
        }

        switch decision.action {
        case .release:
            idleSince = nil
            release()
            if case .blockedByBluetoothHID = decision.state {
                transitionFailed = false
                triedRecovery = false
                delay = 2
            } else if decision.state == .pausedForIdle {
                delay = 2
            }
        case .engage:
            if transitionFailed {
                next.state = .transitionFailed
            } else if let selected {
                let start = max(idleSince ?? now, wakeUntil ?? 0)
                idleSince = idleSince ?? now
                if now - start < 0.12 {
                    delay = min(delay ?? .infinity, start + 0.12 - now)
                } else if engage(selected, at: now) {
                    delay = 0.05
                } else if HAL.running(selected.output) {
                    idleSince = nil
                    next.state = .waitingForPlayback
                    delay = 0.3
                } else {
                    next.state = .transitionFailed
                    transitionFailed = true
                }
            }
        case .wait:
            idleSince = nil
            if let selected, let pending = session {
                if selected.profile == HAL.handsFree {
                    updateVolume(selected, at: now)
                    if selected.rate >= AirPodsHighStereoPolicy.highStereoMinSampleRate {
                        let elapsed = now - (session?.enteredAt ?? now)
                        if wantsKeeper, let input = selected.input, !keeper.isHolding,
                            session?.keeperAttempted == false
                        {
                            if elapsed >= 0.06 {
                                session?.keeperAttempted = true
                                _ = keeper.start(on: input)
                            } else {
                                delay = 0.06 - elapsed
                            }
                        }
                        next.state = .highStereo(micReady: keeper.isHolding)
                        next.micWarmupFailed =
                            wantsKeeper
                            && (selected.input == nil || (session?.keeperAttempted == true && !keeper.isHolding))

                    } else {
                        let settled = now - (session?.enteredAt ?? now) >= 0.4
                        let inputBusy = selected.input.map(HAL.running) ?? false
                        if settled, !selected.isPlaying, !inputBusy, !triedRecovery,
                            next.state == .lowStereo || next.state == .mono
                        {
                            triedRecovery = true
                            release()
                            delay = 0.12
                        } else if !settled {
                            delay = 0.15
                        } else {
                            // e.g. rate reads 0 during a transition: keep
                            // polling instead of hanging until the next event.
                            delay = min(delay ?? .infinity, 0.3)
                        }
                    }
                } else if now - pending.requestedAt < 1.5 {
                    delay = 0.05
                } else {
                    release()
                    transitionFailed = true
                    next.state = .transitionFailed
                }
            } else if decision.state == .waitingForPlayback {
                transitionFailed = false
                delay = min(delay ?? .infinity, 0.3)
            }
        }
        publish(next)
        // No scheduling while the feature is disabled or no compatible headset is connected.
        if selected != nil, let delay {
            let item = DispatchWorkItem { [weak self] in self?.refresh() }
            scheduledRefresh = item
            queue.asyncAfter(deadline: .now() + max(0.02, delay), execute: item)
        }
    }

    private func engage(_ headset: HAL.Headset, at now: TimeInterval) -> Bool {
        guard !pendingFormatReleases.contains(headset.output) else { return false }
        guard HAL.alive(headset.output), HAL.uint(headset.output, HAL.allowed) != 0,
            HAL.uint(headset.output, HAL.profile) == HAL.a2dp
        else { return false }
        let savedVolume = HAL.volume(headset.output)
        // Recheck playback on the audio queue immediately before writing btfo.
        guard !HAL.running(headset.output), HAL.setHighStereo(headset.output, enabled: true) else { return false }
        session = Session(output: headset.output, input: headset.input, savedVolume: savedVolume, requestedAt: now)
        // Per-channel scalar listeners (1/2) plus the virtual main volume.
        // The scalar main element (0) duplicates 1/2 on most HAL devices.
        volumeListeners =
            (1...2).compactMap { channel in
                listen(
                    headset.output, kAudioDevicePropertyVolumeScalar,
                    scope: kAudioDevicePropertyScopeOutput, element: UInt32(channel))
            }
            + [
                listen(
                    headset.output, kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                    scope: kAudioDevicePropertyScopeOutput, element: 0)
            ].compactMap { $0 }
        return true
    }

    private func updateVolume(_ headset: HAL.Headset, at now: TimeInterval) {
        guard let current = session else { return }
        if current.enteredAt == nil { session?.enteredAt = now }
        guard let observed = HAL.volume(headset.output) else { return }
        session?.lastObservedVolume = observed
        // One-shot correction for profile-switch residue: only the first
        // hands-free observation may rewrite the saved (pre-engage) volume.
        // Later changes are the user's and are tracked, never rolled back.
        // Listeners stay installed for the whole session so release() can
        // restore the user's last volume instead of a stale snapshot.
        guard !current.volumeRestoreApplied else { return }
        session?.volumeRestoreApplied = true
        if let saved = current.savedVolume,
            abs(observed.left - saved.left) > 0.01 || abs(observed.right - saved.right) > 0.01
        {
            HAL.setVolume(saved, on: headset.output, expecting: HAL.handsFree)
            session?.lastObservedVolume = saved
        }
    }

    private func release() {
        let current = session
        session = nil
        volumeListeners.removeAll()
        let wasHolding = keeper.isHolding
        keeper.stop()
        guard let current, HAL.alive(current.output) else { return }

        if wasHolding, let input = current.input {
            wait(upTo: 0.3) { !HAL.running(input) }
            Thread.sleep(forTimeInterval: 0.06)
        }
        let recorded = current.savedVolume
        // Restore the user's last observed volume (tracked for the whole
        // session); fall back to the pre-engage snapshot only when hands-free
        // was never reached. This preserves adjustments made at any point
        // in the session, including right before a disconnect.
        let target: AirPodsStereoVolume? = current.lastObservedVolume ?? recorded

        if target != nil, HAL.running(current.output),
            HAL.uint(current.output, HAL.profile) == HAL.handsFree,
            let level = HAL.volume(current.output)
        {
            for step in [Float(0.75), 0.5, 0.25, 0] {
                HAL.setVolume(
                    .init(left: level.left * step, right: level.right * step),
                    on: current.output, expecting: HAL.handsFree)
                if step > 0 { Thread.sleep(forTimeInterval: 0.015) }
            }
        }
        if !HAL.setHighStereo(current.output, enabled: false) {
            pendingFormatReleases.insert(current.output)
            NSLog("DeckBar could not clear High Stereo on audio device %u. Retrying cleanup.", current.output)
            retryPendingFormatReleases()
        }
        wait(upTo: 0.6) {
            !HAL.alive(current.output) || HAL.uint(current.output, HAL.profile) == HAL.a2dp
        }
        if let target, let profile = HAL.uint(current.output, HAL.profile) {
            HAL.setVolume(target, on: current.output, expecting: profile)
        }
    }

    private func retryPendingFormatReleases() {
        for output in pendingFormatReleases {
            if !HAL.alive(output) || HAL.setHighStereo(output, enabled: false) {
                pendingFormatReleases.remove(output)
            }
        }
    }

    private func wait(upTo interval: TimeInterval, until condition: () -> Bool) {
        let end = ProcessInfo.processInfo.systemUptime + interval
        while !condition(), ProcessInfo.processInfo.systemUptime < end {
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    private func observe(_ headset: HAL.Headset?) {
        guard observedOutput != headset?.output || observedInput != headset?.input else { return }
        deviceListeners.removeAll()
        observedOutput = headset?.output
        observedInput = headset?.input
        guard let headset else { return }
        let selectors = [
            HAL.profile, HAL.allowed, kAudioDevicePropertyNominalSampleRate,
            kAudioDevicePropertyDeviceIsAlive, kAudioDevicePropertyDeviceIsRunningSomewhere
        ]
        deviceListeners = selectors.compactMap { listen(headset.output, $0) }
        if let input = headset.input, input != headset.output {
            deviceListeners += [kAudioDevicePropertyDeviceIsAlive, kAudioDevicePropertyDeviceIsRunningSomewhere]
                .compactMap { listen(input, $0) }
        }
    }

    private func listen(
        _ device: AudioDeviceID, _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AirPodsAudioListener? {
        AirPodsAudioListener(
            device: device, property: HAL.address(selector, scope: scope, element: element),
            queue: queue
        ) { [weak self] in
            // Some realtime HAL properties can invoke their block synchronously on an IO thread.
            self?.queue.async { [weak self] in self?.deviceChanged() }
        }
    }

    private func deviceChanged() {
        guard preferences.isEnabled, !eventPending else { return }
        eventPending = true
        queue.async { [weak self] in
            guard let self else { return }
            self.eventPending = false
            self.refresh()
        }
    }

    private func tearDown() {
        scheduledRefresh?.cancel()
        scheduledRefresh = nil
        systemListeners.removeAll()
        observe(nil)
        release()
        retryPendingFormatReleases()
        if !pendingFormatReleases.isEmpty {
            NSLog("DeckBar stopped with unresolved AirPods HAL cleanup: %@", String(describing: pendingFormatReleases))
        }
        wakeUntil = nil
    }

    private func publish(_ next: AirPodsHighStereoSnapshot) {
        guard snapshot != next else { return }
        snapshot = next
        onChange(next)
    }

    private static func userIdleSeconds() -> TimeInterval {
        let events: [CGEventType] = [
            .keyDown, .mouseMoved, .leftMouseDown, .rightMouseDown, .scrollWheel, .flagsChanged
        ]
        return events.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 0
    }
}
#endif
