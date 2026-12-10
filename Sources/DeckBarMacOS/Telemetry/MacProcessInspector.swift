#if os(macOS)
import AppKit
import Darwin
import DeckBarCore
import Foundation
import Observation

enum ProcessTerminationResult: Equatable, Sendable {
    case terminated(processName: String)
    case protected(processName: String)
    case permissionDenied(processName: String)
    case notFound(processName: String)
    case failed(processName: String, message: String)

    var isError: Bool {
        switch self {
        case .terminated: false
        case .protected, .permissionDenied, .notFound, .failed: true
        }
    }

    var message: String {
        switch self {
        case .terminated(let name):
            "已向「\(name)」发送退出请求"
        case .protected(let name):
            "「\(name)」受系统保护，无法在这里结束"
        case .permissionDenied(let name):
            "权限不足，无法结束「\(name)」"
        case .notFound(let name):
            "「\(name)」已退出"
        case .failed(let name, let message):
            "结束「\(name)」失败：\(message)"
        }
    }
}

protocol ProcessInspecting: Sendable {
    func sample(includeNetwork: Bool) async -> ProcessResourceSnapshot
    func resetBaseline() async
    func cancelInFlightWork() async
    func terminateProcess(entry: ProcessUsageEntry) async -> ProcessTerminationResult
}

struct NoopProcessInspector: ProcessInspecting {
    func sample(includeNetwork: Bool) async -> ProcessResourceSnapshot { .empty }
    func resetBaseline() async {}
    func cancelInFlightWork() async {}
    func terminateProcess(entry: ProcessUsageEntry) async -> ProcessTerminationResult {
        .protected(processName: entry.name)
    }
}

