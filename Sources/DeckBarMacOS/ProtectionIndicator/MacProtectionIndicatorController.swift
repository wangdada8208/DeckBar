#if os(macOS)
import AppKit
import CoreFoundation
import CoreGraphics
import CoreServices
import Darwin
import DeckBarCore
import Foundation
import Observation
import notify
import os

private final class OnlyTargetPanelDelegate: NSObject, NSOpenSavePanelDelegate {
    let targetPath: String

    init(targetPath: String) {
        self.targetPath = targetPath
    }

    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        let candidate = url.standardizedFileURL.path
        if candidate == targetPath { return true }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            return false
        }
        return targetPath.hasPrefix(candidate.hasSuffix("/") ? candidate : candidate + "/")
    }
}

private final class ScopedBookmarkGrant: @unchecked Sendable {
    let url: URL
    private let bookmarkKey: String
    private let defaults: UserDefaults?
    private let lock = OSAllocatedUnfairLock<URL?>(initialState: nil)

    var isActive: Bool {
        lock.withLock { $0 != nil }
    }

    init(url: URL, bookmarkKey: String, defaults: UserDefaults?) {
        self.url = url.standardizedFileURL
        self.bookmarkKey = bookmarkKey
        self.defaults = defaults
    }

    deinit {
        stop()
    }

    func restoreIfAvailable() {
        guard let defaults, let data = defaults.data(forKey: bookmarkKey) else { return }
        do {
            try activate(data)
        } catch {
            defaults.removeObject(forKey: bookmarkKey)
        }
    }

    func authorize(_ pickedURL: URL) throws {
        guard matches(pickedURL) else {
            throw ProtectionIndicatorError.controlCenterAccessDenied
        }
        let data = try pickedURL.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        try activate(data)
    }

    func stop() {
        let previous = lock.withLock { current -> URL? in
            defer { current = nil }
            return current
        }
        previous?.stopAccessingSecurityScopedResource()
    }

    private func matches(_ candidate: URL) -> Bool {
        candidate.isFileURL && candidate.standardizedFileURL.path == url.path
    }

    private func activate(_ data: Data) throws {
        var stale = false
        let resolved = try URL(
            resolvingBookmarkData: data,
            options: [.withSecurityScope, .withoutUI],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        )
        guard matches(resolved), resolved.startAccessingSecurityScopedResource() else {
            throw ProtectionIndicatorError.controlCenterAccessDenied
        }
        do {
            let currentData: Data
            if stale {
                currentData = try resolved.bookmarkData(
                    options: .withSecurityScope,
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
            } else {
                currentData = data
            }
            if let defaults, defaults.data(forKey: bookmarkKey) != currentData {
                defaults.set(currentData, forKey: bookmarkKey)
            }
            let previous = lock.withLock { current -> URL? in
                defer { current = resolved }
                return current
            }
            previous?.stopAccessingSecurityScopedResource()
        } catch {
            resolved.stopAccessingSecurityScopedResource()
            throw error
        }
    }
}

private final class PreferencesFileWatcher: @unchecked Sendable {
    private let preferencesDirectory: String
    private let targetFilePath: String
    private let lock = NSLock()
    private var stream: FSEventStreamRef?
    private var handler: (() -> Void)?

    init(fileURL: URL) {
        let directory = fileURL.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        preferencesDirectory = directory.path
        targetFilePath = directory.appendingPathComponent(fileURL.lastPathComponent).path
    }

    deinit {
        stop()
    }

    func start(handler: @escaping () -> Void) {
        stop()
        self.handler = handler
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, numEvents, eventPaths, _, _ in
            guard let info, numEvents > 0 else { return }
            let watcher = Unmanaged<PreferencesFileWatcher>.fromOpaque(info).takeUnretainedValue()
            let paths = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as? [String] ?? []
            let matched = paths.contains { path in
                URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
                    == watcher.targetFilePath
            }
            if matched {
                watcher.handler?()
            }
        }
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
                | kFSEventStreamCreateFlagUseCFTypes
        )
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            [preferencesDirectory] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.05,
            flags
        ) else {
            return
        }
        FSEventStreamSetDispatchQueue(stream, .main)
        if FSEventStreamStart(stream) {
            lock.lock()
            self.stream = stream
            lock.unlock()
        } else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }

    func stop() {
        lock.lock()
        handler = nil
        let existing = stream
        stream = nil
        lock.unlock()
        guard let existing else { return }
        FSEventStreamStop(existing)
        FSEventStreamInvalidate(existing)
        FSEventStreamRelease(existing)
    }
}

private enum ControlCenterProbeResult {
    case granted
    case denied
    case missing
    case unavailable
}

private enum VisibilityHostScope: CaseIterable {
    case current
    case any

    var cfHost: CFString {
        self == .current ? kCFPreferencesCurrentHost : kCFPreferencesAnyHost
    }
}

