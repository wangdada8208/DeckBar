#if os(macOS)
import CryptoKit
import Darwin
import DeckBarCore
import Foundation

public struct MacUpdateInstallerBackend: UpdateInstallerBackend {
    private let openCommand: String
    private let replacementExecutable: URL?

    public init() {
        openCommand = "/usr/bin/open -n"
        replacementExecutable = Bundle.main.executableURL
    }

    init(openCommandForTesting: String, replacementExecutable: URL) {
        openCommand = openCommandForTesting
        self.replacementExecutable = replacementExecutable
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
        guard let replacementExecutable,
              try currentAppURL.resourceValues(forKeys: [.volumeSupportsSwapRenamingKey]).volumeSupportsSwapRenaming == true else {
            throw UpdateFailure.installFailed("安装位置不支持原子交换。请手动更新 DeckBar。")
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

            try spawnReplacementHelper(scriptURL: scriptURL, executable: replacementExecutable, plan: plan, stagedInstallation: stagedInstallation)
        } catch {
            try? fileManager.removeItem(atPath: plan.incomingAppPath)
            removeIfInsideTemporaryDirectory(stagedInstallation.stagingDirectoryURL)
            removeIfInsideTemporaryDirectory(stagedInstallation.archiveURL)
            throw error
        }
    }

    static func replacementShellScript(openCommand: String = "/usr/bin/open -n", simulateIncomingRemovalForRollbackTest: Bool = false) -> String {
        let removeIncoming = simulateIncomingRemovalForRollbackTest ? #"rm -rf "$incoming_app" || exit 1"# : ""
        return """
        #!/bin/sh
        set -u
        pid="$1"
        target_app="$2"
        incoming_app="$3"
        archive_file="$4"
        staging_root="$5"
        replacement_executable="$6"
        [ "$incoming_app" != "$target_app" ] && [ "$incoming_app" != "/" ] && [ "$target_app" != "/" ] || exit 1
        wait_count=0
        while kill -0 "$pid" 2>/dev/null; do
          wait_count=$((wait_count + 1))
          [ "$wait_count" -le 10 ] || exit 1
          sleep 1
        done
        [ -d "$target_app" ] && [ -d "$incoming_app" ] || exit 1
        \(removeIncoming)
        if ! "$replacement_executable" --swap-staged-app "$incoming_app" "$target_app"; then
          rm -rf "$incoming_app"
          exit 1
        fi
        rm -rf "$incoming_app"
        if [ -n "$archive_file" ] && [ "$archive_file" != "/" ]; then
          rm -f "$archive_file"
        fi
        if [ -n "$staging_root" ] && [ "$staging_root" != "/" ]; then
          rm -rf "$staging_root"
        fi
        \(openCommand) "$target_app" >/dev/null 2>&1 &
        exit 0

        """
    }

    public static func runSwapCommand(_ arguments: [String]) -> Int32? {
        guard arguments.first == "--swap-staged-app" else { return nil }
        guard arguments.count == 3, arguments[1].hasPrefix("/"), arguments[2].hasPrefix("/") else { return 1 }
        let incoming = URL(fileURLWithPath: arguments[1]).standardizedFileURL
        let target = URL(fileURLWithPath: arguments[2]).standardizedFileURL
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        guard incoming != target,
              incoming.deletingLastPathComponent() == target.deletingLastPathComponent(),
              let from = try? incoming.resourceValues(forKeys: keys), from.isDirectory == true, from.isSymbolicLink == false,
              let to = try? target.resourceValues(forKeys: keys), to.isDirectory == true, to.isSymbolicLink == false else { return 1 }
        let status = renamex_np(incoming.path, target.path, UInt32(RENAME_SWAP))
        if status != 0 {
            NSLog("DeckBar update app exchange failed with errno %d", errno)
            return 1
        }
        return 0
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
        guard let result = try? await MacCommandRunner.run(
            executablePath: executablePath,
            arguments: arguments,
            timeout: .seconds(timeout)
        ), result.terminationStatus == 0 else {
            throw failure
        }
    }

    private func spawnReplacementHelper(
        scriptURL: URL,
        executable: URL,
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
            stagedInstallation.archiveURL.path,
            stagedInstallation.stagingDirectoryURL.path,
            executable.path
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