actor MacProcessInspector: ProcessInspecting {
    private let timebase: MachTimebase
    private let logicalCPUCount: Int
    private let currentUID: uid_t
    private let activeNettop = ActiveNettopProcessBox()

    private var previousProcessSamples: [RawProcessSample]?
    private var previousProcessSampleTime: UInt64?
    private var previousNetworkSnapshot: [Int32: RawProcessNetworkSample]?
    private var previousNetworkSampleTime: UInt64?
    private var latestNetworkRates: [Int32: ProcessNetworkRate] = [:]
    private var latestNetworkNames: [Int32: String] = [:]
    private var lastNetworkStatus: ProcessNetworkSamplingStatus = .idle
    private var consecutiveNetworkFailures = 0

    init() {
        var info = mach_timebase_info_data_t()
        if mach_timebase_info(&info) == KERN_SUCCESS, info.numer > 0, info.denom > 0 {
            self.timebase = MachTimebase(numer: info.numer, denom: info.denom)
        } else {
            self.timebase = .nanoseconds
        }
        self.logicalCPUCount = max(1, ProcessInfo.processInfo.processorCount)
        self.currentUID = getuid()
    }

    func resetBaseline() {
        activeNettop.terminateIfRunning()
        previousProcessSamples = nil
        previousProcessSampleTime = nil
        previousNetworkSnapshot = nil
        previousNetworkSampleTime = nil
        latestNetworkRates = [:]
        latestNetworkNames = [:]
        lastNetworkStatus = .idle
        consecutiveNetworkFailures = 0
    }

    func cancelInFlightWork() {
        activeNettop.terminateIfRunning()
    }

    func sample(includeNetwork: Bool) async -> ProcessResourceSnapshot {
        let processRead = Self.readAllProcesses(currentUID: currentUID)
        let now = DispatchTime.now().uptimeNanoseconds

        let processElapsed: Double
        if let previousProcessSampleTime, now > previousProcessSampleTime {
            processElapsed = Double(now - previousProcessSampleTime) / 1_000_000_000
        } else {
            processElapsed = 0
        }
        let hasRateBaseline = previousProcessSamples != nil && processElapsed > 0

        if includeNetwork {
            await sampleNetwork()
        }

        let entries = ProcessMetricsCalculator.calculateUsageEntries(
            previous: previousProcessSamples,
            current: processRead.samples,
            elapsedSeconds: processElapsed,
            timebase: timebase,
            logicalCPUCount: logicalCPUCount,
            networkRates: includeNetwork ? latestNetworkRates : [:],
            networkNames: includeNetwork ? latestNetworkNames : [:]
        )

        if !Task.isCancelled {
            previousProcessSamples = processRead.samples
            previousProcessSampleTime = now
        }

        return ProcessResourceSnapshot(
            timestamp: Date(),
            entries: entries,
            hasRateBaseline: hasRateBaseline,
            networkStatus: includeNetwork ? lastNetworkStatus : .idle,
            isPartialVisibility: processRead.permissionDeniedCount > 0 || includeNetwork,
            logicalCPUCount: logicalCPUCount
        )
    }

    func terminateProcess(entry: ProcessUsageEntry) async -> ProcessTerminationResult {
        let pid = entry.pid
        let name = entry.name
        guard ProcessSafetyPolicy.canTerminate(pid: pid, name: name, selfPID: getpid()) else {
            return .protected(processName: name)
        }

        // Re-read identity immediately before signalling. The entry the
        // user pointed at may be seconds stale; if the PID was reused,
        // signalling would hit an unrelated process.
        switch Self.revalidateProcessInstance(pid: pid, expected: entry, currentUID: currentUID) {
        case .notFound:
            return .notFound(processName: name)
        case .identityChanged:
            return .failed(processName: name, message: "进程身份已变化，已取消结束")
        case .permissionDenied:
            return .permissionDenied(processName: name)
        case .verified(let executablePath, let verifiedName):
            let policyEntry = entry.replacingMetadata(name: verifiedName, bundleIdentifier: entry.bundleIdentifier)
            guard ProcessSafetyPolicy.canTerminate(policyEntry, executablePath: executablePath, selfPID: getpid()) else {
                return .protected(processName: name)
            }
            return await terminateVerifiedProcess(pid: pid, name: name)
        }
    }

    private enum ProcessIdentityCheck {
        case verified(executablePath: String?, name: String)
        case notFound
        case identityChanged
        case permissionDenied
    }

    /// Re-reads rusage/bsdinfo/path for `pid` and confirms it is still
    /// the instance the user selected: same `startAbsTime` (when the
    /// entry carries one), same owner UID, still current-user owned.
    private static func revalidateProcessInstance(
        pid: pid_t,
        expected: ProcessUsageEntry,
        currentUID: uid_t
    ) -> ProcessIdentityCheck {
        var usage = rusage_info_v4()
        let rusageResult = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rusagePtr in
                proc_pid_rusage(pid, RUSAGE_INFO_V4, rusagePtr)
            }
        }
        guard rusageResult == 0 else {
            if errno == EPERM || errno == EACCES { return .permissionDenied }
            return .notFound
        }
        if let expectedStart = expected.startAbsTime,
           expectedStart != usage.ri_proc_start_abstime {
            return .identityChanged
        }
        var bsdInfo = proc_bsdinfo()
        let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsdInfo, bsdSize) == bsdSize else {
            return .notFound
        }
        guard bsdInfo.pbi_uid == currentUID else { return .identityChanged }
        let executablePath = Self.executablePath(pid: pid)
        let currentName = executablePath.map(Self.lastPathComponent(of:)) ?? Self.resolveProcessName(pid: pid)
        return .verified(executablePath: executablePath, name: currentName)
    }

    private static func executablePath(pid: pid_t) -> String? {
        var pathBuffer = [UInt8](repeating: 0, count: 4096)
        let pathLength = pathBuffer.withUnsafeMutableBytes { rawBuffer in
            proc_pidpath(pid, rawBuffer.baseAddress, UInt32(rawBuffer.count))
        }
        guard pathLength > 0 else { return nil }
        let validCount = min(Int(pathLength), pathBuffer.count)
        let utf8Bytes = pathBuffer[..<validCount].prefix(while: { $0 != 0 })
        let path = String(decoding: utf8Bytes, as: UTF8.self)
        return path.isEmpty ? nil : path
    }

    private static func lastPathComponent(of path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: true).last.map(String.init) ?? path
    }

    private func terminateVerifiedProcess(pid: pid_t, name: String) async -> ProcessTerminationResult {
        let appCheck: (isProtected: Bool, terminatedViaAppKit: Bool) = await MainActor.run {
            guard let app = NSRunningApplication(processIdentifier: pid) else {
                return (false, false)
            }
            if let bundleID = app.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
               ProcessSafetyPolicy.protectedBundleIdentifiers.contains(bundleID) {
                return (true, false)
            }
            return (false, app.terminate())
        }

        if appCheck.isProtected {
            return .protected(processName: name)
        }
        if appCheck.terminatedViaAppKit {
            return .terminated(processName: name)
        }

        if Darwin.kill(pid, SIGTERM) == 0 {
            return .terminated(processName: name)
        }

        switch errno {
        case EPERM, EACCES:
            return .permissionDenied(processName: name)
        case ESRCH:
            return .notFound(processName: name)
        default:
            let message = String(cString: strerror(errno))
            return .failed(processName: name, message: message)
        }
    }

    private func sampleNetwork() async {
        if previousNetworkSnapshot == nil {
            lastNetworkStatus = .sampling
        }
        do {
            let output = try await runNettopSnapshot()
            try Task.checkCancellation()
            consecutiveNetworkFailures = 0
            let captureTime = DispatchTime.now().uptimeNanoseconds
            let parsed = NettopOutputParser.parseLatestSnapshot(from: output)

            if let previousNetworkSnapshot, let previousNetworkSampleTime, captureTime > previousNetworkSampleTime {
                let dt = Double(captureTime - previousNetworkSampleTime) / 1_000_000_000
                if dt > 0 {
                    latestNetworkRates = ProcessMetricsCalculator.calculateNetworkRates(
                        previous: previousNetworkSnapshot,
                        current: parsed,
                        elapsedSeconds: dt
                    )
                    latestNetworkNames = parsed.mapValues(\.processName)
                    lastNetworkStatus = .ready
                }
            } else {
                latestNetworkNames = parsed.mapValues(\.processName)
                lastNetworkStatus = .sampling
            }

            previousNetworkSnapshot = parsed
            previousNetworkSampleTime = captureTime
        } catch is CancellationError {
            return
        } catch {
            // Count consecutive failures: a single transient error keeps
            // the last rates briefly, but two in a row must degrade to
            // unavailable and clear the rates instead of replaying a
            // frozen snapshot forever under a `.ready` badge.
            consecutiveNetworkFailures += 1
            if previousNetworkSnapshot == nil || consecutiveNetworkFailures >= 2 {
                lastNetworkStatus = .unavailable("无法读取实时进程网速，请稍后重试")
                latestNetworkRates = [:]
                latestNetworkNames = [:]
            }
        }
    }

    private func runNettopSnapshot() async throws -> String {
        let data = try await NettopCommandRunner.run(
            executablePath: "/usr/bin/nettop",
            arguments: ["-P", "-L", "1", "-n", "-x", "-J", "bytes_in,bytes_out"],
            timeoutSeconds: 3.0,
            activeBox: activeNettop
        )
        return String(decoding: data, as: UTF8.self)
    }

    private static func readAllProcesses(currentUID: uid_t) -> (samples: [RawProcessSample], permissionDeniedCount: Int) {
        // `proc_listallpids` returns a byte count. Convert explicitly so
        // the buffer is sized in PIDs, retry with growth while the list
        // keeps filling the buffer (bounded), and never treat pid 0
        // (kernel_task aggregate) as a user process sample.
        var capacity = max(Int(proc_listallpids(nil, 0)) / MemoryLayout<pid_t>.stride, 256)
        var pids = [pid_t](repeating: 0, count: capacity + 128)
        var pidByteCount = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride)))
        var attempts = 0
        while pidByteCount >= pids.count * MemoryLayout<pid_t>.stride && attempts < 3 {
            attempts += 1
            capacity = pids.count * 2
            pids = [pid_t](repeating: 0, count: capacity)
            pidByteCount = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride)))
        }
        let actualCount = pidByteCount / MemoryLayout<pid_t>.stride
        guard actualCount > 0 else { return ([], 0) }

        let limit = min(actualCount, pids.count)
        var seenPIDs = Set<pid_t>()
        seenPIDs.reserveCapacity(limit)

        var samples: [RawProcessSample] = []
        samples.reserveCapacity(limit)
        var permissionDeniedCount = 0

        for index in 0..<limit {
            let pid = pids[index]
            guard pid > 0, seenPIDs.insert(pid).inserted else { continue }

            var usage = rusage_info_v4()
            let rusageResult = withUnsafeMutablePointer(to: &usage) { pointer in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rusagePtr in
                    proc_pid_rusage(pid, RUSAGE_INFO_V4, rusagePtr)
                }
            }
            guard rusageResult == 0 else {
                if errno == EPERM || errno == EACCES {
                    permissionDeniedCount += 1
                }
                continue
            }

            let memoryBytes = resolveMemoryBytes(pid: pid, usage: usage)
            let isOwnedByCurrentUser = checkOwnership(pid: pid, currentUID: currentUID)
            let name = resolveProcessName(pid: pid)

            samples.append(
                RawProcessSample(
                    pid: pid,
                    name: name,
                    bundleIdentifier: nil,
                    startAbsTime: usage.ri_proc_start_abstime > 0 ? usage.ri_proc_start_abstime : nil,
                    cpuUserTicks: usage.ri_user_time,
                    cpuSystemTicks: usage.ri_system_time,
                    memoryBytes: memoryBytes,
                    diskReadBytes: usage.ri_diskio_bytesread,
                    diskWriteBytes: usage.ri_diskio_byteswritten,
                    isCurrentUserOwned: isOwnedByCurrentUser
                )
            )
        }

        return (samples, permissionDeniedCount)
    }

    private static func resolveMemoryBytes(pid: pid_t, usage: rusage_info_v4) -> UInt64 {
        if usage.ri_phys_footprint > 0 {
            return usage.ri_phys_footprint
        }
        var taskInfo = proc_taskinfo()
        let taskSize = Int32(MemoryLayout<proc_taskinfo>.stride)
        if proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &taskInfo, taskSize) == taskSize {
            return taskInfo.pti_resident_size
        }
        return usage.ri_resident_size
    }

    private static func checkOwnership(pid: pid_t, currentUID: uid_t) -> Bool {
        var bsdInfo = proc_bsdinfo()
        let bsdSize = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let result = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsdInfo, bsdSize)
        guard result == bsdSize else { return false }
        return bsdInfo.pbi_uid == currentUID
    }

    private static func resolveProcessName(pid: pid_t) -> String {
        var pathBuffer = [UInt8](repeating: 0, count: 4096)
        let pathLength = pathBuffer.withUnsafeMutableBytes { rawBuffer in
            proc_pidpath(pid, rawBuffer.baseAddress, UInt32(rawBuffer.count))
        }
        if pathLength > 0 {
            let validCount = min(Int(pathLength), pathBuffer.count)
            let utf8Bytes = pathBuffer[..<validCount].prefix(while: { $0 != 0 })
            let path = String(decoding: utf8Bytes, as: UTF8.self)
            let lastComponent = URL(fileURLWithPath: path).lastPathComponent
            if !lastComponent.isEmpty {
                return lastComponent
            }
        }

        var nameBuffer = [UInt8](repeating: 0, count: 256)
        let nameLength = nameBuffer.withUnsafeMutableBytes { rawBuffer in
            proc_name(pid, rawBuffer.baseAddress, UInt32(rawBuffer.count))
        }
        if nameLength > 0 {
            let validCount = min(Int(nameLength), nameBuffer.count)
            let utf8Bytes = nameBuffer[..<validCount].prefix(while: { $0 != 0 })
            let name = String(decoding: utf8Bytes, as: UTF8.self)
            if !name.isEmpty {
                return name
            }
        }

        return "pid \(pid)"
    }
}