private final class ProtectionIndicatorSystemBridge: @unchecked Sendable {
    private typealias GetHiddenFn = @convention(c) (CFString) -> Bool
    private typealias SetHiddenFn = @convention(c) (CFString, Bool) -> Bool

    private static let probeKey = "DeckBarProtectionIndicatorAccessProbe"
    private static let hiddenClientsChanged = ProtectionIndicatorConstants.hiddenClientsChangedNotification
    private static let cycleSettleSeconds: TimeInterval = 0.04
    private static let writeVerifyDelaysMs = [0, 50, 100, 200, 400, 800, 1000]

    private let libHandle: UnsafeMutableRawPointer?
    private let getHiddenFn: GetHiddenFn?
    private let setHiddenFn: SetHiddenFn?
    private let probeCache = OSAllocatedUnfairLock<(writable: Bool, checkedAt: Date)?>(initialState: nil)

    let controlCenterDirURL: URL
    let controlCenterDomainPath: String
    let controlCenterPlistPath: String
    let universalAccessPlistURL: URL
    let controlCenterGrant: ScopedBookmarkGrant
    let universalAccessGrant: ScopedBookmarkGrant

    var isPrivateAPIAvailable: Bool {
        setHiddenFn != nil
    }

    init(defaults: UserDefaults?) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        controlCenterDirURL = home
            .appendingPathComponent(ProtectionIndicatorConstants.controlCenterRelativePreferencesDir, isDirectory: true)
            .standardizedFileURL
        controlCenterDomainPath = controlCenterDirURL
            .appendingPathComponent(ProtectionIndicatorConstants.controlCenterDomainName)
            .path
        controlCenterPlistPath = controlCenterDirURL
            .appendingPathComponent(ProtectionIndicatorConstants.controlCenterPlistFileName)
            .path
        universalAccessPlistURL = home
            .appendingPathComponent(ProtectionIndicatorConstants.universalAccessRelativePlistPath, isDirectory: false)
            .standardizedFileURL
        controlCenterGrant = ScopedBookmarkGrant(
            url: controlCenterDirURL,
            bookmarkKey: "protectionIndicator.bookmark.controlCenter",
            defaults: defaults
        )
        universalAccessGrant = ScopedBookmarkGrant(
            url: universalAccessPlistURL,
            bookmarkKey: "protectionIndicator.bookmark.universalAccess",
            defaults: defaults
        )
        let handle = PrivateFramework.openOnce([ProtectionIndicatorConstants.liveAccessibilityDylibPath])
        libHandle = handle
        getHiddenFn = PrivateFramework.symbol(ProtectionIndicatorConstants.getLiveActivityHiddenSymbol, from: handle)
        setHiddenFn = PrivateFramework.symbol(ProtectionIndicatorConstants.setLiveActivityHiddenSymbol, from: handle)
    }

    func restoreBookmarks() {
        controlCenterGrant.restoreIfAvailable()
        universalAccessGrant.restoreIfAvailable()
    }

    func forgetProbeCache() {
        probeCache.withLock { $0 = nil }
    }

    func probeControlCenterAccess() -> ControlCenterProbeResult {
        let fd = open(controlCenterPlistPath, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        if fd >= 0 {
            close(fd)
            return .granted
        }
        switch errno {
        case EPERM, EACCES: return .denied
        case ENOENT: return .missing
        default: return .unavailable
        }
    }

    func isControlCenterAuthorized() -> Bool {
        probeControlCenterAccess() == .granted
    }

    func isUniversalAccessAuthorized(allowProbe: Bool = false, maxAge: TimeInterval = 30) -> Bool {
        if universalAccessGrant.isActive {
            return true
        }
        guard allowProbe else { return false }
        if let cached = probeCache.withLock({ $0 }), Date().timeIntervalSince(cached.checkedAt) < maxAge {
            return cached.writable
        }
        let writable = runCommand("/usr/bin/defaults", arguments: [
            "write", ProtectionIndicatorConstants.universalAccessDomainName, Self.probeKey, "-bool", "true"
        ]) != nil
        if writable {
            _ = runCommand("/usr/bin/defaults", arguments: [
                "delete", ProtectionIndicatorConstants.universalAccessDomainName, Self.probeKey
            ])
        }
        probeCache.withLock { $0 = (writable, Date()) }
        return writable
    }

    func readTrackedApplications() throws -> TrackedApplicationsTable {
        switch probeControlCenterAccess() {
        case .granted: break
        case .denied: throw ProtectionIndicatorError.controlCenterAccessDenied
        case .missing: throw ProtectionIndicatorError.controlCenterMissing
        case .unavailable: throw ProtectionIndicatorError.controlCenterReadFailed
        }
        let domain = controlCenterDomainPath as CFString
        CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard let raw = CFPreferencesCopyValue(
            ProtectionIndicatorConstants.trackedApplicationsKey as CFString,
            domain,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        ) as? Data else {
            throw ProtectionIndicatorError.controlCenterReadFailed
        }
        return try TrackedApplicationsTable(data: raw)
    }

    func writeTrackedApplications(_ table: TrackedApplicationsTable) throws {
        let domain = controlCenterDomainPath as CFString
        CFPreferencesSetValue(
            ProtectionIndicatorConstants.trackedApplicationsKey as CFString,
            table.data as CFData,
            domain,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        guard CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else {
            throw ProtectionIndicatorError.controlCenterWriteFailed
        }
    }

    func readVisibility(scope: VisibilityHostScope) throws -> Bool? {
        let agentDomain = ProtectionIndicatorConstants.agentBundleID as CFString
        guard CFPreferencesSynchronize(agentDomain, kCFPreferencesCurrentUser, scope.cfHost) else {
            throw ProtectionIndicatorError.controlCenterReadFailed
        }
        guard let value = CFPreferencesCopyValue(
            ProtectionIndicatorConstants.statusItemVisibilityKey as CFString,
            agentDomain,
            kCFPreferencesCurrentUser,
            scope.cfHost
        ) else {
            return nil
        }
        guard let flag = TrackedApplicationsTable.strictBool(value) else {
            throw ProtectionIndicatorError.visibilityFormatUnexpected
        }
        return flag
    }

    func writeVisibility(_ value: Bool?, scope: VisibilityHostScope) throws {
        let agentDomain = ProtectionIndicatorConstants.agentBundleID as CFString
        CFPreferencesSetValue(
            ProtectionIndicatorConstants.statusItemVisibilityKey as CFString,
            value.map { NSNumber(value: $0) },
            agentDomain,
            kCFPreferencesCurrentUser,
            scope.cfHost
        )
        guard try readVisibility(scope: scope) == value else {
            throw ProtectionIndicatorError.verificationFailed
        }
    }

    /// Reads `com.apple.universalaccess` via a fresh `defaults export` process so we observe
    /// cfprefsd's actually persisted state rather than this process's stale cache.
    func readUniversalAccessDomain() throws -> [String: Any] {
        guard let data = runCommand("/usr/bin/defaults", arguments: [
            "export", ProtectionIndicatorConstants.universalAccessDomainName, "-"
        ]) else {
            throw ProtectionIndicatorError.universalAccessReadFailed
        }
        guard let dict = (try? PropertyListSerialization.propertyList(
            from: data,
            options: [],
            format: nil
        )) as? [String: Any] else {
            throw ProtectionIndicatorError.malformedLiveActivityFormat
        }
        return dict
    }

    func applyLiveActivityChanges(_ clientIDs: [String], hidden: Bool) throws {
        guard let setHiddenFn else {
            throw ProtectionIndicatorError.privateAPIUnavailable
        }
        for id in clientIDs {
            _ = setHiddenFn(id as CFString, hidden)
        }
        let targetSet = Set(clientIDs)
        for delayMs in Self.writeVerifyDelaysMs {
            if delayMs > 0 {
                Thread.sleep(forTimeInterval: Double(delayMs) / 1000.0)
            }
            let persisted = try LiveActivityClientsCodec.extractHiddenClients(
                fromUniversalAccessDict: readUniversalAccessDomain()
            )
            let matched = persisted.intersection(targetSet)
            let converged = hidden ? (matched == targetSet) : matched.isEmpty
            if converged {
                notify_post(Self.hiddenClientsChanged)
                return
            }
        }
        throw ProtectionIndicatorError.universalAccessVerificationFailed
    }

    func hideMenuBarIcon(
        config: inout ProtectionIndicatorConfig,
        requiresRecreationSignal: Bool
    ) throws -> Bool {
        let table = try readTrackedApplications()
        let currentVisible = try readVisibility(scope: .current)
        let anyVisible = try readVisibility(scope: .any)

        if requiresRecreationSignal && anyVisible != true {
            return false
        }

        // Capture original Control Center state once before first modification.
        if config.originalTrackedEntryData == nil {
            config.originalTrackedEntryData = try table.captureTargetSnapshot()
        }
        if config.originalVisibilityCurrentHost == .unset {
            config.originalVisibilityCurrentHost = currentVisible.map(VisibilitySnapshot.value) ?? .absent
        }
        if config.originalVisibilityAnyHost == .unset {
            config.originalVisibilityAnyHost = anyVisible.map(VisibilitySnapshot.value) ?? .absent
        }

        if currentVisible != false {
            try writeVisibility(false, scope: .current)
        }
        // Consume AppKit's autosave signal before cycling the allowlist so we don't loop.
        if anyVisible == true {
            try writeVisibility(false, scope: .any)
        }

        if table.allowed != true {
            // Nudge true -> settle -> re-read -> false so MenuBarAgent tears down the status item.
            try writeTrackedApplications(try table.settingAllowed(true))
            do {
                Thread.sleep(forTimeInterval: Self.cycleSettleSeconds)
                let latest = try readTrackedApplications()
                try writeTrackedApplications(try latest.settingAllowed(false))
            } catch {
                if let latest = try? readTrackedApplications(),
                   let off = try? latest.settingAllowed(false) {
                    try? writeTrackedApplications(off)
                }
                throw error
            }
        } else {
            try writeTrackedApplications(try table.settingAllowed(false))
        }

        guard try readTrackedApplications().allowed == false else {
            throw ProtectionIndicatorError.verificationFailed
        }
        return true
    }

    func restoreMenuBarIcon(config: inout ProtectionIndicatorConfig) throws {
        if let snapshotData = config.originalTrackedEntryData {
            let latest = try readTrackedApplications()
            let restored = try latest.restoring(from: snapshotData)
            try writeTrackedApplications(restored)
            config.originalTrackedEntryData = nil
        }

        if config.originalVisibilityCurrentHost != .unset {
            let targetValue: Bool?
            switch config.originalVisibilityCurrentHost {
            case .value(let flag): targetValue = flag
            case .absent, .unset: targetValue = nil
            }
            try writeVisibility(targetValue, scope: .current)
            config.originalVisibilityCurrentHost = .unset
        }

        if config.originalVisibilityAnyHost != .unset {
            let targetValue: Bool?
            switch config.originalVisibilityAnyHost {
            case .value(let flag): targetValue = flag
            case .absent, .unset: targetValue = nil
            }
            try writeVisibility(targetValue, scope: .any)
            config.originalVisibilityAnyHost = .unset
        }
    }

    private func runCommand(_ executablePath: String, arguments: [String]) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let output: Data
        do {
            output = try pipe.fileHandleForReading.readToEnd() ?? Data()
        } catch {
            process.waitUntilExit()
            return nil
        }
        process.waitUntilExit()
        return process.terminationStatus == 0 ? output : nil
    }

    static func isLockScreenVisible() -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
            as? [[String: Any]] else {
            return false
        }
        for window in list {
            guard let layer = window[kCGWindowLayer as String] as? Int, layer >= 1000,
                  let owner = window[kCGWindowOwnerName as String] as? String else {
                continue
            }
            if owner == "loginwindow" || owner == "ScreenSaverEngine" || owner == "LockScreen" {
                return true
            }
        }
        return false
    }

    static func isMenuBarAgentReady() -> Bool {
        NSRunningApplication.runningApplications(
            withBundleIdentifier: ProtectionIndicatorConstants.menuBarAgentBundleID
        ).contains(where: \.isFinishedLaunching)
    }
}

