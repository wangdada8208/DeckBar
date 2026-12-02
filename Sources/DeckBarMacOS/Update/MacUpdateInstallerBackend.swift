#if os(macOS)
import CryptoKit
import DeckBarCore
import Foundation

public struct MacUpdateInstallerBackend: UpdateInstallerBackend {
    private let openCommand: String

    public init() {
        openCommand = "/usr/bin/open -n"
    }

    init(openCommandForTesting: String) {
        openCommand = openCommandForTesting
    }

    public func verifyAndStage(update: AvailableUpdate, archiveURL: URL, expectedSHA256: String) async throws -> UpdateStagedInstallation {
        let fileManager = FileManager.default
        let stagingDirectoryURL = fileManager.temporaryDirectory
            .appendingPathComponent("DeckBarUpdateStage-\(UUID().uuidString)", isDirectory: true)

        do {
            guard fileManager.fileExists(atPath: archiveURL.path) else {
                throw UpdateFailure.downloadFailed
            }
            try fileManager.createDirectory(at: stagingDirectoryURL, withIntermediateDirectories: true)

            let actualSHA256 = try sha256Hex(forFileAt: archiveURL)
            guard actualSHA256 == expectedSHA256.lowercased() else {
                throw UpdateFailure.checksumMismatch
            }

            try await runCheckedCommand(
                executablePath: "/usr/bin/ditto",
                arguments: ["-xk", archiveURL.path, stagingDirectoryURL.path],
                timeout: 60,
                failure: .extractionFailed
            )

            let stagedAppURL = stagingDirectoryURL.appendingPathComponent("DeckBar.app", isDirectory: true)
            try validateStagedApp(at: stagedAppURL)

            try await runCheckedCommand(
                executablePath: "/usr/bin/codesign",
                arguments: ["--verify", "--deep", "--strict", stagedAppURL.path],
                timeout: 30,
                failure: .codeSignatureInvalid
            )
            try await runCheckedCommand(
                executablePath: "/usr/bin/xattr",
                arguments: ["-cr", stagedAppURL.path],
                timeout: 30,
                failure: .installFailed("无法清理更新包的隔离标记。为保护您的 Mac，已停止更新。")
            )

            return UpdateStagedInstallation(
                version: update.version,
                archiveURL: archiveURL,
                stagingDirectoryURL: stagingDirectoryURL,
                stagedAppURL: stagedAppURL
            )
        } catch {
            removeIfInsideTemporaryDirectory(stagingDirectoryURL)
            removeIfInsideTemporaryDirectory(archiveURL)
            throw error
        }
    }

    public func scheduleInstallation(of stagedInstallation: UpdateStagedInstallation) async throws {
        let currentAppURL = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let processID = ProcessInfo.processInfo.processIdentifier
        try await scheduleInstallation(
            of: stagedInstallation,
            replacingAppAt: currentAppURL,
            processID: processID
        )
    }

    func scheduleInstallation(
        of stagedInstallation: UpdateStagedInstallation,
        replacingAppAt currentAppURL: URL,
        processID: Int32
    ) async throws {
        let fileManager = FileManager.default
        let plan = try UpdateInstallPlanner.makeReplacementPlan(
            currentAppPath: currentAppURL.path,
            processID: processID
        )
        guard fileManager.fileExists(atPath: plan.targetAppPath) else {
            throw UpdateFailure.invalidInstallPath
        }

        do {
            let incomingURL = URL(fileURLWithPath: plan.incomingAppPath, isDirectory: true)
            let backupURL = URL(fileURLWithPath: plan.backupAppPath, isDirectory: true)
            if fileManager.fileExists(atPath: incomingURL.path) {
                try fileManager.removeItem(at: incomingURL)
            }
            if fileManager.fileExists(atPath: backupURL.path) {
                try fileManager.removeItem(at: backupURL)
            }

            try await runCheckedCommand(
                executablePath: "/usr/bin/ditto",
                arguments: [stagedInstallation.stagedAppURL.path, incomingURL.path],
                timeout: 90,
                failure: .installFailed("无法把新版本复制到安装目录。请检查“应用程序”文件夹的写入权限。")
            )
            try await runCheckedCommand(
                executablePath: "/usr/bin/xattr",
                arguments: ["-cr", incomingURL.path],
                timeout: 30,
                failure: .installFailed("无法清理更新包的隔离标记。为保护您的 Mac，已停止更新。")
            )

            let scriptURL = stagedInstallation.stagingDirectoryURL.appendingPathComponent("install-update.sh")
            try Self.replacementShellScript(openCommand: openCommand).write(to: scriptURL, atomically: true, encoding: .utf8)
            try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

            try spawnReplacementHelper(scriptURL: scriptURL, plan: plan, stagedInstallation: stagedInstallation)
        } catch {
            try? fileManager.removeItem(atPath: plan.incomingAppPath)
            removeIfInsideTemporaryDirectory(stagedInstallation.stagingDirectoryURL)
            removeIfInsideTemporaryDirectory(stagedInstallation.archiveURL)
            throw error
        }
    }