private final class ActiveNettopProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var current: MonitoredNettopProcess?

    func register(_ process: MonitoredNettopProcess) {
        let previous: MonitoredNettopProcess?
        lock.lock()
        previous = current
        current = process
        lock.unlock()
        previous?.terminateAndScheduleKill()
    }

    func unregister(_ process: MonitoredNettopProcess) {
        lock.lock()
        if current === process {
            current = nil
        }
        lock.unlock()
    }

    func terminateIfRunning() {
        let active: MonitoredNettopProcess?
        lock.lock()
        active = current
        current = nil
        lock.unlock()
        active?.terminateAndScheduleKill()
    }
}

private enum NettopCommandError: Error {
    case launchFailed
    case nonZeroExit(Int32)
    case timedOut
}

private final class MonitoredNettopProcess: @unchecked Sendable {
    private let process = Process()
    private let outputPipe = Pipe()
    private let stateLock = NSLock()
    private var timedOut = false
    private var cancelled = false

    init(executablePath: String, arguments: [String]) {
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outputPipe
        process.standardError = FileHandle.nullDevice
    }

    func runAndCollectOutput() throws -> Data {
        do {
            try launchIfNotCancelled()
        } catch let error as NettopCommandError {
            throw error
        } catch let error as CancellationError {
            throw error
        } catch {
            throw NettopCommandError.launchFailed
        }
        try? outputPipe.fileHandleForWriting.close()
        let data = outputPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let status = readControlState()
        if status.cancelled {
            throw CancellationError()
        }
        if status.timedOut {
            throw NettopCommandError.timedOut
        }
        guard process.terminationStatus == 0 else {
            throw NettopCommandError.nonZeroExit(process.terminationStatus)
        }
        return data
    }

