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
        let process = MonitoredProcess(executablePath: executablePath, arguments: arguments, captureStandardError: captureStandardError)
        return try await withThrowingTaskGroup(of: CommandResult.self) { group in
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
                process.markTimedOutAndTerminate()
                try? await Task.sleep(for: .milliseconds(250))
                process.forceKillIfRunning()
                throw CommandFailure.timedOut
            }

            guard let result = try await group.next() else {
                throw CommandFailure.launchFailed
            }
            group.cancelAll()
            return result
        }
    }
}

private final class MonitoredProcess: @unchecked Sendable {
    private let process: Process
    private let outputPipe: Pipe
    private let errorPipe: Pipe?
    private let lock = NSLock()
    private var timedOut = false
    private var stderr = Data()

    init(executablePath: String, arguments: [String], captureStandardError: Bool) {
        let process = Process()
        let outputPipe = Pipe()
        let errorPipe = captureStandardError ? Pipe() : nil
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.standardOutput = outputPipe
        process.standardError = errorPipe.map { $0 as Any } ?? FileHandle.nullDevice
        self.process = process
        self.outputPipe = outputPipe
        self.errorPipe = errorPipe
    }

    func runAndCollectOutput() throws -> CommandResult {
        try lock.withLock {
            guard !timedOut else { throw CommandFailure.timedOut }
            do { try process.run() } catch { throw CommandFailure.launchFailed }
        }
        try? outputPipe.fileHandleForWriting.close()
        try? errorPipe?.fileHandleForWriting.close()

        // Keep Process.run and waitUntilExit on one thread. Drain stderr in
        // parallel so a full pipe cannot stall the child before stdout closes.
        let drains = DispatchGroup()
        if let errorPipe {
            DispatchQueue.global(qos: .utility).async(group: drains) {
                let output = errorPipe.fileHandleForReading.readDataToEndOfFile()
                self.lock.withLock { self.stderr = output }
            }
        }
        let stdout = outputPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        drains.wait()
        return try lock.withLock {
            if timedOut { throw CommandFailure.timedOut }
            return CommandResult(terminationStatus: process.terminationStatus, stdout: stdout, stderr: stderr)
        }
    }

    func markTimedOutAndTerminate() {
        lock.withLock {
            timedOut = true
            if process.isRunning { process.terminate() }
        }
    }

    func forceKillIfRunning() {
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
    }
}
#endif