@MainActor @Observable
final class MacProtectionIndicatorController {
    private static let configDefaultsKey = "protectionIndicator.config.v1"
    private static let periodicIntervalSeconds: TimeInterval = 30
    private static let periodicLeewaySeconds: Int = 5

    private let defaults: UserDefaults?
    private let enablesLiveMonitoring: Bool
    private let bridge: ProtectionIndicatorSystemBridge
    private let workQueue = DispatchQueue(label: "com.deckbar.protectionIndicator", qos: .utility)

    private(set) var isSupported: Bool
    private(set) var config: ProtectionIndicatorConfig
    private(set) var status: ProtectionIndicatorStatus
    private(set) var statusDetail: String
    private(set) var controlCenterAuthorized = false
    private(set) var universalAccessAuthorized = false
    private(set) var isBusy = false
    private(set) var lastError: String?

    var isEnabled: Bool { config.isEnabled }

    @ObservationIgnored var onBeforePresentPanel: (() -> Void)?
    @ObservationIgnored var onAuthorizationSucceeded: (() -> Void)?
    @ObservationIgnored private var isPresentingPanel = false
    @ObservationIgnored private var stateMachine = ProtectionIndicatorStateMachine()
    @ObservationIgnored private var workspaceObservers: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private var runningAppsObservation: NSKeyValueObservation?
    @ObservationIgnored private var fileWatcher: PreferencesFileWatcher?
    @ObservationIgnored private var periodicTimer: DispatchSourceTimer?
    @ObservationIgnored private var observingDarwin = false
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var sessionToken: UInt64 = 0
    @ObservationIgnored private var justRestored = false