    private func launchIfNotCancelled() throws {
        stateLock.lock()
        defer { stateLock.unlock() }
        if cancelled {
            throw CancellationError()
        }
        if timedOut {
            throw NettopCommandError.timedOut
        }
        try process.run()
    }

    func markTimedOutAndTerminate() {
        stateLock.lock()
        timedOut = true
        let running = process.isRunning
        let pid = process.processIdentifier
        stateLock.unlock()
        terminateProcessTree(isRunning: running, pid: pid)
    }

    func terminateAndScheduleKill() {
        stateLock.lock()
        if !timedOut {
            cancelled = true
        }
        let running = process.isRunning
        let pid = process.processIdentifier
        stateLock.unlock()
        terminateProcessTree(isRunning: running, pid: pid)
    }

    private func terminateProcessTree(isRunning: Bool, pid: Int32) {
        guard isRunning else { return }
        process.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(150)) { [weak self] in
            guard let self, self.process.isRunning, pid > 0 else { return }
            Darwin.kill(pid, SIGKILL)
        }
    }

    private func readControlState() -> (timedOut: Bool, cancelled: Bool) {
        stateLock.lock()
        let result = (timedOut, cancelled)
        stateLock.unlock()
        return result
    }
}

private final class NettopRunCoordinator: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private let monitored: MonitoredNettopProcess
    private let activeBox: ActiveNettopProcessBox
    private let continuation: CheckedContinuation<Data, Error>

    init(
        monitored: MonitoredNettopProcess,
        activeBox: ActiveNettopProcessBox,
        continuation: CheckedContinuation<Data, Error>
    ) {
        self.monitored = monitored
        self.activeBox = activeBox
        self.continuation = continuation
    }

    func complete(_ result: Result<Data, Error>) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        lock.unlock()
        activeBox.unregister(monitored)
        continuation.resume(with: result)
    }

    func timeout() {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        lock.unlock()
        monitored.markTimedOutAndTerminate()
        activeBox.unregister(monitored)
        continuation.resume(throwing: NettopCommandError.timedOut)
    }
}

