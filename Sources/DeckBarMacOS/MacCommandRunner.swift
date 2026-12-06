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
                try await process.runAndCollectOutput()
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

    func runAndCollectOutput() async throws -> CommandResult {
        try lock.withLock {
            guard !timedOut else { throw CommandFailure.timedOut }
            do { try process.run() } catch { throw CommandFailure.launchFailed }
        }
        try? outputPipe.fileHandleForWriting.close()
        try? errorPipe?.fileHandleForWriting.close()

        // Both pipes must drain while the process runs, even when one fills first.
        async let stdout = Self.readPipe(outputPipe)
        async let stderr = Self.readPipe(errorPipe)
        let output = await (stdout, stderr)
        process.waitUntilExit()
        if lock.withLock({ timedOut }) { throw CommandFailure.timedOut }
        return CommandResult(terminationStatus: process.terminationStatus, stdout: output.0, stderr: output.1)
    }

    private static func readPipe(_ pipe: Pipe?) async -> Data {
        guard let pipe else { return Data() }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: pipe.fileHandleForReading.readDataToEndOfFile())
            }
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