    init(defaults: UserDefaults? = .standard, enablesLiveMonitoring: Bool = false) {
        self.defaults = defaults
        self.enablesLiveMonitoring = enablesLiveMonitoring
        self.bridge = ProtectionIndicatorSystemBridge(defaults: defaults)

        let osVersion = ProcessInfo.processInfo.operatingSystemVersion
        let versionSupported = ProtectionIndicatorConstants.isSupportedOSVersion(
            major: osVersion.majorVersion,
            minor: osVersion.minorVersion
        )
        self.isSupported = versionSupported
        self.config = Self.loadConfig(from: defaults)
        if !versionSupported {
            self.status = .unsupported(reason: "需要 macOS 27.3 或更高版本。")
            self.statusDetail = "当前系统低于 macOS 27.3，无需隐藏保护覆盖图标。"
        } else {
            self.status = .needsAuthorization(controlCenterGranted: false, universalAccessGranted: false)
            self.statusDetail = "首次使用请先授权控制中心与通用辅助功能偏好文件。"
        }
    }

    func start() {
        guard enablesLiveMonitoring, !isRunning else { return }
        isRunning = true
        guard isSupported else { return }

        bridge.restoreBookmarks()
        refreshAuthorizationState(allowProbe: false)

        if config.isEnabled && isFullyAuthorized {
            startWatchers()
            scheduleHide(reason: .accessGranted)
        } else if !config.isEnabled && config.hasPendingRestore && isFullyAuthorized {
            // Finish any interrupted restore from a previous run.
            scheduleRestore()
        } else {
            updateDisplayedStatus()
        }
    }