private enum NettopCommandRunner {
    static func run(
        executablePath: String,
        arguments: [String],
        timeoutSeconds: Double,
        activeBox: ActiveNettopProcessBox
    ) async throws -> Data {
        try Task.checkCancellation()
        let monitored = MonitoredNettopProcess(executablePath: executablePath, arguments: arguments)
        activeBox.register(monitored)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let coordinator = NettopRunCoordinator(
                    monitored: monitored,
                    activeBox: activeBox,
                    continuation: continuation
                )

                DispatchQueue.global(qos: .utility).asyncAfter(
                    deadline: .now() + .milliseconds(max(100, Int(timeoutSeconds * 1000)))
                ) { [weak coordinator] in
                    coordinator?.timeout()
                }

                DispatchQueue.global(qos: .utility).async {
                    do {
                        let output = try monitored.runAndCollectOutput()
                        coordinator.complete(.success(output))
                    } catch {
                        coordinator.complete(.failure(error))
                    }
                }
            }
        } onCancel: {
            monitored.terminateAndScheduleKill()
            activeBox.unregister(monitored)
        }
    }
}

@MainActor
@Observable
final class SystemProcessDrilldownController {
    struct FeedbackBanner: Equatable {
        let message: String
        let isError: Bool
    }

    private struct RunningAppMetadata {
        let rawName: String
        let localizedName: String?
        let bundleIdentifier: String?
        let icon: NSImage?
    }

