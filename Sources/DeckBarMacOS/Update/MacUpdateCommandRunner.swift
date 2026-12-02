#if os(macOS)
import Foundation

struct UpdateCommandResult: Sendable {
    let terminationStatus: Int32
    let stdout: Data
    let stderr: Data
}

enum UpdateCommandFailure: Error {
    case launchFailed
    case timedOut
}

enum MacUpdateCommandRunner {
    static func run(
        executablePath: String,
        arguments: [String],
        timeout: TimeInterval = 10
    ) async throws -> UpdateCommandResult {
        let process = MonitoredUpdateProcess(executablePath: executablePath, arguments: arguments)
        return try await withThrowingTaskGroup(of: UpdateCommandResult.self) { group in
            group.addTask {
                try process.runAndCollectOutput()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(max(0.1, timeout) * 1_000_000_000))
                try Task.checkCancellation()
                process.markTimedOutAndTerminate()
                try? await Task.sleep(nanoseconds: 250_000_000)
                process.forceKillIfRunning()
                throw UpdateCommandFailure.timedOut
            }

            guard let result = try await group.next() else {
                throw UpdateCommandFailure.launchFailed
            }
            group.cancelAll()
            return result
        }
    }
}

private final class MonitoredUpdateProcess: @unchecked Sendable {
    private let process: Process
    private let outputPipe: Pipe
    private let errorPipe: Pipe
    private let lock = NSLock()
    private var timedOut = false

    init(executablePath: String, arguments: [String]) {
        let process = Process()
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        self.process = process
        self.outputPipe = outputPipe
        self.errorPipe = errorPipe
    }

    func runAndCollectOutput() throws -> UpdateCommandResult {
        do {
            try process.run()
        } catch {
            throw UpdateCommandFailure.launchFailed
        }
        try? outputPipe.fileHandleForWriting.close()
        try? errorPipe.fileHandleForWriting.close()
        let stdout = outputPipe.fileHandleForReading.readDataToEndOfFile()
        let stderr = errorPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        if wasTimedOut() {
            throw UpdateCommandFailure.timedOut
        }
        return UpdateCommandResult(terminationStatus: process.terminationStatus, stdout: stdout, stderr: stderr)
    }

    func markTimedOutAndTerminate() {
        lock.lock()
        timedOut = true
        lock.unlock()
        if process.isRunning {
            process.terminate()
        }
    }

    func forceKillIfRunning() {
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
    }

    private func wasTimedOut() -> Bool {
        lock.lock()
        let value = timedOut
        lock.unlock()
        return value
    }
}
#endif