    func stop() {
        isRunning = false
        sessionToken &+= 1
        stopWatchers()
    }

    func refreshStatus() {
        guard isSupported else { return }
        refreshAuthorizationState(allowProbe: false)
        updateDisplayedStatus()
    }

    func requestAuthorization() {
        guard isSupported, !isPresentingPanel else { return }
        justRestored = false
        lastError = nil

        let needsControlCenter = !bridge.isControlCenterAuthorized()
        let needsUniversalAccess = !bridge.isUniversalAccessAuthorized(allowProbe: false)

        guard needsControlCenter || needsUniversalAccess else {
            finalizeAuthorizationFlow()
            return
        }

        isPresentingPanel = true
        onBeforePresentPanel?()
        Task { @MainActor [weak self] in
            // Let the transient menu bar popover dismiss before entering the
            // nested AppKit modal loop so the NSOpenPanel stays frontmost.
            try? await Task.sleep(for: .milliseconds(120))
            guard let self else { return }
            defer { self.isPresentingPanel = false }
            self.presentAuthorizationPanels(
                needsControlCenter: needsControlCenter,
                needsUniversalAccess: needsUniversalAccess
            )
        }
    }

    private func presentAuthorizationPanels(needsControlCenter: Bool, needsUniversalAccess: Bool) {
        if needsControlCenter {
            // Touch the directory first so macOS can show the container access prompt.
            let fd = open(bridge.controlCenterDirURL.path, O_RDONLY)
            if fd >= 0 { close(fd) }
            guard let picked = presentPanel(forControlCenter: true) else {
                refreshAuthorizationState(allowProbe: false)
                updateDisplayedStatus()
                return
            }
            do {
                try bridge.controlCenterGrant.authorize(picked)
            } catch {
                lastError = "未选择正确的控制中心 Preferences 目录。"
                status = .error(message: lastError!)
                statusDetail = lastError!
                return
            }
        }

        if needsUniversalAccess {
            guard let picked = presentPanel(forControlCenter: false) else {
                refreshAuthorizationState(allowProbe: false)
                updateDisplayedStatus()
                return
            }
            do {
                try bridge.universalAccessGrant.authorize(picked)
            } catch {
                lastError = "未选择正确的 com.apple.universalaccess.plist 文件。"
                status = .error(message: lastError!)
                statusDetail = lastError!
                return
            }
        }

        finalizeAuthorizationFlow()
        if isFullyAuthorized {
            onAuthorizationSucceeded?()
        }
    }

    private func finalizeAuthorizationFlow() {
        bridge.forgetProbeCache()
        refreshAuthorizationState(allowProbe: true)
        stateMachine.resetBackoff()
        if config.isEnabled && isFullyAuthorized {
            startWatchers()
            scheduleHide(reason: .accessGranted)
        } else {
            updateDisplayedStatus()
        }
    }

    func setEnabled(_ enabled: Bool) {
        guard isSupported else { return }
        guard enabled != config.isEnabled else { return }
        lastError = nil
        justRestored = false
        sessionToken &+= 1
        stateMachine.resetBackoff()

        config.isEnabled = enabled
        saveConfig()

        if enabled {
            refreshAuthorizationState(allowProbe: false)
            guard isFullyAuthorized else {
                updateDisplayedStatus()
                return
            }
            startWatchers()
            scheduleHide(reason: .toggle)
        } else {
            stopWatchers()
            refreshAuthorizationState(allowProbe: false)
            if isFullyAuthorized || config.hasPendingRestore {
                scheduleRestore()
            } else {
                justRestored = true
                updateDisplayedStatus()
            }
        }
    }