    private(set) var activeCategory: SystemMetricCategory?
    private(set) var snapshot: ProcessResourceSnapshot = .empty
    private(set) var isRefreshing = false
    private(set) var feedbackBanner: FeedbackBanner?

    @ObservationIgnored private let inspector: any ProcessInspecting
    @ObservationIgnored private let warmupInterval: Duration
    @ObservationIgnored private let steadyInterval: Duration
    @ObservationIgnored private var isPopoverOpen = false
    @ObservationIgnored private var samplingTask: Task<Void, Never>?
    @ObservationIgnored private var drainingTask: Task<Void, Never>?
    @ObservationIgnored private var feedbackClearTask: Task<Void, Never>?
    @ObservationIgnored private var metadataCache: [Int32: RunningAppMetadata] = [:]
    @ObservationIgnored private var rawNamesByPID: [Int32: String] = [:]
    @ObservationIgnored private var isTestSeeded = false

    init(
        inspector: any ProcessInspecting,
        warmupInterval: Duration = .milliseconds(650),
        steadyInterval: Duration = .milliseconds(1800)
    ) {
        self.inspector = inspector
        self.warmupInterval = warmupInterval
        self.steadyInterval = steadyInterval
    }

    var isSamplingActive: Bool {
        samplingTask != nil
    }

    func setPopoverVisible(_ visible: Bool) {
        guard isPopoverOpen != visible else { return }
        if visible {
            isTestSeeded = false
        }
        isPopoverOpen = visible
        reconcileSampling()
    }

    func setActiveCategory(_ category: SystemMetricCategory?) {
        let previous = activeCategory
        guard previous != category else { return }
        activeCategory = category
        if category != nil, (category == .network) != (previous == .network) {
            stopSampling()
        }
        reconcileSampling()
    }

    func stop() {
        isTestSeeded = false
        isPopoverOpen = false
        activeCategory = nil
        feedbackClearTask?.cancel()
        feedbackClearTask = nil
        feedbackBanner = nil
        reconcileSampling()
    }