    static func replacementShellScript(openCommand: String = "/usr/bin/open -n", simulateIncomingRemovalForRollbackTest: Bool = false) -> String {
        var lines = [
            "#!/bin/sh",
            "set -u",
            "pid=\"$1\"",
            "target_app=\"$2\"",
            "incoming_app=\"$3\"",
            "backup_app=\"$4\"",
            "archive_file=\"$5\"",
            "staging_root=\"$6\"",
            "for required_path in \"$target_app\" \"$incoming_app\" \"$backup_app\"; do",
            "  if [ -z \"$required_path\" ] || [ \"$required_path\" = \"/\" ]; then",
            "    exit 1",
            "  fi",
            "done",
            "wait_count=0",
            "while kill -0 \"$pid\" 2>/dev/null; do",
            "  wait_count=$((wait_count + 1))",
            "  if [ \"$wait_count\" -gt 10 ]; then",
            "    exit 1",
            "  fi",
            "  sleep 1",
            "done",
            "if [ ! -d \"$target_app\" ] || [ ! -d \"$incoming_app\" ]; then",
            "  exit 1",
            "fi",
            "if [ -e \"$backup_app\" ]; then",
            "  rm -rf \"$backup_app\" || exit 1",
            "fi",
            "if ! mv \"$target_app\" \"$backup_app\"; then",
            "  exit 1",
            "fi"
        ]
        if simulateIncomingRemovalForRollbackTest {
            lines.append("rm -rf \"$incoming_app\" >/dev/null 2>&1 || true")
        }
        lines += [
            "if ! mv \"$incoming_app\" \"$target_app\"; then",
            "  mv \"$backup_app\" \"$target_app\" >/dev/null 2>&1 || true",
            "  rm -rf \"$incoming_app\" >/dev/null 2>&1 || true",
            "  exit 1",
            "fi",
            "rm -rf \"$backup_app\" >/dev/null 2>&1 || true",
            "if [ -n \"$archive_file\" ] && [ \"$archive_file\" != \"/\" ]; then",
            "  rm -f \"$archive_file\" >/dev/null 2>&1 || true",
            "fi",
            "if [ -n \"$staging_root\" ] && [ \"$staging_root\" != \"/\" ]; then",
            "  rm -rf \"$staging_root\" >/dev/null 2>&1 || true",
            "fi",
            "\(openCommand) \"$target_app\" >/dev/null 2>&1 &",
            "exit 0",
            ""
        ]
        return lines.joined(separator: "\n")
    }

    private func validateStagedApp(at appURL: URL) throws {
        let fileManager = FileManager.default
        let infoPlistURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard fileManager.fileExists(atPath: appURL.path),
              let infoPlistData = try? Data(contentsOf: infoPlistURL),
              let preliminaryFacts = UpdateInstallPlanner.bundleFacts(infoPlistData: infoPlistData, mainExecutableExists: false) else {
            throw UpdateFailure.installFailed("更新包信息文件损坏。为保护您的 Mac，已停止更新。")
        }

        let executablePath = appURL
            .appendingPathComponent("Contents/MacOS")
            .appendingPathComponent(preliminaryFacts.executableName ?? "")
            .path
        let facts = UpdateBundleFacts(
            bundleIdentifier: preliminaryFacts.bundleIdentifier,
            executableName: preliminaryFacts.executableName,
            mainExecutableExists: fileManager.isExecutableFile(atPath: executablePath)
        )
        try UpdateInstallPlanner.validateBundleFacts(facts)
    }

    private func sha256Hex(forFileAt fileURL: URL) throws -> String {
        do {
            let fileHandle = try FileHandle(forReadingFrom: fileURL)
            defer { try? fileHandle.close() }
            var hasher = SHA256()
            while true {
                let chunk = try fileHandle.read(upToCount: 1024 * 1024) ?? Data()
                if chunk.isEmpty { break }
                hasher.update(data: chunk)
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        } catch {
            throw UpdateFailure.downloadFailed
        }
    }

    private func runCheckedCommand(
        executablePath: String,
        arguments: [String],
        timeout: TimeInterval,
        failure: UpdateFailure
    ) async throws {
        guard let result = try? await MacUpdateCommandRunner.run(
            executablePath: executablePath,
            arguments: arguments,
            timeout: timeout
        ), result.terminationStatus == 0 else {
            throw failure
        }
    }

    private func spawnReplacementHelper(
        scriptURL: URL,
        plan: UpdateInstallPlan,
        stagedInstallation: UpdateStagedInstallation
    ) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/nohup")
        process.arguments = [
            "/bin/sh",
            scriptURL.path,
            String(plan.processID),
            plan.targetAppPath,
            plan.incomingAppPath,
            plan.backupAppPath,
            stagedInstallation.archiveURL.path,
            stagedInstallation.stagingDirectoryURL.path
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            throw UpdateFailure.installFailed("无法启动后台安装程序。新版本尚未替换当前应用，请重试。")
        }
    }

    private func removeIfInsideTemporaryDirectory(_ url: URL) {
        let temporaryPath = FileManager.default.temporaryDirectory.standardizedFileURL.path
        let targetPath = url.standardizedFileURL.path
        guard targetPath.hasPrefix(temporaryPath) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
#endif