    func reapplyNow() {
        guard isSupported, config.isEnabled else { return }
        refreshAuthorizationState(allowProbe: false)
        guard isFullyAuthorized else {
            updateDisplayedStatus()
            return
        }
        stateMachine.resetBackoff()
        lastError = nil
        scheduleHide(reason: .manual)
    }

    private var isFullyAuthorized: Bool {
        controlCenterAuthorized && universalAccessAuthorized
    }

    private func refreshAuthorizationState(allowProbe: Bool) {
        controlCenterAuthorized = bridge.isControlCenterAuthorized()
        universalAccessAuthorized = bridge.isUniversalAccessAuthorized(allowProbe: allowProbe)
    }

    private func updateDisplayedStatus() {
        guard isSupported else {
            status = .unsupported(reason: "需要 macOS 27.3 或更高版本。")
            statusDetail = "当前系统低于 macOS 27.3，无需隐藏保护覆盖图标。"
            return
        }
        if let lastError {
            status = .error(message: lastError)
            statusDetail = lastError
            return
        }
        if !isFullyAuthorized {
            status = .needsAuthorization(
                controlCenterGranted: controlCenterAuthorized,
                universalAccessGranted: universalAccessAuthorized
            )
            if !controlCenterAuthorized && !universalAccessAuthorized {
                statusDetail = "需要授权 Preferences 目录与 com.apple.universalaccess.plist。"
            } else if !controlCenterAuthorized {
                statusDetail = "还需授权控制中心 Preferences 目录。"
            } else {
                statusDetail = "还需授权 com.apple.universalaccess.plist。"
            }
            return
        }
        if config.isEnabled {
            status = .active
            statusDetail = bridge.isPrivateAPIAvailable
                ? "已隐藏实时活动药丸与常驻图标，系统唤醒后自动保持。"
                : "已隐藏常驻图标（当前系统无实时活动私有接口）。"
        } else if justRestored {
            status = .restored
            statusDetail = "已恢复系统默认显示。"
        } else {
            status = .ready
            statusDetail = "已授权，开启开关即可原生隐藏保护覆盖图标。"
        }
    }

    private func presentPanel(forControlCenter: Bool) -> URL? {
        let target = forControlCenter ? bridge.controlCenterDirURL : bridge.universalAccessPlistURL
        let delegate = OnlyTargetPanelDelegate(targetPath: target.path)
        let panel = NSOpenPanel()
        panel.delegate = delegate
        panel.canChooseFiles = !forControlCenter
        panel.canChooseDirectories = forControlCenter
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.showsHiddenFiles = true
        panel.directoryURL = target
        panel.level = .modalPanel
        panel.prompt = "授权"
        if forControlCenter {
            panel.title = "授权控制中心菜单栏偏好目录"
            panel.message = "点击“授权”确认此 Preferences 目录。DeckBar 仅读写 AXVisualSupportAgent 条目。"
        } else {
            panel.title = "授权实时活动偏好文件"
            panel.message = "选择 com.apple.universalaccess.plist 后点击“授权”，用于隐藏与恢复实时活动药丸。"
        }
        NSApp.activate()
        panel.orderFrontRegardless()
        let result = withExtendedLifetime(delegate) {
            panel.runModal()
        }
        guard result == .OK, let url = panel.url?.standardizedFileURL else {
            return nil
        }
        return url.path == target.path ? url : nil
    }

    // MARK: - Background Execution

