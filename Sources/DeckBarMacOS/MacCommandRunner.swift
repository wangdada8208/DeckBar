#if os(macOS)
import Foundation

struct CommandResult: Sendable {
    let terminationStatus: Int32
    let stdout: Data
    let stderr: Data
}

enum CommandFailure: Error {
    case launchFailed
    case timedOut
}

enum MacCommandRunner {
    static func run(
        executablePath: String,
        arguments: [String],
        timeout: Duration = .seconds(10),
        captureStandardError: Bool = true
    ) async throws -> CommandResult {
        try Task.checkCancellation()
        let process = MonitoredProcess(
            executablePath: executablePath,
            arguments: arguments,
            captureStandardError: captureStandardError
        )
        // Cancellation and timeout share one reclaim path: the handler
        // routes to the same SIGTERM -> SIGKILL ladder as the timeout
        // task, so a cancelled await never leaves an orphan behind.
        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: CommandResult.self) { group in
                group.addTask {
                    try await withCheckedThrowingContinuation { continuation in
                        DispatchQueue.global(qos: .utility).async {
                            continuation.resume(with: Result { try process.runAndCollectOutput() })
                        }
                    }
                }
                group.addTask {
                    try await Task.sleep(for: max(.milliseconds(100), timeout))
                    try Task.checkCancellation()
                    process.terminateWithEscalation()
                    throw CommandFailure.timedOut
                }

                guard let result = try await group.next() else {
                    throw CommandFailure.launchFailed
                }
                group.cancelAll()
                return result
            }
        } onCancel: {
            process.terminateWithEscalation()
        }
    }
}

private final class MonitoredProcess: @unchecked Sendable {
    private let process: Process
    private let outputPipe: Pipe
    private let errorPipe: Pipe?
    private let lock = NSLock()
    private var terminated = false
    private var launched = false
    private var stderr = Data()

    init(executablePath: String, arguments: [String], captureStandardError: Bool) {
        let process = Process()
        let outputPipe = Pipe()
        let errorPipe = captureStandardError ? Pipe() : nil
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        // Children never inherit our stdin (nettop merges here rely on it).
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outputPipe
        process.standardError = errorPipe.map { $0 as Any } ?? FileHandle.nullDevice
        self.process = process
        self.outputPipe = outputPipe
        self.errorPipe = errorPipe
    }

    func runAndCollectOutput() throws -> CommandResult {
        try lock.withLock {
            guard !terminated else { throw CommandFailure.timedOut }
            do { try process.run() } catch { throw CommandFailure.launchFailed }
            launched = true
        }
        try? outputPipe.fileHandleForWriting.close()
        try? errorPipe?.fileHandleForWriting.close()

        // Keep Process.run and waitUntilExit on one thread. Drain stderr in
        // parallel so a full pipe cannot stall the child before stdout closes.
        let drains = DispatchGroup()
        if let errorPipe {
            DispatchQueue.global(qos: .utility).async(group: drains) {
                let output = (try? errorPipe.fileHandleForReading.readToEnd()) ?? Data()
                self.lock.withLock { self.stderr = output }
            }
        }
        let stdout = (try? outputPipe.fileHandleForReading.readToEnd()) ?? Data()
        process.waitUntilExit()
        drains.wait()
        return try lock.withLock {
            if terminated { throw CommandFailure.timedOut }
            return CommandResult(terminationStatus: process.terminationStatus, stdout: stdout, stderr: stderr)
        }
    }

    /// Shared timeout/cancellation entry point. Idempotent: the first
    /// caller runs the ladder, later callers do nothing.
    func terminateWithEscalation() {
        let childPID: pid_t? = lock.withLock {
            guard !terminated else { return nil }
            terminated = true
            // `processIdentifier` is read under the lock, while the
            // process reference is still stable; never read it unlocked
            // after launch state may have changed.
            guard launched, process.isRunning else { return nil }
            return process.processIdentifier
        }
        guard let childPID, childPID > 0 else { return }
        process.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(250)) { [weak self] in
            guard let self else { return }
            // Re-verify the child is still the one we launched before
            // escalating, so a recycled PID is never SIGKILLed.
            let stillRunning: Bool = self.lock.withLock { self.process.isRunning }
            if stillRunning {
                kill(childPID, SIGKILL)
            }
            self.closeReadEnds()
        }
        // Close the read ends immediately so a grandchild inheriting the
        // write ends cannot keep the drain threads blocked past EOF.
        closeReadEnds()
    }

    private func closeReadEnds() {
        try? outputPipe.fileHandleForReading.close()
        try? errorPipe?.fileHandleForReading.close()
    }
}
#endif