    func refreshNow() {
        guard isPopoverOpen, let category = activeCategory, !isRefreshing else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performSingleSample(includeNetwork: category == .network)
        }
    }

    func rankedEntries(for category: SystemMetricCategory) -> [ProcessUsageEntry] {
        ProcessMetricsCalculator.rankedEntries(from: snapshot.entries, category: category)
    }

    func icon(for pid: Int32) -> NSImage? {
        metadataCache[pid]?.icon
    }

    func canTerminate(_ entry: ProcessUsageEntry) -> Bool {
        let selfPID = getpid()
        if let rawName = rawNamesByPID[entry.pid],
           !ProcessSafetyPolicy.canTerminate(pid: entry.pid, name: rawName, selfPID: selfPID) {
            return false
        }
        return ProcessSafetyPolicy.canTerminate(entry, selfPID: selfPID)
    }

    func terminate(_ entry: ProcessUsageEntry) {
        guard canTerminate(entry) else {
            showFeedback(ProcessTerminationResult.protected(processName: entry.name).message, isError: true)
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.inspector.terminateProcess(entry: entry)
            self.showFeedback(result.message, isError: result.isError)
            if !result.isError {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, self.isPopoverOpen, let active = self.activeCategory else { return }
                await self.performSingleSample(includeNetwork: active == .network)
            }
        }
    }

    func clearFeedback() {
        feedbackClearTask?.cancel()
        feedbackClearTask = nil
        feedbackBanner = nil
    }

    func openActivityMonitor() {
        let url = URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")
        NSWorkspace.shared.open(url)
    }

    func seedForTesting(snapshot: ProcessResourceSnapshot) {
        isTestSeeded = true
        rawNamesByPID = Dictionary(uniqueKeysWithValues: snapshot.entries.map { ($0.pid, $0.name) })
        self.snapshot = snapshot
    }

    private func reconcileSampling() {
        let shouldSample = isPopoverOpen && activeCategory != nil
        if !shouldSample {
            stopSampling()
            isRefreshing = false
            if !isTestSeeded {
                metadataCache.removeAll()
                rawNamesByPID.removeAll()
                snapshot = .empty
            }
            return
        }

        guard samplingTask == nil else { return }
        let drainingTask = self.drainingTask
        samplingTask = Task { @MainActor [weak self] in
            await drainingTask?.value
            guard let self, !Task.isCancelled else { return }
            self.drainingTask = nil
            var tickCount = 0
            while !Task.isCancelled, self.isPopoverOpen, let category = self.activeCategory {
                await self.performSingleSample(includeNetwork: category == .network)
                guard !Task.isCancelled, self.isPopoverOpen, self.activeCategory != nil else { break }
                let delay = tickCount == 0 ? self.warmupInterval : self.steadyInterval
                tickCount += 1
                try? await Task.sleep(for: delay)
            }
            if !Task.isCancelled {
                self.samplingTask = nil
                self.isRefreshing = false
            }
        }
    }

    private func stopSampling() {
        guard let samplingTask else { return }
        samplingTask.cancel()
        self.samplingTask = nil
        let pending = drainingTask
        let inspector = self.inspector
        drainingTask = Task {
            await pending?.value
            await inspector.cancelInFlightWork()
            await samplingTask.value
            await inspector.resetBaseline()
        }
    }

    private func performSingleSample(includeNetwork: Bool) async {
        guard isPopoverOpen, activeCategory != nil else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let sampled = await inspector.sample(includeNetwork: includeNetwork)
        guard !Task.isCancelled, isPopoverOpen, activeCategory != nil else { return }

        snapshot = enrichSnapshotWithRunningApplications(sampled)
    }

    private func enrichSnapshotWithRunningApplications(_ rawSnapshot: ProcessResourceSnapshot) -> ProcessResourceSnapshot {
        var nextRawNames: [Int32: String] = [:]
        nextRawNames.reserveCapacity(rawSnapshot.entries.count)
        var activePIDs = Set<Int32>()
        activePIDs.reserveCapacity(rawSnapshot.entries.count)

        var enrichedEntries: [ProcessUsageEntry] = []
        enrichedEntries.reserveCapacity(rawSnapshot.entries.count)

        for entry in rawSnapshot.entries {
            activePIDs.insert(entry.pid)
            nextRawNames[entry.pid] = entry.name

            let metadata: RunningAppMetadata
            if let cached = metadataCache[entry.pid], cached.rawName == entry.name {
                metadata = cached
            } else {
                let app = NSRunningApplication(processIdentifier: entry.pid)
                let newMeta = RunningAppMetadata(
                    rawName: entry.name,
                    localizedName: app?.localizedName,
                    bundleIdentifier: app?.bundleIdentifier ?? entry.bundleIdentifier,
                    icon: app?.icon
                )
                metadataCache[entry.pid] = newMeta
                metadata = newMeta
            }

            let displayName = metadata.localizedName.flatMap { $0.isEmpty ? nil : $0 } ?? entry.name
            let bundleID = metadata.bundleIdentifier ?? entry.bundleIdentifier
            if displayName != entry.name || bundleID != entry.bundleIdentifier {
                enrichedEntries.append(entry.replacingMetadata(name: displayName, bundleIdentifier: bundleID))
            } else {
                enrichedEntries.append(entry)
            }
        }

        rawNamesByPID = nextRawNames
        // Collect first, then delete: mutating while iterating keys
        // relies on copy-on-write subtleties.
        let stalePIDs = metadataCache.keys.filter { !activePIDs.contains($0) }
        for cachedPID in stalePIDs {
            metadataCache.removeValue(forKey: cachedPID)
        }

        return ProcessResourceSnapshot(
            timestamp: rawSnapshot.timestamp,
            entries: enrichedEntries,
            hasRateBaseline: rawSnapshot.hasRateBaseline,
            networkStatus: rawSnapshot.networkStatus,
            isPartialVisibility: rawSnapshot.isPartialVisibility,
            logicalCPUCount: rawSnapshot.logicalCPUCount
        )
    }

    private func showFeedback(_ message: String, isError: Bool) {
        feedbackClearTask?.cancel()
        feedbackBanner = FeedbackBanner(message: message, isError: isError)
        feedbackClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled else { return }
            self?.feedbackBanner = nil
        }
    }
}
#endif