    private func scheduleHide(reason: ProtectionIndicatorHideReason) {
        let now = ProcessInfo.processInfo.systemUptime
        let decision = stateMachine.decide(
            isEnabled: config.isEnabled && isFullyAuthorized,
            reason: reason,
            currentAllowed: nil,
            autosaveVisible: reason.requiresRecreationSignal ? true : nil,
            now: now
        )
        guard case .run = decision else { return }
        if reason.requiresRecreationSignal && ProtectionIndicatorSystemBridge.isLockScreenVisible() {
            return
        }

        stateMachine.beginApply()
        isBusy = true
        let token = sessionToken
        var workingConfig = config
        let bridge = self.bridge

        workQueue.async { [weak self] in
            var errorMessage: String?
            do {
                if bridge.isPrivateAPIAvailable {
                    let uaDict = try bridge.readUniversalAccessDomain()
                    let detected = try LiveActivityClientsCodec.extractClientIDs(fromUniversalAccessDict: uaDict)
                    let currentlyHidden = try LiveActivityClientsCodec.extractHiddenClients(fromUniversalAccessDict: uaDict)
                    let plan = LiveActivityClientsCodec.planHide(
                        detectedClients: detected,
                        currentlyHidden: currentlyHidden,
                        previouslyManaged: Set(workingConfig.managedLiveActivityClientIDs)
                    )
                    if !plan.isEmpty {
                        // Record ownership before writing so an interrupted run can always restore cleanly.
                        workingConfig.managedLiveActivityClientIDs = plan.updatedManagedClients
                        do {
                            try bridge.applyLiveActivityChanges(plan.clientsToChange, hidden: true)
                        } catch {
                            if let latestDict = try? bridge.readUniversalAccessDomain(),
                               let persisted = try? LiveActivityClientsCodec.extractHiddenClients(
                                   fromUniversalAccessDict: latestDict
                               ) {
                                workingConfig.managedLiveActivityClientIDs =
                                    LiveActivityClientsCodec.reconcileManagedClients(
                                        intendedManaged: Set(plan.updatedManagedClients),
                                        persistedHidden: persisted
                                    )
                            }
                            throw error
                        }
                    }
                }
                _ = try bridge.hideMenuBarIcon(
                    config: &workingConfig,
                    requiresRecreationSignal: reason.requiresRecreationSignal
                )
            } catch {
                errorMessage = error.localizedDescription
            }

            let updatedSnapshot = workingConfig
            let finalError = errorMessage
            let finishedAt = ProcessInfo.processInfo.systemUptime
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isBusy = false
                guard self.sessionToken == token else {
                    self.stateMachine.finishApplySuccess(now: finishedAt)
                    return
                }
                self.config = updatedSnapshot
                self.saveConfig()
                if let finalError {
                    self.stateMachine.finishApplyFailure(now: finishedAt)
                    self.lastError = finalError
                } else {
                    self.stateMachine.finishApplySuccess(now: finishedAt)
                    self.lastError = nil
                }
                self.updateDisplayedStatus()
            }
        }
    }

    private func scheduleRestore() {
        guard !isBusy else { return }
        isBusy = true
        let token = sessionToken
        var workingConfig = config
        if !workingConfig.managedLiveActivityClientIDs.isEmpty {
            workingConfig.needsRestoreLiveActivities = true
        }
        let bridge = self.bridge

        workQueue.async { [weak self] in
            var errorMessage: String?
            do {
                if !workingConfig.managedLiveActivityClientIDs.isEmpty && bridge.isPrivateAPIAvailable {
                    let uaDict = try bridge.readUniversalAccessDomain()
                    let currentlyHidden = try LiveActivityClientsCodec.extractHiddenClients(fromUniversalAccessDict: uaDict)
                    let plan = LiveActivityClientsCodec.planRestore(
                        currentlyHidden: currentlyHidden,
                        previouslyManaged: Set(workingConfig.managedLiveActivityClientIDs)
                    )
                    if !plan.isEmpty {
                        try bridge.applyLiveActivityChanges(plan.clientsToChange, hidden: false)
                    }
                    workingConfig.clearLiveActivityTracking()
                } else {
                    workingConfig.clearLiveActivityTracking()
                }

                if workingConfig.hasSavedControlCenterSnapshot {
                    try bridge.restoreMenuBarIcon(config: &workingConfig)
                }
            } catch {
                errorMessage = error.localizedDescription
            }

            let updatedSnapshot = workingConfig
            let finalError = errorMessage
            let finishedAt = ProcessInfo.processInfo.systemUptime
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isBusy = false
                self.stateMachine.finishApplySuccess(now: finishedAt)
                guard self.sessionToken == token else { return }
                self.config = updatedSnapshot
                self.saveConfig()
                if let finalError {
                    self.lastError = finalError
                    self.justRestored = false
                } else {
                    self.lastError = nil
                    self.justRestored = true
                }
                self.updateDisplayedStatus()
            }
        }
    }

    // MARK: - Event Watchers (zero work when disabled, unauthorized, locked, or sleeping)

    private func startWatchers() {
        guard enablesLiveMonitoring, workspaceObservers.isEmpty else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()

        observe(workspace, NSWorkspace.willSleepNotification) { $0.handleSleep() }
        observe(workspace, NSWorkspace.screensDidSleepNotification) { $0.handleSleep() }
        observe(workspace, NSWorkspace.didWakeNotification) { $0.handleWake(reason: .wake) }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { $0.handleWake(reason: .wake) }
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { $0.handleWake(reason: .unlock) }
        observe(distributed, Notification.Name("com.apple.screenIsLocked")) { $0.handleLock() }
        observe(distributed, Notification.Name("com.apple.screenIsUnlocked")) { $0.handleUnlock() }

        runningAppsObservation = NSWorkspace.shared.observe(\.runningApplications, options: .new) { [weak self] _, change in
            guard change.kind == .insertion,
                  let bundleIDs = change.newValue?.compactMap(\.bundleIdentifier) else {
                return
            }
            let matchedReason: ProtectionIndicatorHideReason?
            if bundleIDs.contains(ProtectionIndicatorConstants.menuBarAgentBundleID) {
                matchedReason = .menuBarLaunch
            } else if bundleIDs.contains(ProtectionIndicatorConstants.agentBundleID) {
                matchedReason = .agentLaunch
            } else {
                matchedReason = nil
            }
            guard let reason = matchedReason else { return }
            Task { @MainActor [weak self] in
                guard let self, self.config.isEnabled else { return }
                if reason == .menuBarLaunch && !ProtectionIndicatorSystemBridge.isMenuBarAgentReady() {
                    return
                }
                self.scheduleHide(reason: reason)
            }
        }

        let agentPlistURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/\(ProtectionIndicatorConstants.agentBundleID).plist")
        let watcher = PreferencesFileWatcher(fileURL: agentPlistURL)
        watcher.start { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleHide(reason: .preferencesChanged)
            }
        }
        fileWatcher = watcher

        startDarwinNotifications()
        startPeriodicTimer()
    }

    private func stopWatchers() {
        workspaceObservers.forEach { $0.0.removeObserver($0.1) }
        workspaceObservers.removeAll()
        runningAppsObservation = nil
        fileWatcher?.stop()
        fileWatcher = nil
        stopDarwinNotifications()
        stopPeriodicTimer()
    }

    private func observe(
        _ center: NotificationCenter,
        _ name: Notification.Name,
        handler: @escaping @MainActor (MacProtectionIndicatorController) -> Void
    ) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                handler(self)
            }
        }
        workspaceObservers.append((center, token))
    }

    private func handleSleep() {
        stateMachine.setSleeping(true)
        stopPeriodicTimer()
    }

    private func handleLock() {
        stateMachine.setLocked(true)
        stopPeriodicTimer()
    }

    private func handleWake(reason: ProtectionIndicatorHideReason) {
        stateMachine.setSleeping(false)
        guard config.isEnabled, isFullyAuthorized else { return }
        if !stateMachine.isLocked {
            startPeriodicTimer()
            scheduleHide(reason: reason)
        }
    }

    private func handleUnlock() {
        stateMachine.setLocked(false)
        guard config.isEnabled, isFullyAuthorized else { return }
        if !stateMachine.isSleeping {
            startPeriodicTimer()
            scheduleHide(reason: .unlock)
        }
    }

    private func startPeriodicTimer() {
        guard periodicTimer == nil, enablesLiveMonitoring, config.isEnabled else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(
            deadline: .now() + Self.periodicIntervalSeconds,
            repeating: Self.periodicIntervalSeconds,
            leeway: .seconds(Self.periodicLeewaySeconds)
        )
        timer.setEventHandler { [weak self] in
            guard let self, self.config.isEnabled, !self.stateMachine.isLocked, !self.stateMachine.isSleeping else {
                return
            }
            self.scheduleHide(reason: .periodic)
        }
        periodicTimer = timer
        timer.resume()
    }

    private func stopPeriodicTimer() {
        periodicTimer?.cancel()
        periodicTimer = nil
    }

    private func startDarwinNotifications() {
        guard !observingDarwin else { return }
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observerPtr = Unmanaged.passUnretained(self).toOpaque()
        let callback: CFNotificationCallback = { _, observer, name, _, _ in
            guard let observer, let name else { return }
            let rawName = name.rawValue as String
            let reason: ProtectionIndicatorHideReason
            if rawName == ProtectionIndicatorConstants.hiddenClientsChangedNotification {
                reason = .liveActivity
            } else if rawName == ProtectionIndicatorConstants.eventTapAddedNotification {
                reason = .eventTap
            } else {
                return
            }
            let controller = Unmanaged<MacProtectionIndicatorController>.fromOpaque(observer).takeUnretainedValue()
            Task { @MainActor [weak controller] in
                controller?.scheduleHide(reason: reason)
            }
        }
        CFNotificationCenterAddObserver(
            center,
            observerPtr,
            callback,
            ProtectionIndicatorConstants.hiddenClientsChangedNotification as CFString,
            nil,
            .deliverImmediately
        )
        CFNotificationCenterAddObserver(
            center,
            observerPtr,
            callback,
            ProtectionIndicatorConstants.eventTapAddedNotification as CFString,
            nil,
            .deliverImmediately
        )
        observingDarwin = true
    }

    private func stopDarwinNotifications() {
        guard observingDarwin else { return }
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observerPtr = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterRemoveObserver(center, observerPtr, nil, nil)
        observingDarwin = false
    }

    // MARK: - Persistence

    private static func loadConfig(from defaults: UserDefaults?) -> ProtectionIndicatorConfig {
        guard let defaults,
              let data = defaults.data(forKey: configDefaultsKey),
              let decoded = try? JSONDecoder().decode(ProtectionIndicatorConfig.self, from: data) else {
            return ProtectionIndicatorConfig()
        }
        return decoded
    }

    private func saveConfig() {
        guard let defaults, let data = try? JSONEncoder().encode(config) else { return }
        defaults.set(data, forKey: Self.configDefaultsKey)
    }
}
#endif
